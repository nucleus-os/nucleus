package import AppHostBundle
internal import CompositorDisplayPlanning
package import CompositorRenderRuntime
package import CompositorServer
package import CompositorWaylandRuntime
package import CompositorWindowManager
package import CompositorWindowScene
import FrameExecution
package import NucleusConfig
import NucleusGraphics
internal import NucleusRendering
import RenderHost
import Tracy
package import RenderModel

/// The desktop the compositor shows, over one output backend.
///
/// It owns the retained layer tree, the window server and manager, the
/// Wayland runtime, the output topology, and frame demand, and it is where
/// every output's submissions and presentations report. The render server
/// builds it over the DRM backend; tests build the same graph over the
/// virtual backend, so what a test observes is what a session does.
@MainActor
package final class Desktop<Backend: OutputBackend> {
    package let resourceHost: SwiftResourceHost
    package let store: RetainedTreeStore
    package let hostBundle: NucleusAppHostBundle
    package let sceneAuthor: WindowSceneAuthor
    package let server: NucleusCompositorServer
    package let windowManager: WindowManager
    package let wayland: WaylandRuntime
    package let backend: Backend
    package let frameDemand: DisplayFrameDemand
    package let outputs: OutputTopology
    /// The windows, presentation records, and events the control socket reads.
    package let observation: DesktopObservation
    /// Called after each presentation an output reports.
    package var onPresentation: (() -> Void)?
    /// Called with an output once the reply to its frame request has
    /// settled.
    package var onFrameReply: ((UInt64) -> Void)?
    /// Log each due output's redraw reasons and its frame's reply.
    package var traceFrameDemand = false

    /// What the desktop held when it asked for a frame. The reply settles
    /// against this, never against what the desktop holds by then.
    private struct PendingFrame {
        let outputID: UInt64
        let outputGeneration: UInt64
        let targetNs: UInt64
        let revision: UInt64
        let latched: LatchedFrame
        let clientDriven: Bool
    }
    private var pendingFrames: [FrameRequestID: PendingFrame] = [:]
    private var lastRequestSerial: UInt64 = 0

    private struct AcceptedFrame: Hashable {
        let outputID: UInt64
        let outputGeneration: UInt64
        let submissionID: UInt64
    }
    /// The request of every accepted frame whose flip or discard has not
    /// been reported, those on replaced bindings included.
    private var acceptedFrames: [AcceptedFrame: FrameRequestID] = [:]
    private struct Completion {
        var timing: FrameTiming?
        let refreshNs: UInt32
        let receiptOnly: Bool
    }
    private var completions: [AcceptedFrame: Completion] = [:]

    /// What the session lock lets each output show, nil while unlocked, and
    /// how often that changed: every publication carries both.
    private var lockComposition: [UInt64: Set<ContextID>]?
    private var lockGeneration: UInt64 = 0

    /// - Parameters:
    ///   - defaultScale: The fractional scale of an output nothing
    ///     configures.
    ///   - waylandDiagnostics: What the Wayland runtime traces.
    ///   - makeBackend: The output backend, given the server. Scenes reach it
    ///     only as publications.
    ///
    /// Returns nil when the Wayland display cannot be created.
    package init?(
        defaultScale: Double,
        waylandDiagnostics: WaylandRuntimeDiagnostics = WaylandRuntimeDiagnostics(),
        makeBackend: (NucleusCompositorServer) -> Backend
    ) {
        let resourceHost = SwiftResourceHost()
        let store = RetainedTreeStore(resourceHost: resourceHost)
        let hostBundle = NucleusAppHostBundle(resourceHost: resourceHost)
        let server = NucleusCompositorServer(snapshots: resourceHost.snapshots)
        let windowManager = WindowManager(server: server)
        let backend = makeBackend(server)
        server.layout.time = backend.time
        let frameDemand = DisplayFrameDemand(server: server, store: store)
        self.resourceHost = resourceHost
        self.store = store
        self.hostBundle = hostBundle
        self.server = server
        self.windowManager = windowManager
        self.backend = backend
        self.frameDemand = frameDemand
        let sceneAuthor = WindowSceneAuthor(
            commitSinkFactory: {
                RenderCommitSink(
                    store: store,
                    resourceHost: resourceHost,
                    runtimeHost: hostBundle.layersHost,
                    requestFrame: { frameDemand.requestFrame() })
            },
            presentedLayer: { layerID in
                guard let layer = store.presentedTree.get(layerID) else { return nil }
                let position = layer.effectivePosition()
                let bounds = layer.effectiveBounds()
                let unit = layer.composedTransform().mapRect(0, 0, 1, 1)
                return PresentedLayer(
                    x: Double(position.x), y: Double(position.y),
                    width: Double(bounds.w), height: Double(bounds.h),
                    offsetX: Double(unit.x), offsetY: Double(unit.y),
                    scaleX: Double(unit.w), scaleY: Double(unit.h))
            })
        self.sceneAuthor = sceneAuthor
        guard
            let wayland = WaylandRuntime(
                server: server, windowManager: windowManager, author: sceneAuthor,
                diagnostics: waylandDiagnostics)
        else { return nil }
        self.wayland = wayland
        observation = DesktopObservation(
            server: server, sceneAuthor: sceneAuthor, wayland: wayland)
        outputs = OutputTopology(
            defaultScale: defaultScale, server: server, windowManager: windowManager,
            backend: backend, frameDemand: frameDemand, waylandRuntime: wayland)
        backend.presentationSink = self
        server.displayPlanes = backend
        server.scenePublisher = self
    }

    /// Attach every connected output under `configuredOutputs`, advertising
    /// each as it attaches. Returns false when output discovery fails.
    package func activate(configuredOutputs: [OutputConfig]) async -> Bool {
        wayland.installOutputManagementDelegate(self)
        return await outputs.adoptConfiguration(configuredOutputs)
    }

    /// Start a change to the outputs. It runs to its first wait before this
    /// returns, and can end in a later turn.
    package func changeOutputs(_ change: @escaping @MainActor (OutputTopology) async -> Void) {
        let outputs = outputs
        Task.immediate { await change(outputs) }
    }

    /// Arm every output's clock from state: the tree animating or holding
    /// values an output has not presented, content updates and layout
    /// transactions waiting for a latch, and their deadlines. One-shot
    /// requests (input, damage) are already flags in the clocks. The loop
    /// calls this before it chooses how long to sleep, so a turn that leaves
    /// the tree animating wakes by the next refresh whatever its events and
    /// frames did.
    package func armFrames() {
        frameDemand.armAnimations()
        wayland.armLatches()
        let held = server.layout.displays.filter { $0.clock.awaiting == .publication }
        if !held.isEmpty, store.canPublish() {
            for display in held {
                display.clock.credited(.publication, nowNs: backend.time.nowNs)
            }
        }
    }

    /// When the next output's frame is composed: the earliest repaint
    /// deadline armed among `outputIDs` (nil: every output). Nil when none
    /// is armed.
    package func nextTickNs(outputIDs: Set<UInt64>? = nil) -> UInt64? {
        guard server.outputAvailability == .available else { return nil }
        let repaint = server.layout.displays.compactMap { display -> UInt64? in
            guard !outputs.changing.contains(display.id),
                outputIDs?.contains(display.id) ?? true
            else { return nil }
            return display.clock.nextTickNs
        }.min()
        return [repaint, wayland.nextCallbackNs(outputs: outputIDs)].compactMap { $0 }.min()
    }

    /// The earliest any output's next frame can start composing, from
    /// `nowNs`. Nil when no output can want one soon.
    package func nextCompositionNs(nowNs: UInt64) -> UInt64? {
        guard server.outputAvailability == .available else { return nil }
        return server.layout.displays.compactMap { $0.clock.nextCompositionNs(nowNs: nowNs) }
            .min()
    }

    /// Ask the backend for a frame on every output in `outputIDs` (nil: every
    /// output) whose repaint deadline the backend's time has reached, each
    /// aimed at the presentation its clock armed it for. Each request's
    /// outcome is its reply, which `outputReplied` settles.
    ///
    /// - Parameter outputIDs: The outputs that may compose; nil means every
    ///   output.
    package func renderDueOutputs(outputIDs: Set<UInt64>? = nil) {
        guard server.outputAvailability == .available else { return }
        let nowNs = backend.time.nowNs
        // A real submission in this turn takes its callbacks first.
        defer { wayland.serviceCallbacks(nowNs: backend.time.nowNs, outputs: outputIDs) }
        var due: [(display: Display, request: FrameRequestID, targetNs: UInt64)] = []
        for display in server.layout.displays where outputIDs?.contains(display.id) ?? true {
            guard !outputs.changing.contains(display.id) else { continue }
            let demand = display.clock.demand
            let request = FrameRequestID(serial: lastRequestSerial &+ 1)
            guard let target = display.clock.tick(nowNs: nowNs, as: request) else { continue }
            lastRequestSerial = request.serial
            due.append((display, request, target))
            if traceFrameDemand {
                logRuntime(
                    "frame-demand: output=\(display.id) reasons=0x\(String(demand.rawValue, radix: 16)) target=\(target) lead=\(display.clock.leadNs)"
                )
            }
        }
        guard !due.isEmpty else { return }
        let targets = Dictionary(uniqueKeysWithValues: due.map { ($0.display.id, $0.targetNs) })
        // The latch: layout transactions that are ready apply, and the scene
        // publishes what changed since the last frame, once for every output
        // composing now.
        wayland.latchScene(nowNs: nowNs, targets: targets)
        let latchedNs = backend.time.nowNs
        for (display, _, _) in due {
            display.clock.sceneLatched(nowNs: latchedNs)
        }
        latchLock()
        wayland.choosePacingOutputs(tree: store.presentedTree, lock: lockComposition)
        for (display, _, _) in due { wayland.latchCaptureCursor(outputID: display.id) }
        let scanout = scanoutCandidates()
        let dispatch = Trace.beginZone("desktop.render_dispatch")
        for frame in due.sorted(by: { $0.targetNs < $1.targetNs }) {
            requestFrame(
                frame.request, on: frame.display, targetNs: frame.targetNs,
                scanout: scanout[frame.display.id])
        }
        dispatch.end()
        // FIFO waits for a latching deadline. Passing that deadline says
        // nothing about sampling, acceptance or presentation.
        wayland.finishContentLatch(nowNs: nowNs, targets: targets)
    }

    /// What each output's display may show by itself in the latched scene: a
    /// fullscreen client's buffer. Those clients' feedback offers them the
    /// layouts their output scans out, and every client's feedback follows
    /// the GPUs that show its surfaces.
    private func scanoutCandidates() -> [UInt64: ScanoutCandidate] {
        let facts = wayland.scanoutFacts()
        wayland.refreshDmabufFeedback(facts)
        var candidates: [UInt64: ScanoutCandidate] = [:]
        for display in server.layout.displays {
            let rect = display.logicalRect
            let pixels = display.pixelSize
            candidates[display.id] = facts[display.id]?.primaryPlane(
                x: rect.x, y: rect.y, width: rect.width, height: rect.height,
                pixelWidth: pixels.width, pixelHeight: pixels.height)
        }
        return candidates
    }

    /// Take what the session lock lets each output show now; every
    /// publication from here on carries it.
    private func latchLock() {
        let lock = wayland.sessionLockComposition()
        if lock != lockComposition { lockGeneration &+= 1 }
        lockComposition = lock
    }

    /// Publish the scene as it is now, for the backend or its render service
    /// to adopt. Nil when the store has no room: a release on its way makes
    /// some, and otherwise only the renderer's own baseline holds it.
    private func publishScene() -> ScenePublication? {
        // Each display's frame holds a revision until its display answers, and
        // each renderer one to compare the next with.
        store.readers =
            server.layout.displays.count + max(server.renderDevices.count, 1) - 1
        if let publication = store.publishScene(
            lockComposition: lockComposition, lockGeneration: lockGeneration)
        {
            return publication
        }
        if store.snapshotUsage.pending == 0 { backend.releaseSceneBaseline() }
        return nil
    }

    /// Publish the scene as `display` shows it at `targetNs` and ask for the
    /// frame. What the reply settles is recorded first, so the backend may
    /// answer at any time after.
    private func requestFrame(
        _ id: FrameRequestID, on display: Display, targetNs: UInt64, scanout: ScanoutCandidate?
    ) {
        let outputID = display.id
        guard let generation = outputs.bindings[outputID] else {
            display.clock.retry(id, nowNs: backend.time.nowNs)
            return
        }
        store.prepareFrame(atPresentationNs: targetNs)
        guard let publication = publishScene() else {
            display.clock.publicationDenied(id)
            if traceFrameDemand {
                logRuntime("frame-demand: output=\(outputID) request=\(id.serial) unpublished")
            }
            updateCursor(on: display)
            return
        }
        // The frame carries the cursor as it is now, which the backend
        // authorizes before it starts.
        let cursor = server.outputCursor(on: outputID)
        display.cursor = cursor
        let latched = wayland.latchFrame(outputID: outputID)
        pendingFrames[id] = PendingFrame(
            outputID: outputID, outputGeneration: generation, targetNs: targetNs,
            revision: publication.scene.revision, latched: latched,
            clientDriven: display.clock.composingClientUpdate)
        backend.render(
            OutputFrameRequest(
                id: id, outputID: outputID, outputGeneration: generation, targetNs: targetNs,
                bounds: latched.bounds, publication: publication, cursor: cursor,
                colorAdjustment: OutputColorAdjustment(
                    nightLightKelvin: server.nightLightKelvin, gammaRamp: display.gammaRamp),
                scanout: scanout))
    }
}

