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

/// Puts a `CompositorRenderer`'s frames on a display device's connectors. The
/// `ScanoutRenderer` draws them and the `DRMDisplayDevice` commits them.
/// Neither knows the other: this carries each frame across, and the answer,
/// the flips and the topology changes back.
@MainActor
@safe package final class DRMScanoutPresenter {
    package let display: DRMDisplayDevice
    let frames: ScanoutRenderer
    /// The render device whose frames this presenter scans out.
    package var renderer: CompositorRenderer { frames.renderer }
    /// Whether each composed frame is copied to the display's device.
    private let copiesFrames: Bool

    /// A flip completed or a slot's last writer finished: the output's
    /// binding `generation` can take work it refused.
    package var onOutputReady: (@MainActor (_ outputID: UInt64, _ generation: UInt64) -> Void)?
    /// A frame `renderOutput` returned as accepted flipped. Without a time the
    /// frame counts as discarded.
    package var onOutputFlipped: (@MainActor (ScanoutFlip) -> Void)?
    /// A commit of the cursor plane alone flipped.
    package var onCursorFlipped: (@MainActor (_ outputID: UInt64, ScanoutFlip.Time) -> Void)?

    init(display: DRMDisplayDevice, frames: ScanoutRenderer) {
        self.display = display
        self.frames = frames
        copiesFrames = frames.allocation.crossesDevices
        display.onFlip = { [weak self] flip in
            guard let self else { return }
            frames.noteFlipped(flip)
            onOutputFlipped?(flip)
        }
        display.onCursorFlip = { [weak self] in self?.onCursorFlipped?($0, $1) }
        display.onReady = { [weak self] in self?.onOutputReady?($0, $1) }
        frames.onBufferReady = { [weak self] in self?.onOutputReady?($0, $1) }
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
            frames.adopt(publication)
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
            frames.adopt(publication)
            result.outcome = .blocked
            return result
        }
        defer { display.finishFrame(request) }
        var drawing = await frames.draw(
            request, of: publication, colorAdjustment: colorAdjustment)
        result.decision?.reason = drawing.scanoutReason
        while let offer = drawing.offer {
            switch display.show(offer) {
            case .accepted(let accepted):
                frames.settle(offer, accepted: true)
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
                frames.settle(offer, accepted: false)
                guard offer.isClientBuffer else {
                    result.outcome = .rejected
                    return result
                }
                // The composed frame carries the same capture and cursor.
                result.decision?.reason = reason
                drawing = await frames.compose(request, of: publication)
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
        guard let formats = frames.clientScanoutFormats(outputID: outputID),
            let device = display.deviceID
        else { return nil }
        return (device, formats)
    }

    /// The fences of writes that free a buffer or complete a capture, for the
    /// reactor: neither has a page flip to wake it.
    package var pendingCompletionFences: [Int32] { frames.awaitedFences + display.awaitedFences }

    /// Drain the display device's events, and release what the GPU finished.
    package func handleDrmEvents() {
        display.handleEvents()
        frames.retireCompletedFrames()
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
    /// and retry while every scanout owner remains retained. Releasing the
    /// presenter afterwards, or after giving up, ends the rest.
    package func prepareShutdown() -> RendererRetirementResult {
        retireOutputs(Set(display.bindings.keys))
    }
}
