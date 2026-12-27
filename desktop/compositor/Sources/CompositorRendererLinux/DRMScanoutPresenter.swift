package import CompositorDisplayPlanning
package import DmaBufLayout
import Drm
import Glibc
package import FrameExecution
package import FramePlanning
package import NucleusGraphics
package import NucleusRendering
package import RenderModel
import Tracy

/// Facts about one primary-plane attempt. Never retain the candidate.
package struct ScanoutDecision: Sendable, Equatable {
    package var reason = "no-candidate"
    package var copy = false
    package var planeConversion = false
    package var cursorPlane = false
    /// What covers a client's buffer is on the overlay plane.
    package var overlayPlane = false
    package var linkLimit: Int?

    package init(linkLimit: Int? = nil) { self.linkLimit = linkLimit }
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
        /// A frame is on its way.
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
    /// Shows its last frame without color programs, so the next one presents
    /// even when it shows nothing new.
    var lacksColor = false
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

/// One GPU a presenter renders on, and what the desktop knows of it.
struct PresentedRenderer {
    /// Its thread, which draws every frame of its display devices' outputs.
    let owner: RenderOwner
    /// The render device whose frames its display devices scan out.
    let identity: RenderDeviceIdentity
    /// Its render node's path.
    let path: String
    /// The GPU is gone, or its device was lost for good. Its display devices
    /// go with it, and nothing waits for the GPU to finish its work.
    var isGone = false
}

/// What every renderer starts with, whenever its GPU joins.
struct RendererSettings {
    let enableValidation: Bool
    let resourceHost: SwiftResourceHost
    let asyncRenderWakeSink: any AsyncRenderWakeSink
}

/// One display device a presenter's renderer draws for, and what the desktop
/// knows of its topology.
struct PresentedDisplay {
    /// Its thread, which commits its frames and takes its flips.
    let display: DisplayOwner
    /// The place of the renderer that draws its frames.
    let renderer: Int
    /// Its primary node. The last release of it closes it on the main actor,
    /// because the presenter keeps it until both threads let go.
    let device: DrmDeviceLifetime
    /// The primary node's path.
    let path: String
    /// Whether each composed frame is copied to it from the renderer's GPU.
    let copiesFrames: Bool
    /// Which memory that a client allocated its driver can be trusted with.
    let clientStorage: ClientScanoutPolicy
    /// Its `dev_t`, which names it to clients.
    let deviceID: UInt64?
    /// The assignments applied last. Discovery keeps them where they remain
    /// valid.
    var appliedTopology: OutputTopologySnapshot?
    /// What discovery found and planned last, until some of it is applied.
    var pendingTopology: (inventory: DrmTopologyInventory, result: DrmTopologyPlanningResult)?
    /// What its pipelines and connectors were when it was last read; nil
    /// until it is.
    var inventory: DrmTopologyInventory?
    /// The device is gone. Nothing asks it for anything, and its outputs are
    /// let go of without it.
    var isGone = false

    /// Whether its outputs scan clients' buffers out: memory a client
    /// allocated reaches the screen only on a display that shares the
    /// renderer's GPU and can tell whether it reads it.
    var scansOutClients: Bool { !copiesFrames && clientStorage.takesClientBuffers }
}

/// The desktop's side of the GPUs that drive displays and of the display
/// devices each draws for. Each GPU's `ScanoutRenderer` lives on a thread of
/// its own, and so does each device's `DRMDisplayDevice`. A frame goes from
/// its renderer to its output's display without coming back here, so neither
/// it nor the next one waits for the desktop, and no display or GPU waits
/// for another.
///
/// Every question about an output is answered from what the desktop already
/// heard. Whatever needs a renderer or a display returns at once, and its
/// answer arrives through `RenderAnswers`. An output's ID carries its device:
/// see `DeviceConnector`.
///
/// A display device of the seat is open while a display is connected to it.
/// A probe on a thread of its own reads the connectors of each device udev
/// reports a hotplug of, opening a closed one to do so, so no driver's probe
/// keeps the main thread or a display's. A GPU other than the primary one
/// renders while a display device it draws for is open, and its renderer
/// leaves with the last of them, so the GPU can suspend.
@MainActor
@safe package final class DRMScanoutPresenter {
    /// The renderers by their places: the primary GPU's at
    /// `primaryRenderPlace` for the whole session, and one for each other GPU
    /// while it draws for an open display device. A place is never reused.
    var renderers: [Int: PresentedRenderer]
    /// The place the next GPU to join takes.
    var nextRendererPlace: Int
    /// What a renderer starts with.
    let rendererSettings: RendererSettings
    /// The open display devices, by their place.
    var displays: [Int: PresentedDisplay] = [:]
    /// Every display device of the session's seat, open or not, in the order
    /// the session met them.
    var seatDisplays: [SeatDisplay]
    /// Each display device's place, from when it first opened, by its
    /// primary node. A device that opens again takes the place it had, so its
    /// outputs keep their IDs.
    var places: [String: Int] = [:]
    /// The session's seat, whose display devices it shows.
    let seat: String
    /// Whether a display device that arrives on the seat joins the session.
    let takesArrivals: Bool
    /// The render node of the GPU that renders for a display device without
    /// a GPU of its own.
    let copyingGPU: String
    /// Opens a display device's primary node through the seat; negative when
    /// it cannot.
    let openNode: @MainActor (String) -> Int32
    /// Closes a primary node `openNode` opened, on the main actor.
    let closeNode: @Sendable (Int32) -> Void
    /// Reads display devices' connectors.
    let prober: ProbeOwner
    /// Prepares every display's frames, whichever renderer draws them.
    let preparation = PreparationPool()
    let answers: RenderAnswers

    var state: DrmBackendState = .resuming
    /// By the output's id.
    var outputs: [UInt64: AttachedOutput] = [:]
    var nextTopologyGeneration: UInt64 = 1
    /// Unique across the devices, since the renderer keeps every device's
    /// prepared buffers by it.
    var nextBindingGeneration: UInt64 = 0
    private var nextCapture: UInt64 = 1

    /// A flip completed or a slot's last writer finished: the output's
    /// binding `generation` can take work it refused. The renderer can say so
    /// before the reply with the refusal.
    package var onOutputReady: (@MainActor (_ outputID: UInt64, _ generation: UInt64) -> Void)?
    /// A frame that was replied to as accepted flipped. Without a time the
    /// frame counts as discarded.
    package var onOutputFlipped: (@MainActor (ScanoutFlip) -> Void)?
    package var onOutputVisible: (@MainActor (ScanoutFlip, ScanoutFlip.Time) -> Void)?
    package var onPhase: (@MainActor (UInt64, ScanoutPhase) -> Void)?
    /// A commit of the cursor plane alone flipped, which shows the cursor at
    /// the place given, or none. Without a time nothing tells when it showed.
    package var onCursorFlipped:
        (@MainActor (_ outputID: UInt64, ScanoutFlip.Time, CursorPlace?) -> Void)?
    /// The cursor plane refused the image the desktop authorized, which only
    /// a frame shows from now on.
    package var onCursorRefused: (@MainActor (_ outputID: UInt64) -> Void)?
    /// A display device came, changed or went without udev saying so first,
    /// as one that stops answering does: the outputs need reconciling.
    package var onDevicesChanged: (@MainActor () -> Void)?
    /// The renderer at the place given joined, before any display device it
    /// draws for: every request of the desktop reaches it from now on, and
    /// it holds nothing a client committed before.
    package var onRendererJoined: (@MainActor (Int) -> Void)?
    /// The renderer at the place given left with its last display device:
    /// nothing reaches it any more.
    package var onRendererLeft: (@MainActor (Int) -> Void)?

    /// - Parameter renderers: Their places are their indices, the primary
    ///   GPU's first.
    init(
        renderers: [PresentedRenderer], settings: RendererSettings, seat: SeatDisplays,
        prober: ProbeOwner, answers: RenderAnswers, close: @escaping @Sendable (Int32) -> Void
    ) {
        self.renderers = Dictionary(uniqueKeysWithValues: renderers.enumerated().map { ($0, $1) })
        nextRendererPlace = renderers.count
        rendererSettings = settings
        self.seat = seat.name
        takesArrivals = seat.takesArrivals
        seatDisplays = seat.closed.map {
            SeatDisplay(path: $0.path, renderPath: $0.renderPath, isStale: $0.mayShowDisplays)
        }
        copyingGPU = seat.copyingGPU ?? renderers[primaryRenderPlace].path
        openNode = seat.open
        closeNode = close
        self.prober = prober
        self.answers = answers
        for renderer in renderers { hearBuffers(of: renderer) }
    }

    /// Hear from `renderer` when an output's buffer becomes free.
    func hearBuffers(of renderer: PresentedRenderer) {
        renderer.owner.post { [weak self, answers] frames in
            frames.onBufferReady = { outputID, generation in
                answers.add { self?.onOutputReady?(outputID, generation) }
            }
        }
    }

    /// The renderer at `place`, which draws for an open display device.
    func renderer(at place: Int) -> PresentedRenderer {
        guard let renderer = renderers[place] else {
            preconditionFailure("no renderer at \(place) draws for a display device")
        }
        return renderer
    }

    /// The display device that shows `outputID`, an output of this presenter.
    func display(of outputID: UInt64) -> PresentedDisplay {
        guard let presented = displays[DeviceConnector(outputID: outputID).device] else {
            preconditionFailure("output \(outputID) has no open display device")
        }
        return presented
    }

    /// The place of the renderer that draws `outputID`'s frames; nil for an
    /// ID that names no open display device of this presenter.
    package func rendererPlace(of outputID: UInt64) -> Int? {
        displays[DeviceConnector(outputID: outputID).device]?.renderer
    }

    /// The renderer that draws `outputID`'s frames.
    func renderer(of outputID: UInt64) -> RenderOwner {
        renderer(at: display(of: outputID).renderer).owner
    }

    /// Have every renderer but the one at `drawing` take `publication`: each
    /// publication carries the damage since the one before, which every
    /// renderer's outputs need. A renderer that joins later takes the whole
    /// scene of the next one it draws, and its new outputs draw it all.
    private func adopt(_ publication: ScenePublication, besides drawing: Int? = nil) {
        for (place, renderer) in renderers where place != drawing {
            renderer.owner.post { $0.adopt(publication) }
        }
    }

    /// The primary node of the display device that shows `outputID`.
    package func displayPath(of outputID: UInt64) -> String? {
        displays[DeviceConnector(outputID: outputID).device]?.path
    }

    /// The render node of the GPU that draws `outputID`'s frames.
    package func renderPath(of outputID: UInt64) -> String? {
        rendererPlace(of: outputID).flatMap { renderers[$0]?.path }
    }

    func hear(_ report: DisplayReport, from path: String) {
        switch report {
        case .phase(let id, let generation, let phase):
            guard outputs[id]?.generation == generation, state.admitsPresentation,
                outputs[id]?.isStale == false
            else { return }
            onPhase?(id, phase)
        case .flipped(let flip):
            land(flip.outputID, flip.outputGeneration)
            onOutputFlipped?(flip)
            onOutputReady?(flip.outputID, flip.outputGeneration)
        case .visible(let flip, let time):
            onOutputVisible?(flip, time)
        case .cursorFlipped(let outputID, let generation, let time, let place):
            guard outputs[outputID]?.generation == generation else { return }
            if Trace.enabled {
                let zone = Trace.beginZone("desktop.cursor")
                if let place {
                    Trace.plot("frame.cursor_x", Int64(place.x))
                    Trace.plot("frame.cursor_y", Int64(place.y))
                }
                Trace.plot("frame.output", outputID)
                Trace.plot("frame.generation", generation)
                Trace.plot("frame.flip_order", time.sequence)
                Trace.plot("frame.present", time.timestampNs)
                Trace.plot("frame.receipt_only", UInt64(time.isVblank ? 0 : 1))
                Trace.plot("frame.feedback_ns", rendererMonotonicNowNs())
                zone.end()
            }
            onCursorFlipped?(outputID, time, place)
        case .cursorRefused(let outputID, let generation, let image):
            guard outputs[outputID]?.generation == generation else { return }
            if let authorization = outputs[outputID]?.cursor.refusePlane(image) {
                tell(authorization, outputID: outputID, generation: generation)
            }
            onCursorRefused?(outputID)
        case .captureTaken(let capture, let outputID):
            if outputs[outputID]?.capture == capture { outputs[outputID]?.capture = nil }
        case .lost:
            guard let place = places[path], displays[place]?.isGone == false else { return }
            lose(place)
            onDevicesChanged?()
        }
    }

    private func land(_ outputID: UInt64, _ generation: UInt64) {
        if outputs[outputID]?.generation == generation { outputs[outputID]?.pipeline = .idle }
    }

    // MARK: - Frames

    /// Compose and commit a frame of `publication`'s scene on `id`'s binding
    /// `generation`, in `colorAdjustment`'s colors and with `cursor` over it.
    /// Where `scanout`'s client can fill the output by itself, its buffer goes
    /// to the screen instead. Every renderer takes every publication, also
    /// one for a binding that is gone. `requestID` names the frame in traces.
    ///
    /// `reply` runs once: before this returns where the output takes no frame
    /// now, else when the display answered or the renderer had none to show.
    package func renderOutput(
        _ id: UInt64, generation: UInt64, requestID: UInt64, targetNs: UInt64,
        bounds: PresentationBounds = .init(),
        publication: ScenePublication,
        colorAdjustment: OutputColorAdjustment, cursor: OutputCursor?, scanout: ScanoutCandidate?,
        reply: @escaping @MainActor (OutputRenderResult) -> Void
    ) {
        guard outputs[id]?.generation == generation else {
            adopt(publication)
            reply(OutputRenderResult(outcome: .failed(.unavailable)))
            return
        }
        let takesFrame =
            state.admitsPresentation && outputs[id]?.isStale == false
            && outputs[id]?.pipeline == .idle
        // The frame's cursor is the newest the desktop authorized, which the
        // display hears before the frame.
        authorizeCursor(cursor, withFrame: takesFrame, outputID: id)
        guard let output = outputs[id] else { preconditionFailure("the output went away") }
        let decision = ScanoutDecision(linkLimit: output.linkLimit)
        guard takesFrame else {
            // After a commit, its flip says that the output is ready.
            if output.pipeline == .asked { outputs[id]?.refusedFrame = true }
            adopt(publication)
            reply(OutputRenderResult(outcome: .blocked, decision: decision))
            return
        }
        let drawing = display(of: id).renderer
        adopt(publication, besides: drawing)
        // A locked output takes no promotion and still shows its cursor.
        let plan = output.cursor.plan(cursor)
        let preference = output.refreshPreference
        outputs[id]?.pipeline = .asked
        outputs[id]?.cursor.ask(plan)
        outputs[id]?.clientLayouts.adjust(colorAdjustment)
        let answer = OwedAnswer(
            answers,
            unanswered: FrameAnswer(
                result: OutputRenderResult(outcome: .failed(.unavailable), decision: decision))
        ) { [weak self] answer in
            var authorization: CursorAuthorization?
            let isReady =
                self?.settle(id, generation, isAccepted: answer.accepted != nil) { output in
                    output.cursor.settle(plan, accepted: answer.accepted != nil)
                    if let accepted = answer.accepted {
                        output.noteVariableRefresh(
                            accepted.drivesVariableRefresh, under: preference)
                    } else if let refused = answer.refusedCursor {
                        authorization = output.cursor.refusePlane(refused)
                    }
                } ?? false
            if let authorization {
                self?.tell(authorization, outputID: id, generation: generation)
            }
            reply(answer.result)
            if isReady { self?.onOutputReady?(id, generation) }
        }
        FramePass(
            request: ScanoutFrameRequest(
                outputID: id, generation: generation, requestID: requestID, targetNs: targetNs,
                cursor: CursorComposition(previous: output.cursor.composed, image: plan.composed),
                wantsPresent: output.cursor.changesImage(plan) || output.capture != nil
                    || output.lacksColor,
                candidate: scanout),
            publication: publication, colorAdjustment: colorAdjustment,
            commit: FrameCommit(
                cursor: plan, clientFillsOutput: scanout?.clientFillsOutput ?? false,
                clientSpansOutput: scanout?.clientSpansOutput ?? false, bounds: bounds),
            decision: decision, copiesFrames: display(of: id).copiesFrames,
            preparation: preparation, renderer: renderer(at: drawing).owner,
            display: display(of: id).display,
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
        if isAccepted { output.lacksColor = false }
        output.refusedFrame = false
        change(&output)
        outputs[outputID] = output
        return !isAccepted && waited && state.admitsPresentation
    }

    // MARK: - Cursor

    /// Authorize `outputID` to show `image` from now on; nil hides it. Its
    /// display shows it on the cursor plane by itself, at the first vblank it
    /// can make. Returns whether only a frame shows the cursor: the plane does not take
    /// it, or the frame holds a cursor that has to go.
    package func authorizeCursor(_ image: OutputCursor?, outputID: UInt64) -> Bool {
        authorizeCursor(image, withFrame: false, outputID: outputID)
        return outputs[outputID]?.cursor.needsFrame ?? true
    }

    /// Authorize `image` on `outputID`, as a move or with a frame asked for
    /// with it.
    private func authorizeCursor(
        _ image: OutputCursor?, withFrame: Bool, outputID: UInt64
    ) {
        guard let generation = outputs[outputID]?.generation,
            let authorization = outputs[outputID]?.cursor.authorize(
                image, withFrame: withFrame)
        else { return }
        tell(authorization, outputID: outputID, generation: generation)
    }

    /// Have the display of `outputID`'s binding `generation` take
    /// `authorization`.
    private func tell(
        _ authorization: CursorAuthorization, outputID: UInt64, generation: UInt64
    ) {
        display(of: outputID).display.post {
            $0.authorize(authorization, outputID: outputID, generation: generation)
        }
    }

    // MARK: - Facts

    /// The device `outputID` scans out from and the client layouts its planes
    /// scan out that its renderer also samples; nil when the output cannot
    /// scan out a client buffer.
    package func scanoutFormats(
        outputID: UInt64
    ) -> (device: UInt64, formats: [DmaBufFormatModifier])? {
        guard let formats = outputs[outputID]?.clientLayouts.offered,
            let deviceID = display(of: outputID).deviceID
        else { return nil }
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
        display(of: outputID).display.post {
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
        let presented = display(of: binding.outputID)
        let renderer = renderer(at: presented.renderer)
        renderer.owner.post { $0.attach(buffers, attachment) }
        outputs[binding.outputID] = AttachedOutput(
            binding, attachment,
            clientLayouts: ClientScanoutLayouts(
                layouts: presented.scansOutClients
                    ? renderer.identity.sampledFormats.filter {
                        opaqueScanoutFormat($0.format) != nil
                            && (!DrmFourcc.isYCbCr($0.format) || binding.planes.decoding != nil)
                            && binding.planes.formats.get($0.format)?.modifiers.contains(
                                $0.modifier)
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
        renderer(of: outputID).post { $0.detach(outputID) }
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
        display(of: outputID).display.post {
            $0.setAdaptiveSync(preference, outputID: outputID, generation: generation)
        }
        renderer(of: outputID).post { $0.reconfigure(outputID, attachment) }
        return true
    }

    // MARK: - Session

    /// Take no more frames, and disable every output of every device once its
    /// last frame flipped: the session pauses or ends. `done` runs in a later
    /// turn, once every display gave up its outputs or one could not, with
    /// `.complete` or `.failed`. A flip that never comes keeps it waiting.
    package func suspend(_ done: @escaping @MainActor (RendererRetirementResult) -> Void) {
        switch state {
        case .inactive:
            let result: RendererRetirementResult = outputs.isEmpty ? .complete : .failed
            answers.add { done(result) }
            return
        case .active, .resuming, .pausing:
            state = .pausing
        }
        // Each display disables its own outputs, and the pause ends with the
        // last of them. A device that is gone has nothing to disable.
        let present = displays.values.filter { !$0.isGone }
        guard !present.isEmpty else {
            answers.add { [weak self] in
                self?.suspended(.complete)
                done(.complete)
            }
            return
        }
        let tally = SuspensionTally(waiting: present.count)
        for presented in present {
            let owed = OwedAnswer(answers, unanswered: RendererRetirementResult.failed) {
                [weak self] answer in
                guard let result = tally.hear(answer) else { return }
                self?.suspended(result)
                done(result)
            }
            presented.display.post { $0.suspend(owed) }
        }
    }

    /// Take no more frames, and show the last ones without color programs,
    /// which whoever takes the displays next would show through. `done` runs
    /// in a later turn. `suspend` follows, or `showAgain` when nobody took
    /// them.
    package func clearColor(_ done: @escaping @MainActor () -> Void) {
        let present = displays.values.filter { !$0.isGone }
        guard case .active = state, !present.isEmpty else {
            answers.add { done() }
            return
        }
        let tally = SuspensionTally(waiting: present.count)
        for presented in present {
            let owed = OwedAnswer(answers, unanswered: RendererRetirementResult.failed) { answer in
                if tally.hear(answer) != nil { done() }
            }
            presented.display.post { $0.clearColor(owed) }
        }
    }

    /// Take frames again after `clearColor`. Each output's next one gives it
    /// its colors back.
    package func showAgain() {
        for outputID in outputs.keys { outputs[outputID]?.lacksColor = true }
        for presented in displays.values where !presented.isGone {
            presented.display.post { $0.showAgain() }
        }
    }

    /// The displays a pause still waits for, and whether every one so far
    /// disabled its outputs.
    @MainActor
    private final class SuspensionTally {
        private var waiting: Int
        private var result = RendererRetirementResult.complete

        init(waiting: Int) { self.waiting = waiting }

        /// A display answered. The pause's result once it was the last.
        func hear(_ answer: RendererRetirementResult) -> RendererRetirementResult? {
            if answer != .complete { result = .failed }
            waiting -= 1
            return waiting == 0 ? result : nil
        }
    }

    private func suspended(_ result: RendererRetirementResult) {
        for place in displays.keys { displays[place]?.pendingTopology = nil }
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

    /// Resume starts a recovery transaction for every device at once.
    /// Presentation remains disabled until the composition root discovers,
    /// applies, and commits a complete topology. Displays may have come and
    /// gone meanwhile, so every open device is read again first. So may have a
    /// whole device, which the seat can give back before udev's report of it
    /// is heard: it goes, and the others resume.
    @discardableResult
    package func resumeSession() -> Bool {
        guard case .inactive = state else { return state.admitsPresentation }
        for (place, presented) in displays where !presented.isGone {
            let fd = presented.device.fileDescriptor
            if DrmCapabilities.enableAtomicModesetting(fd: fd) {
                do {
                    _ = try DisplayDriverPolicy.admit(
                        fd: fd, path: presented.path, caps: DrmCapabilities.discover(fd: fd))
                } catch {
                    rendererDrmLog.error("session resume failed: \(error)")
                    return false
                }
                continue
            }
            let error = rendererErrno()
            guard error == ENODEV else {
                rendererDrmLog.error(
                    "session resume could not restore required DRM client capabilities "
                        + "on \(presented.path) errno=\(error)")
                return false
            }
            rendererDrmLog.info("display device \(presented.path) went while the session was away")
            lose(place)
        }
        state = .resuming
        for outputID in outputs.keys { outputs[outputID]?.isStale = true }
        for presented in displays.values where !presented.isGone {
            presented.display.post { $0.resume() }
            markStale(presented.path)
        }
        return true
    }

    /// The thread of a renderer, of a display or of the probe that has spent
    /// longest on the piece of work it runs now; nil while all sleep.
    package var busiestOwner: BusyOwner? {
        let owners =
            renderers.values.map { renderer in
                renderer.owner.busySinceNanoseconds.map {
                    BusyOwner(role: .renderer, sinceNanoseconds: $0)
                }
            }
            + displays.values.map { presented in
                presented.display.busySinceNanoseconds.map {
                    BusyOwner(role: .display, sinceNanoseconds: $0)
                }
            }
            + [prober.busySinceNanoseconds.map { BusyOwner(role: .display, sinceNanoseconds: $0) }]
        return owners.compactMap(\.self).min { $0.sinceNanoseconds < $1.sinceNanoseconds }
    }

    /// End every renderer and then every display device, each once it did
    /// everything asked of it, and the probe. They take nothing from then on,
    /// and nothing they were given is left on their threads. Everything still
    /// owed an answer has one. Releasing the presenter afterwards closes the
    /// devices.
    package func end() async {
        for renderer in renderers.values { await renderer.owner.end() }
        // The last frames drawn went on to their displays.
        for presented in displays.values { await presented.display.end() }
        // Their answers to them went back to the renderers' threads.
        for renderer in renderers.values { await renderer.owner.end() }
        await prober.end()
    }
}

extension DRMScanoutPresenter: RendererRequestQueue {
    /// The renderers whose GPUs are still there.
    package var renderDevices: [Int: RenderDeviceIdentity] {
        renderers.filter { !$0.value.isGone }.mapValues(\.identity)
    }

    package func renderer(drawing outputID: UInt64) -> Int? {
        outputs[outputID] == nil ? nil : rendererPlace(of: outputID)
    }

    /// A request that finds the device lost has it replaced before the next.
    /// A renderer whose GPU is gone takes none.
    @discardableResult
    package func post(to place: Int, _ request: @escaping @Sendable (CompositorRenderer) -> Void)
        -> Bool
    {
        guard let renderer = renderers[place], !renderer.isGone else { return false }
        renderer.owner.post {
            request($0.renderer)
            $0.renderer.recoverIfLost()
        }
        return true
    }
}