extension Desktop: CurrentScenePublisher {
    package func publishCurrentScene() -> ScenePublication? {
        latchLock()
        store.settleOnPreparedFrame()
        return publishScene()
    }

    package func currentLockGeneration() -> UInt64 {
        latchLock()
        return lockGeneration
    }
}

/// Each output's commits and flips drive its clock, the session-lock present
/// ack, and the client-facing tick: `wl_surface.frame` and
/// `wp_presentation_feedback`. The `locked` security invariant is confirmed
/// by a real present here; the author-time blank filter in the scene author
/// is the other half.
extension Desktop: OutputPresentationSink {
    package func outputReady(outputID: UInt64, request: FrameRequestID) {
        server.layout.display(id: outputID)?.clock.credited(
            .binding(request), nowNs: backend.time.nowNs)
    }

    /// Settle a frame request against what the desktop held when it made
    /// it. The clock takes the reply only while it still awaits that request:
    /// a binding replaced or suspended since has moved on, and then the
    /// reply only drains what the frame held.
    package func outputReplied(_ reply: OutputFrameReply) {
        guard let frame = pendingFrames.removeValue(forKey: reply.request) else {
            preconditionFailure("a frame request has one reply")
        }
        let outputID = frame.outputID
        let nowNs = backend.time.nowNs
        let display = server.layout.display(id: outputID)
        if traceFrameDemand {
            logRuntime(
                "frame-demand: output=\(outputID) request=\(reply.request.serial) \(reply.result)")
        }
        switch reply.result {
        case .submitted(let submission):
            accept(submission, of: frame, reply: reply, on: display)
        case .unchanged:
            if let display,
                display.clock.unchanged(reply.request, revision: frame.revision, nowNs: nowNs)
            {
                wayland.noteUnchanged(frame.latched, targetNs: frame.targetNs)
                observation.noteUnchanged(outputID: outputID)
            } else {
                wayland.noteNotShown(frame.latched)
            }
        case .blocked:
            display?.clock.blocked(reply.request)
            wayland.noteNotShown(frame.latched)
        case .rejected, .failed:
            if display?.clock.retry(reply.request, nowNs: nowNs) == true {
                observation.noteRejection(
                    outputID: outputID, generation: frame.outputGeneration, reply: reply)
            }
            wayland.noteNotShown(frame.latched)
        }
        if let copies = reply.copies {
            var submission: OutputSubmission?
            if case .submitted(let submitted) = reply.result { submission = submitted }
            wayland.noteTaken(
                copies, outputID: outputID, submissionID: submission?.submissionID,
                directScanout: submission?.directScanout ?? false)
        }
        if let display { updateCursor(on: display) }
        frameDemand.settlePresented()
        onFrameReply?(outputID)
    }

