package import CompositorDisplayPlanning
package import DmaBufLayout
import Drm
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
package struct OutputRenderResult: Sendable {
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

/// What the desktop knows of one attached output. The desktop asks its display
/// for one commit at a time and hears what became of each, so this is what the
/// display has and never waits for it to say so.
struct AttachedOutput {
    enum Pipeline {
        /// Takes a commit.
        case idle
        /// A frame or a commit of the cursor plane is on its way.
        case asked
        /// Took a commit, whose flip is next.
        case flying
    }

    /// The binding that shows it.
    let generation: UInt64
    /// See `PreparedBinding`.
    let writesBack: Bool
    let linkLimit: Int?
    var pipeline = Pipeline.idle
    /// A frame was asked for while another commit was on its way, and waits to
    /// hear that it can be asked for again.
    var refusedFrame = false
    /// See `DisplayBinding.isStale`.
    var isStale = false
    var cursor: CursorPresentation
    var clientLayouts: ClientScanoutLayouts
    /// The capture that no frame carries yet.
    var capture: UInt64?
    /// Whether a client that fills the output sets its refresh.
    private(set) var drivesVariableRefresh = false
    /// Counts the preferences for variable refresh the output was given.
    private(set) var refreshPreference: UInt64 = 0
    private let vrrCapable: Bool

    init(
        _ binding: PreparedBinding, _ attachment: OutputAttachment,
        clientLayouts: ClientScanoutLayouts
    ) {
        generation = binding.generation
        writesBack = binding.writesBack
        linkLimit = binding.linkLimit
        vrrCapable = binding.vrrCapable
        cursor = CursorPresentation(planeSize: binding.cursorPlane)
        self.clientLayouts = clientLayouts
        setAdaptiveSync(attachment.adaptiveSync)
    }

    mutating func setAdaptiveSync(_ preference: Bool?) {
        refreshPreference += 1
        drivesVariableRefresh =
            VrrState(capable: vrrCapable, adaptiveSync: preference).isOffered
    }

    /// The display took a frame asked for under the `preference`th preference.
    /// Its word on variable refresh is about that one.
    mutating func noteVariableRefresh(_ isDriven: Bool, under preference: UInt64) {
        if preference == refreshPreference { drivesVariableRefresh = isDriven }
    }
}

/// The desktop's side of one display device and the renderer that draws for
/// it. The `ScanoutRenderer` and the `DRMDisplayDevice` each live on a thread
/// of their own. A frame goes from the renderer to the display without coming
/// back here, so neither it nor the next one waits for the desktop.
///
/// Every question about an output is answered from what the desktop already
/// heard. Whatever needs the renderer or the display returns at once, and its
/// answer arrives through `RenderAnswers`.
@MainActor
@safe package final class DRMScanoutPresenter {
    let display: DisplayOwner
    let renderer: RenderOwner
    /// The display device. The last release of it closes it on the main actor,
    /// because this keeps it until both threads let go.
    let device: DrmDeviceLifetime
    /// The render device whose frames this presenter scans out.
    package let identity: RenderDeviceIdentity
    /// Whether each composed frame is copied to the display's device.
    let copiesFrames: Bool
    /// Whether the display's driver is known to take memory that a client
    /// allocated.
    private let clientStorage: ClientScanoutPolicy
    /// The display device's `dev_t`, which names it to clients.
    private let deviceID: UInt64?
    private let answers: RenderAnswers

    var state: DrmBackendState = .resuming
    /// By the output's id.
    var outputs: [UInt64: AttachedOutput] = [:]
    /// The assignments applied last. Discovery keeps them where they remain
    /// valid.
    var appliedTopology: OutputTopologySnapshot?
    var nextTopologyGeneration: UInt64 = 1
    /// What discovery found and proposed last, until some of it is applied.
    var pendingTopology: (inventory: DrmTopologyInventory, result: DrmTopologyPlanningResult)?
    var nextBindingGeneration: UInt64 = 0
    private var nextCapture: UInt64 = 1

    /// A flip completed or a slot's last writer finished: the output's
    /// binding `generation` can take work it refused. The renderer can say so
    /// before the reply with the refusal.
    package var onOutputReady: (@MainActor (_ outputID: UInt64, _ generation: UInt64) -> Void)?
    /// A frame that was replied to as accepted flipped. Without a time the
    /// frame counts as discarded.
    package var onOutputFlipped: (@MainActor (ScanoutFlip) -> Void)?
    /// A commit of the cursor plane alone flipped, named as it was asked for.
    /// Without a time nothing tells when it showed.
    package var onCursorFlipped:
        (@MainActor (_ commit: UInt64, _ outputID: UInt64, ScanoutFlip.Time?) -> Void)?
    /// The display device is gone. Its outputs take no frame that flips.
    package var onDisplayLost: (@MainActor () -> Void)?

    init(
        display: DisplayOwner, renderer: RenderOwner, device: DrmDeviceLifetime,
        identity: RenderDeviceIdentity, copiesFrames: Bool, clientStorage: ClientScanoutPolicy,
        answers: RenderAnswers
    ) {
        self.display = display
        self.renderer = renderer
        self.device = device
        self.identity = identity
        self.copiesFrames = copiesFrames
        self.clientStorage = clientStorage
        deviceID = device.deviceID
        self.answers = answers
        renderer.post { [weak self] frames in
            frames.onBufferReady = { outputID, generation in
                answers.add { self?.onOutputReady?(outputID, generation) }
            }
        }
        display.post { [weak self] device in
            device.report = { report in
                if case .flipped(let flip) = report { renderer.post { $0.noteFlipped(flip) } }
                answers.add { self?.hear(report) }
            }
        }
    }

    private func hear(_ report: DisplayReport) {
        switch report {
        case .flipped(let flip):
            land(flip.outputID, flip.outputGeneration)
            onOutputFlipped?(flip)
            onOutputReady?(flip.outputID, flip.outputGeneration)
        case .cursorFlipped(let commit, let outputID, let generation, let time):
            land(outputID, generation)
            onCursorFlipped?(commit, outputID, time)
            onOutputReady?(outputID, generation)
        case .captureTaken(let capture, let outputID):
            if outputs[outputID]?.capture == capture { outputs[outputID]?.capture = nil }
        case .lost:
            onDisplayLost?()
        }
    }

    private func land(_ outputID: UInt64, _ generation: UInt64) {
        if outputs[outputID]?.generation == generation { outputs[outputID]?.pipeline = .idle }
    }

    // MARK: - Frames

    /// Compose and commit a frame of `publication`'s scene on `id`'s binding
    /// `generation`, in `colorAdjustment`'s colors and with `cursor` over it.
    /// Where `scanout`'s client can fill the output by itself, its buffer goes
    /// to the screen instead. The renderer takes every publication, also one
    /// for a binding that is gone. `requestID` names the frame in traces.
    ///
    /// `reply` runs once: before this returns where the output takes no frame
    /// now, else when the display answered or the renderer had none to show.
    package func renderOutput(
        _ id: UInt64, generation: UInt64, requestID: UInt64, publication: ScenePublication,
        colorAdjustment: OutputColorAdjustment, cursor: OutputCursor?, scanout: ScanoutCandidate?,
        reply: @escaping @MainActor (OutputRenderResult) -> Void
    ) {
        guard let output = outputs[id], output.generation == generation else {
            renderer.post { $0.adopt(publication) }
            reply(OutputRenderResult(outcome: .failed(.unavailable)))
            return
        }
        let decision = ScanoutDecision(linkLimit: output.linkLimit)
        guard state.admitsPresentation, !output.isStale, output.pipeline == .idle else {
            // After a commit, its flip says that the output is ready.
            if output.pipeline == .asked { outputs[id]?.refusedFrame = true }
            renderer.post { $0.adopt(publication) }
            reply(OutputRenderResult(outcome: .blocked, decision: decision))
            return
        }
        // A locked output takes no promotion and still shows its cursor.
        let plan = output.cursor.plan(cursor)
        let preference = output.refreshPreference
        outputs[id]?.pipeline = .asked
        outputs[id]?.clientLayouts.adjust(colorAdjustment)
        let answer = OwedAnswer(
            answers,
            unanswered: FrameAnswer(
                result: OutputRenderResult(outcome: .failed(.unavailable), decision: decision))
        ) { [weak self] answer in
            let isReady =
                self?.settle(id, generation, isAccepted: answer.accepted != nil) { output in
                    if let accepted = answer.accepted {
                        output.cursor.accept(plan)
                        output.noteVariableRefresh(
                            accepted.drivesVariableRefresh, under: preference)
                    } else if answer.rejectsCursorPlane {
                        output.cursor.rejectPlane(of: plan)
                    }
                } ?? false
            reply(answer.result)
            if isReady { self?.onOutputReady?(id, generation) }
        }
        FramePass(
            request: ScanoutFrameRequest(
                outputID: id, generation: generation, requestID: requestID,
                cursor: CursorComposition(previous: output.cursor.composed, image: plan.composed),
                wantsPresent: output.cursor.needsPresent(of: cursor) || output.capture != nil,
                candidate: scanout),
            publication: publication, colorAdjustment: colorAdjustment,
            commit: FrameCommit(
                cursor: plan,
                takesCursorFromImage: output.cursor.composed != nil && plan.isOnPlane,
                clientFillsOutput: scanout?.clientFillsOutput ?? false),
            decision: decision, copiesFrames: copiesFrames, renderer: renderer, display: display,
            answer: answer
        ).start()
    }

    /// The commit that the binding `generation` of `outputID` was asked for
    /// was accepted or came to nothing, and `change` takes what the answer
    /// says of the output. Returns whether the output takes a frame that it
    /// refused meanwhile.
    private func settle(
        _ outputID: UInt64, _ generation: UInt64, isAccepted: Bool,
        _ change: (inout AttachedOutput) -> Void
    ) -> Bool {
        guard var output = outputs[outputID], output.generation == generation else {
            return false
        }
        let waited = output.refusedFrame
        output.pipeline = isAccepted ? .flying : .idle
        output.refusedFrame = false
        change(&output)
        outputs[outputID] = output
        return !isAccepted && waited && state.admitsPresentation
    }

    // MARK: - Cursor

    /// Whether `outputID` can show `image` by its hardware plane alone.
    package func showsCursorOnPlane(_ image: OutputCursor?, outputID: UInt64) -> Bool {
        outputs[outputID]?.cursor.canCommitPlaneAlone(image) ?? false
    }

    /// Commit `outputID`'s cursor plane alone, showing `image`; its flip names
    /// `commit`. `reply` runs once with whether the display took it: before
    /// this returns where the output takes no such commit now.
    package func commitCursor(
        _ commit: UInt64, showing image: OutputCursor?, outputID: UInt64,
        reply: @escaping @MainActor (_ isAccepted: Bool) -> Void
    ) {
        guard state.admitsPresentation, let output = outputs[outputID], !output.isStale,
            output.pipeline == .idle, output.cursor.canCommitPlaneAlone(image)
        else {
            reply(false)
            return
        }
        let generation = output.generation
        let plan = image.map(CursorPlan.plane) ?? .hidden
        outputs[outputID]?.pipeline = .asked
        let owed = OwedAnswer(answers, unanswered: CursorAnswer.refused(rejectsPlane: false)) {
            [weak self] answer in
            let isAccepted = answer == .accepted
            let isReady =
                self?.settle(outputID, generation, isAccepted: isAccepted) { output in
                    if isAccepted { output.cursor.accept(plan) }
                    if answer == .refused(rejectsPlane: true) {
                        output.cursor.rejectPlane(of: plan)
                    }
                } ?? false
            reply(isAccepted)
            if isReady { self?.onOutputReady?(outputID, generation) }
        }
        display.post {
            owed.give(
                $0.commitCursor(
                    commit, showing: image, outputID: outputID, generation: generation))
        }
    }

    // MARK: - Facts

    /// The device `outputID` scans out from and the client layouts its planes
    /// scan out that the renderer also samples; nil when the output cannot
    /// scan out a client buffer.
    package func scanoutFormats(
        outputID: UInt64
    ) -> (device: UInt64, formats: [DmaBufFormatModifier])? {
        guard let formats = outputs[outputID]?.clientLayouts.offered, let deviceID else {
            return nil
        }
        return (deviceID, formats)
    }

    /// Whether an output is currently set to drive variable refresh.
    ///
    /// Reports the policy in force rather than the last committed frame's
    /// decision: VRR is engaged per frame on direct-scanout eligibility, so the
    /// per-frame value would flicker in a display tool for reasons that have
    /// nothing to do with configuration.
    package func adaptiveSyncEnabled(outputID: UInt64) -> Bool {
        outputs[outputID]?.drivesVariableRefresh ?? false
    }

    /// Capture the next frame `outputID` scans out, as its CRTC's writeback
    /// connector writes it: the pixels the display controller composes,
    /// cursor plane included. That frame presents even when it shows nothing
    /// new. `completion` runs once with the frame, or with nil when the buffer
    /// cannot be made, the commit fails or the output goes away. The frame
    /// arrives once the controller finished writing it, which on a controller
    /// that composes on the CPU is well after the flip. A newer capture of the
    /// same output replaces a pending one. Returns false, without calling
    /// `completion`, when the output has no writeback connector.
    package func captureNextScannedOutFrame(
        outputID: UInt64, completion: @escaping @MainActor (WritebackFrame?) -> Void
    ) -> Bool {
        guard let output = outputs[outputID], output.writesBack else { return false }
        let capture = nextCapture
        nextCapture += 1
        outputs[outputID]?.capture = capture
        let owed = OwedAnswer<WritebackFrame?>(answers, unanswered: nil, hear: completion)
        display.post {
            $0.capture(capture, outputID: outputID, generation: output.generation, owed)
        }
        return true
    }

    // MARK: - Outputs

    /// Show the output of `binding` through it and `buffers` from the next
    /// frame, placed as `attachment` says. Its display already does.
    func install(
        _ binding: PreparedBinding, _ buffers: PreparedScanoutBuffers,
        _ attachment: OutputAttachment
    ) {
        renderer.post { $0.attach(buffers, attachment) }
        // Memory a client allocated reaches the screen only on a display that
        // shares the renderer's GPU and whose driver is known to take it.
        let scansOutClients = !copiesFrames && clientStorage == .supported
        outputs[binding.outputID] = AttachedOutput(
            binding, attachment,
            clientLayouts: ClientScanoutLayouts(
                layouts: scansOutClients
                    ? identity.sampledFormats.filter {
                        binding.planes.formats.get($0.format)?.modifiers.contains($0.modifier)
                            ?? false
                    } : [],
                planeConverts: binding.planes.colorPipelines != nil,
                color: OutputColorPipeline(
                    color: attachment.color, targetBits: buffers.bitsPerComponent)))
        rendererDrmLog.info("\(binding.description) \(buffers.description)")
    }

    /// The display let go of the binding that showed `outputID`.
    func forget(_ outputID: UInt64) {
        guard outputs.removeValue(forKey: outputID) != nil else { return }
        renderer.post { $0.detach(outputID) }
    }

    /// Move or rescale an attached output, or change its variable-refresh
    /// preference, without a modeset: the scanout binding and its mode are
    /// kept, and the next frame composes the new placement in full.
    /// Returns false when the output is not attached.
    package func reconfigure(_ outputID: UInt64, _ attachment: OutputAttachment) -> Bool {
        guard let output = outputs[outputID], !output.isStale else { return false }
        let generation = output.generation
        let preference = attachment.adaptiveSync
        outputs[outputID]?.setAdaptiveSync(preference)
        outputs[outputID]?.clientLayouts.setColor(attachment.color)
        display.post {
            $0.setAdaptiveSync(preference, outputID: outputID, generation: generation)
        }
        renderer.post { $0.reconfigure(outputID, attachment) }
        return true
    }

    // MARK: - Session

    /// Take no more frames, and disable every output once its last frame
    /// flipped: the session pauses or ends. `done` runs in a later turn, once
    /// the display gave up its outputs or could not, with `.complete` or
    /// `.failed`. A flip that never comes keeps it waiting.
    package func suspend(_ done: @escaping @MainActor (RendererRetirementResult) -> Void) {
        switch state {
        case .inactive:
            let result: RendererRetirementResult = outputs.isEmpty ? .complete : .failed
            answers.add { done(result) }
            return
        case .active, .resuming, .pausing:
            state = .pausing
        }
        let owed = OwedAnswer(answers, unanswered: RendererRetirementResult.failed) {
            [weak self] result in
            self?.suspended(result)
            done(result)
        }
        display.post { $0.suspend(owed) }
    }

    private func suspended(_ result: RendererRetirementResult) {
        pendingTopology = nil
        state = .inactive
        guard result == .complete else {
            // A libseat disable notification may arrive after logind has
            // already revoked device access. The display preserves every
            // scanout owner, and after libseat restores access the enable path
            // attaches the topology anew.
            rendererDrmLog.warning(
                "session pause could not disable outputs; preserving them for resume recovery")
            return
        }
        for outputID in outputs.keys { forget(outputID) }
    }

    /// Resume starts a recovery transaction. Presentation remains disabled until
    /// the composition root discovers, applies, and commits a complete topology.
    @discardableResult
    package func resumeSession() -> Bool {
        guard case .inactive = state else { return state.admitsPresentation }
        guard DrmCapabilities.enableAtomicModesetting(fd: device.fileDescriptor) else {
            rendererDrmLog.error(
                "session resume could not restore required DRM client capabilities "
                    + "errno=\(rendererErrno())")
            return false
        }
        state = .resuming
        for outputID in outputs.keys { outputs[outputID]?.isStale = true }
        display.post { $0.resume() }
        return true
    }

    /// The renderer's or the display's thread, whichever has spent longest
    /// on the piece of work it runs now; nil while both sleep.
    package var busiestOwner: BusyOwner? {
        let owners = [
            renderer.busySinceNanoseconds.map { BusyOwner(role: .renderer, sinceNanoseconds: $0) },
            display.busySinceNanoseconds.map { BusyOwner(role: .display, sinceNanoseconds: $0) },
        ]
        return owners.compactMap(\.self).min { $0.sinceNanoseconds < $1.sinceNanoseconds }
    }

    /// End the renderer and then the display device, each once it did
    /// everything asked of it. They take nothing from then on, and nothing
    /// they were given is left on their threads. Everything still owed an
    /// answer has one. Releasing the presenter afterwards closes the device.
    package func end() async {
        await renderer.end()
        // The last frames drawn went on to the display.
        await display.end()
        // Its answers to them went back to the renderer's thread.
        await renderer.end()
    }
}

extension DRMScanoutPresenter: RendererRequestQueue {
    /// A request that finds the device lost has it replaced before the next.
    package func post(_ request: @escaping @Sendable (CompositorRenderer) -> Void) {
        renderer.post {
            request($0.renderer)
            $0.renderer.recoverIfLost()
        }
    }
}
