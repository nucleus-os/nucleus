package import CompositorDisplayPlanning
package import DmaBufLayout
package import FramePlanning
package import NucleusGraphics
package import NucleusRendering
package import RenderModel
package import Renderer

/// Facts about one primary-plane attempt. Never retain the candidate.
package struct ScanoutDecision: Sendable, Equatable {
    package var reason = "no-candidate"
    package var copy = false
    package var planeConversion = false
    package var cursorPlane = false
    package var linkLimit: Int?
}

/// A frame the display's atomic commit accepted.
package struct AcceptedOutputFrame: Sendable {
    package let submissionID: UInt64
    /// The composed frame's serial; nil for a client buffer on the plane.
    package let frameSerial: UInt64?
    /// When the commit returned, on `CLOCK_MONOTONIC`.
    package let acceptedNs: UInt64
    package let contributions: [FrameContribution]
}

/// What one attempt at an output's frame did. Only a submitted frame was
/// accepted, and only a composed one has telemetry.
package struct OutputRenderResult {
    package var outcome: OutputRenderOutcome
    package var accepted: AcceptedOutputFrame?
    /// The copies a submitted or unchanged frame took.
    package var copies: TakenFrameCopies?
    package var telemetry: RenderFrameTelemetry?
    package var decision: ScanoutDecision?
}

/// The client buffers one output can show without composition, worked out from
/// what the desktop's side asked for.
struct ClientScanoutLayouts {
    /// The layouts its primary plane scans out that the renderer also samples.
    private let layouts: [DmaBufFormatModifier]
    /// Its primary plane converts colors, whatever space the output shows.
    private let planeConverts: Bool
    /// What its next composition is converted with.
    private var color: OutputColorPipeline
    /// Whether some client's colors can reach the screen unconverted or
    /// through the plane.
    private var showsClients = false

    init(layouts: [DmaBufFormatModifier], planeConverts: Bool, color: OutputColorPipeline) {
        self.layouts = layouts
        self.planeConverts = planeConverts
        self.color = color
        update()
    }

    /// Nil when the output can show no client's buffer.
    var offered: [DmaBufFormatModifier]? { showsClients && !layouts.isEmpty ? layouts : nil }

    mutating func adjust(_ adjustment: OutputColorAdjustment) {
        guard
            color.nightLightKelvin != adjustment.nightLightKelvin
                || color.gammaRamp != adjustment.gammaRamp
        else { return }
        color.nightLightKelvin = adjustment.nightLightKelvin
        color.gammaRamp = adjustment.gammaRamp
        update()
    }

    mutating func setColor(_ state: OutputColorState) {
        guard color.color != state else { return }
        color.color = state
        update()
    }

    private mutating func update() {
        showsClients = planeConverts || color.scanoutSpace != nil
    }
}