    private func accept(
        _ submission: OutputSubmission, of frame: PendingFrame, reply: OutputFrameReply,
        on display: Display?
    ) {
        acceptedFrames[
            AcceptedFrame(
                outputID: frame.outputID, outputGeneration: submission.outputGeneration,
                submissionID: submission.submissionID)] = reply.request
        if Trace.enabled {
            let zone = Trace.beginZone("desktop.accept")
            Trace.plot("frame.output", frame.outputID)
            Trace.plot("frame.request_id", reply.request.serial)
            Trace.plot("frame.generation", submission.outputGeneration)
            Trace.plot("frame.submission", submission.submissionID)
            Trace.plot("frame.serial", submission.frameSerial ?? 0)
            Trace.plot("frame.revision", frame.revision)
            Trace.plot("frame.in_flight", UInt64(acceptedFrames.count))
            Trace.plot("frame.direct", UInt64(submission.directScanout ? 1 : 0))
            Trace.plot("frame.covered", UInt64(reply.decision?.overlayPlane == true ? 1 : 0))
            Trace.plot("frame.copy", UInt64(reply.decision?.copy == true ? 1 : 0))
            Trace.plot("frame.pipelines", submission.compiledPipelines)
            Trace.plot("frame.views", UInt64(submission.contributions.count))
            if let timing = display?.clock.composing, timing.request == reply.request {
                Trace.plot("frame.target", timing.targetNs)
                Trace.plot("frame.armed_ns", timing.armedNs)
                Trace.plot("frame.earliest_ns", timing.earliestNs)
                if let cutoff = timing.previousCutoffNs {
                    Trace.plot("frame.previous_cutoff_ns", cutoff)
                }
                if let phase = timing.phaseNs { Trace.plot("frame.phase_ns", phase) }
                Trace.plot("frame.scheduled", timing.scheduledNs)
                Trace.plot("frame.latch", timing.latchNs)
                if let scene = timing.sceneNs { Trace.plot("frame.scene", scene) }
                if let requested = timing.requestedNs { Trace.plot("frame.request", requested) }
            }
            Trace.plot("frame.submit", submission.acceptedNs)
            zone.end()
        }
        if let display,
            display.clock.submitted(
                reply.request, revision: frame.revision,
                path: !submission.directScanout
                    ? .composed : reply.decision?.overlayPlane == true ? .covered : .direct,
                acceptedNs: submission.acceptedNs,
                compiledPipelines: submission.compiledPipelines)
        {
            frameDemand.didSubmit(display)
            observation.noteSubmitted(
                submission, decision: reply.decision, hdr: display.state.color.hdr != nil)
        }
        wayland.noteSubmitted(
            frame.latched,
            outputGeneration: submission.outputGeneration,
            submissionID: submission.submissionID,
            contributions: submission.contributions,
            clientDriven: frame.clientDriven)
    }

    /// Take the request of an accepted frame whose flip or discard arrived.
    private func takeAccepted(
        outputID: UInt64, outputGeneration: UInt64, submissionID: UInt64
    ) -> FrameRequestID? {
        acceptedFrames.removeValue(
            forKey: AcceptedFrame(
                outputID: outputID, outputGeneration: outputGeneration,
                submissionID: submissionID))
    }

    package func outputCompleted(_ presentation: OutputPresentation) {
        outputs.retryDraining()
        let outputID = presentation.outputID
        guard
            let request = takeAccepted(
                outputID: outputID, outputGeneration: presentation.outputGeneration,
                submissionID: presentation.submissionID)
        else { return }
        let display = server.layout.display(id: outputID)
        var timing: FrameTiming?
        if let display, display.clock.awaitsFlip(of: request) {
            let nowNs = backend.time.nowNs
            display.clock.setVariableRefresh(presentation.variableRefresh, nowNs: nowNs)
            timing = display.clock.presented(
                request, atNs: presentation.presentationNs, readyNs: presentation.readyNs,
                nowNs: nowNs, receiptOnly: presentation.receiptOnly)
            frameDemand.didComplete(display, timing: timing)
        }
        // Under variable refresh the mode's rate is the panel's fastest.
        let refreshNs = UInt32(truncatingIfNeeded: display?.clock.refreshNs ?? 16_666_666)
        let key = AcceptedFrame(
            outputID: outputID, outputGeneration: presentation.outputGeneration,
            submissionID: presentation.submissionID)
        completions[key] = Completion(
            timing: timing, refreshNs: refreshNs, receiptOnly: presentation.receiptOnly)
    }