/// Puts a renderer's frames on a display device's connectors. The
/// `ScanoutRenderer` draws them on the renderer's thread and the
/// `DRMDisplayDevice` commits them on the main actor. Neither knows the other:
/// this carries each frame across, and the answer, the flips and the topology
/// changes back.
@MainActor
@safe package final class DRMScanoutPresenter {
    package let display: DRMDisplayDevice
    let renderer: RenderOwner
    /// The render device whose frames this presenter scans out.
    package let identity: RenderDeviceIdentity
    /// Whether each composed frame is copied to the display's device.
    let copiesFrames: Bool
    /// By attached output.
    private var clientLayouts: [UInt64: ClientScanoutLayouts] = [:]

    /// A flip completed or a slot's last writer finished: the output's
    /// binding `generation` can take work it refused. The renderer can say so
    /// before `renderOutput` returned with the refusal.
    package var onOutputReady: (@MainActor (_ outputID: UInt64, _ generation: UInt64) -> Void)?
    /// A frame `renderOutput` returned as accepted flipped. Without a time the
    /// frame counts as discarded.
    package var onOutputFlipped: (@MainActor (ScanoutFlip) -> Void)?
    /// A commit of the cursor plane alone flipped, named as it was asked for.
    /// Without a time nothing tells when it showed.
    package var onCursorFlipped:
        (@MainActor (_ commit: UInt64, _ outputID: UInt64, ScanoutFlip.Time?) -> Void)?

    init(
        display: DRMDisplayDevice, renderer: RenderOwner, identity: RenderDeviceIdentity,
        copiesFrames: Bool, answers: RenderAnswers
    ) {
        self.display = display
        self.renderer = renderer
        self.identity = identity
        self.copiesFrames = copiesFrames
        display.onFlip = { [weak self] flip in
            renderer.post { $0.noteFlipped(flip) }
            self?.onOutputFlipped?(flip)
        }
        display.onCursorFlip = { [weak self] in self?.onCursorFlipped?($0, $1, $2) }
        display.onReady = { [weak self] in self?.onOutputReady?($0, $1) }
        renderer.post { [weak self] frames in
            frames.onBufferReady = { outputID, generation in
                answers.add { self?.onOutputReady?(outputID, generation) }
            }
        }
    }

    // MARK: - Frames

    /// Compose and commit a frame of `publication`'s scene on `id`'s binding
    /// `generation`, in `colorAdjustment`'s colors and with `cursor` over it.
    /// Where `scanout`'s client can fill the output by itself, its buffer goes
    /// to the screen instead. The renderer takes every publication, also one
    /// for a binding that is gone. `requestID` names the frame in traces.
    ///
    /// The display commits a drawn frame without asking the renderer again,
    /// which hears the answer later.
    package func renderOutput(
        _ id: UInt64, generation: UInt64, requestID: UInt64, publication: ScenePublication,
        colorAdjustment: OutputColorAdjustment, cursor: OutputCursor?, scanout: ScanoutCandidate?
    ) async -> OutputRenderResult {
        var result = OutputRenderResult(outcome: .failed(.unavailable))
        guard let binding = display.bindings[id], binding.generation == generation else {
            renderer.post { $0.adopt(publication) }
            return result
        }
        var decision = ScanoutDecision()
        if binding.drm.props.connMaxBpc != 0 {
            decision.linkLimit = binding.drm.props.linkBitsPerComponent
        }
        result.decision = decision
        guard
            let request = display.beginFrame(
                outputID: id, requestID: requestID, cursor: cursor, candidate: scanout)
        else {
            renderer.post { $0.adopt(publication) }
            result.outcome = .blocked
            return result
        }
        defer { display.finishFrame(request) }
        clientLayouts[id]?.adjust(colorAdjustment)
        guard
            var drawing = await renderer.run({
                $0.draw(request, of: publication, colorAdjustment: colorAdjustment)
            })
        else { return result }
        result.decision?.reason = drawing.scanoutReason
        while let offer = drawing.offer {
            switch display.show(offer) {
            case .accepted(let accepted):
                renderer.post { $0.settle(offer, accepted: true) }
                result.outcome = .submitted
                result.accepted = AcceptedOutputFrame(
                    submissionID: accepted.submissionID, frameSerial: offer.composedSerial,
                    acceptedNs: accepted.acceptedNs, contributions: offer.contributions)
                result.copies = drawing.copies
                result.telemetry = drawing.telemetry
                result.decision?.copy = !offer.isClientBuffer && copiesFrames
                result.decision?.planeConversion = offer.planeColor != nil
                result.decision?.cursorPlane = accepted.showsCursorOnPlane
                return result
            case .refused(let reason):
                renderer.post { $0.settle(offer, accepted: false) }
                guard offer.isClientBuffer else {
                    result.outcome = .rejected
                    return result
                }
                // The composed frame carries the same capture and cursor.
                result.decision?.reason = reason
                guard
                    let composed = await renderer.run({ $0.compose(request, of: publication) })
                else { return result }
                drawing = composed
            }
        }
        result.outcome = drawing.outcome
        result.copies = drawing.copies
        return result
    }

    /// The device `outputID` scans out from and the client layouts its planes
    /// scan out that the renderer also samples; nil when the output cannot
    /// scan out a client buffer.
    package func scanoutFormats(
        outputID: UInt64
    ) -> (device: UInt64, formats: [DmaBufFormatModifier])? {
        guard let formats = clientLayouts[outputID]?.offered, let device = display.deviceID
        else { return nil }
        return (device, formats)
    }

    // MARK: - Outputs

    /// Show `binding`'s output through it and `buffers` from the next frame,
    /// placed as `attachment` says.
    func install(
        _ binding: DisplayBinding, planes: DisplayPlaneFacts, buffers: PreparedScanoutBuffers,
        _ attachment: OutputAttachment
    ) {
        display.install(binding)
        renderer.post { $0.attach(buffers, attachment) }
        // Memory a client allocated reaches the screen only on a display that
        // shares the renderer's GPU and whose driver is known to take it.
        let scansOutClients = !copiesFrames && display.driverPolicy.storage == .supported
        clientLayouts[binding.outputID] = ClientScanoutLayouts(
            layouts: scansOutClients
                ? identity.sampledFormats.filter {
                    planes.formats.get($0.format)?.modifiers.contains($0.modifier) ?? false
                } : [],
            planeConverts: planes.colorPipelines != nil,
            color: OutputColorPipeline(
                color: attachment.color, targetBits: buffers.bitsPerComponent))
    }

    /// Move or rescale an attached output, or change its variable-refresh
    /// preference, without a modeset: the scanout binding and its mode are
    /// kept, and the next frame composes the new placement in full.
    /// Returns false when the output is not attached.
    package func reconfigure(_ outputID: UInt64, _ attachment: OutputAttachment) -> Bool {
        guard let binding = display.bindings[outputID], !display.staleBindings.contains(outputID)
        else { return false }
        binding.drm.vrr.setAdaptiveSync(attachment.adaptiveSync)
        clientLayouts[outputID]?.setColor(attachment.color)
        renderer.post { $0.reconfigure(outputID, attachment) }
        return true
    }

    func remove(_ binding: DisplayBinding) {
        let outputID = binding.outputID
        display.remove(binding)
        renderer.post { $0.detach(outputID) }
        clientLayouts[outputID] = nil
    }

    // MARK: - Session

    /// Suspend the session on VT-switch-away. This never blocks the main actor.
    /// Outstanding kernel presentation state leaves the backend in `.pausing`;
    /// the composition root retries without admitting new presents and
    /// acknowledges libseat only on a terminal result.
    @discardableResult
    package func pauseSession() -> RendererRetirementResult {
        switch display.state {
        case .inactive:
            return .complete
        case .failed:
            return .failed
        case .pausing:
            break
        case .active, .resuming:
            display.state = .pausing
        }
        switch retireOutputs(Set(display.bindings.keys)) {
        case .draining:
            return .draining
        case .failed:
            // A libseat disable notification may arrive after logind has
            // already revoked device access. Preserve every scanout owner and
            // acknowledge the seat transition; after libseat restores access,
            // the enable path force-reattaches the topology transactionally.
            rendererDrmLog.warning(
                "session pause could not disable outputs; preserving them for resume recovery")
            display.pendingTopology = nil
            display.state = .inactive
            return .failed
        case .complete:
            break
        }
        display.pendingTopology = nil
        display.state = .inactive
        return .complete
    }

    /// Resume starts a recovery transaction. Presentation remains disabled until
    /// the composition root discovers, applies, and commits a complete topology.
    @discardableResult
    package func resumeSession() -> Bool {
        guard case .inactive = display.state else { return display.state.admitsPresentation }
        display.state = .resuming
        guard DrmCapabilities.enableAtomicModesetting(fd: display.fd) else {
            rendererDrmLog.error(
                "session resume could not restore required DRM client capabilities "
                    + "errno=\(rendererErrno())")
            display.state = .inactive
            return false
        }
        display.distrustBindings()
        return true
    }

    /// Disable every live output without waiting. The compositor calls this while
    /// its reactor still owns DRM readiness; `.draining` means keep the loop alive
    /// and retry while every scanout owner remains retained. `end` follows, also
    /// after giving up.
    package func prepareShutdown() -> RendererRetirementResult {
        retireOutputs(Set(display.bindings.keys))
    }

    /// End the renderer once it did everything asked of it and the GPU is done.
    /// It draws nothing from then on. Releasing the presenter afterwards ends
    /// the display device.
    package func end() async { await renderer.end() }
}

extension DRMScanoutPresenter: RendererRequestQueue {
    package func post(_ request: @escaping @Sendable (CompositorRenderer) -> Void) {
        renderer.post { request($0.renderer) }
    }
}