    package func outputPresented(_ presentation: OutputPresentation) {
        let outputID = presentation.outputID
        let key = AcceptedFrame(
            outputID: outputID, outputGeneration: presentation.outputGeneration,
            submissionID: presentation.submissionID)
        guard var completion = completions.removeValue(forKey: key) else { return }
        if !presentation.receiptOnly,
            outputs.bindings[outputID] == presentation.outputGeneration,
            let display = server.layout.display(id: outputID),
            var timing = completion.timing
        {
            if completion.receiptOnly {
                timing = display.clock.imagePresented(timing, atNs: presentation.presentationNs)
                completion.timing = timing
            }
            frameDemand.didPresent(display, atNs: presentation.presentationNs, timing: timing)
        }
        let refreshNs = completion.refreshNs
        let feedbackNs = backend.time.nowNs
        wayland.notePresented(
            outputID, presentation.outputGeneration, presentation.submissionID,
            presentation.presentationNs, presentation.receiptOnly ? 0 : refreshNs,
            presentation.sequence,
            refreshCount: presentation.refreshCount,
            variableRefresh: presentation.variableRefresh, hardwareFlip: presentation.hardwareFlip)
        if Trace.enabled {
            let zone = Trace.beginZone("desktop.flip")
            Trace.plot("frame.output", outputID)
            Trace.plot("frame.generation", presentation.outputGeneration)
            Trace.plot("frame.submission", presentation.submissionID)
            Trace.plot("frame.present", presentation.presentationNs)
            Trace.plot("frame.feedback_ns", feedbackNs)
            Trace.plot("frame.receipt_only", UInt64(presentation.receiptOnly ? 1 : 0))
            if presentation.hardwareFlip, !presentation.receiptOnly,
                let missed = completion.timing?.missedDeadline
            {
                Trace.plot("frame.missed_deadline", UInt64(missed ? 1 : 0))
            }
            if let ready = presentation.readyNs { Trace.plot("frame.ready", ready) }
            zone.end()
        }
        observation.notePresented(presentation, timing: completion.timing)
        onPresentation?()
    }

    package func outputPresentationDiscarded(
        outputID: UInt64, outputGeneration: UInt64, submissionID: UInt64
    ) {
        outputs.retryDraining()
        guard
            let request = takeAccepted(
                outputID: outputID, outputGeneration: outputGeneration,
                submissionID: submissionID)
        else { return }
        if let display = server.layout.display(id: outputID),
            display.clock.awaitsFlip(of: request)
        {
            display.clock.discarded(request, nowNs: backend.time.nowNs)
        }
        if Trace.enabled {
            let zone = Trace.beginZone("desktop.discard")
            Trace.plot("frame.output", outputID)
            Trace.plot("frame.generation", outputGeneration)
            Trace.plot("frame.submission", submissionID)
            zone.end()
        }
        observation.noteDiscarded(outputID: outputID, submissionID: submissionID)
        wayland.discardSubmitted(
            outputID: outputID,
            outputGeneration: outputGeneration,
            submissionID: submissionID)
    }

    package func outputPhase(outputID: UInt64, timestampNs: UInt64, imageErrorNs: UInt64?) {
        server.layout.display(id: outputID)?.clock.observePhase(
            atNs: timestampNs, imageErrorNs: imageErrorNs, nowNs: backend.time.nowNs)
    }

    package func outputCursorPresented(_ presentation: OutputCursorPresentation) {
        // A retirement waits for every flip of the outputs it disables.
        outputs.retryDraining()
        guard let display = server.layout.display(id: presentation.outputID) else { return }
        observation.noteCursorPresented(presentation)
        if presentation.isVblank {
            display.clock.cursorPresented(atNs: presentation.presentationNs)
        }
        wayland.noteCursorPresented(outputID: presentation.outputID)
    }

    package func outputCursorRefused(outputID: UInt64) {
        guard let display = server.layout.display(id: outputID) else { return }
        updateCursor(on: display)
    }

    /// A reply can leave `display`'s frames holding a cursor other than the
    /// one authorized, or the plane can refuse it: a frame shows it then.
    private func updateCursor(on display: Display) {
        guard !outputs.changing.contains(display.id) else { return }
        server.updateCursor(on: display)
    }
}

/// A display configuration that arrived over the wire applies through the
/// output topology owner, which validates it against every connected output
/// and applies it atomically.
extension Desktop: OutputManagementDelegate {
    package func configureOutputs(
        _ requests: [OutputConfigurationRequest], testing: Bool,
        isLive: @escaping @MainActor () -> Bool,
        finish: @escaping @MainActor (OutputConfigurationResult) -> Void
    ) {
        changeOutputs { outputs in
            finish(await outputs.apply(requests, testing: testing, isLive: isLive))
        }
    }
}
