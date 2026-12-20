package import AppHostBundle
package import CompositorRenderRuntime
package import CompositorServer
package import CompositorWaylandRuntime
package import CompositorWindowManager
package import CompositorWindowScene
package import NucleusConfig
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
    /// Called for each frame the GPU composed, with its output's refresh
    /// period. A client buffer scanned out directly composes nothing.
    var onComposition: ((_ refreshNs: UInt64, _ repeatedOverrun: Bool) -> Void)?
    private var overruns = CompositionOverruns()
    /// Log each due output's redraw reasons and whether it submitted.
    package var traceFrameDemand = false
    /// Work waiting for each output's next composition to end.
    private var afterComposition: [UInt64: [@MainActor () -> Void]] = [:]
    private var composingLock: UInt64?
    private var submittedFrames: [UInt64: (generation: UInt64, submission: UInt64)] = [:]

    /// - Parameters:
    ///   - defaultScale: The fractional scale of an output nothing
    ///     configures.
    ///   - waylandDiagnostics: What the Wayland runtime traces.
    ///   - makeBackend: The output backend, given the server and the tree it
    ///     presents.
    ///
    /// Returns nil when the Wayland display cannot be created.
    package init?(
        defaultScale: Double,
        waylandDiagnostics: WaylandRuntimeDiagnostics = WaylandRuntimeDiagnostics(),
        makeBackend: (NucleusCompositorServer, RetainedTreeStore) -> Backend
    ) {
        let resourceHost = SwiftResourceHost()
        let store = RetainedTreeStore(resourceHost: resourceHost)
        let hostBundle = NucleusAppHostBundle(resourceHost: resourceHost)
        let server = NucleusCompositorServer()
        let windowManager = WindowManager(server: server)
        let backend = makeBackend(server, store)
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
                    requestFrame: { frameDemand.sceneCommitted() })
            },
            presentedValue: { layerID, keyPath in
                let path: RenderAnimationKeyPath
                switch keyPath {
                case .positionX: path = .positionX
                case .positionY: path = .positionY
                case .boundsW: path = .boundsWidth
                case .boundsH: path = .boundsHeight
                case .opacity: path = .opacity
                default: return nil
                }
                guard
                    case .scalar(let value)? = store.presentationValue(
                        layerID: layerID, keyPath: path)
                else { return nil }
                return Double(value)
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
        server.cursorPlane = backend
    }

    /// Attach every connected output under `configuredOutputs`, advertising
    /// each as it attaches. Returns false when output discovery fails.
    package func activate(configuredOutputs: [OutputConfig]) -> Bool {
        wayland.installOutputManagementDelegate(self)
        return outputs.adoptConfiguration(configuredOutputs)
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
    }

    /// When the next output's frame is composed: the earliest repaint
    /// deadline armed among `outputIDs` (nil: every output). Nil when none
    /// is armed.
    package func nextTickNs(outputIDs: Set<UInt64>? = nil) -> UInt64? {
        guard server.outputAvailability == .available else { return nil }
        let repaint = server.layout.displays.compactMap { display -> UInt64? in
            guard !outputs.draining.contains(display.id),
                outputIDs?.contains(display.id) ?? true
            else { return nil }
            return display.clock.nextTickNs
        }.min()
        return [repaint, wayland.nextCallbackNs(outputs: outputIDs)].compactMap { $0 }.min()
    }

    /// Compose and submit a frame on every output in `outputIDs` (nil: every
    /// output) whose repaint deadline the backend's time has reached, each
    /// aimed at the presentation its clock armed it for.
    ///
    /// - Parameters:
    ///   - outputIDs: The outputs that may compose; nil means every output.
    ///   - prepare: Runs after the scene is authored and before the backend
    ///     renders, for state only that backend has.
    /// - Returns: What happened on each due output.
    @discardableResult
    package func renderDueOutputs(
        outputIDs: Set<UInt64>? = nil,
        prepare: (Backend) -> Void = { _ in }
    ) -> [UInt64: OutputAttempt] {
        guard server.outputAvailability == .available else { return [:] }
        let nowNs = backend.time.nowNs
        // A real submission in this turn takes its callbacks first.
        defer { wayland.serviceCallbacks(nowNs: backend.time.nowNs, outputs: outputIDs) }
        var due: [Display] = []
        var presentations: [UInt64: UInt64] = [:]
        for display in server.layout.displays where outputIDs?.contains(display.id) ?? true {
            guard !outputs.draining.contains(display.id) else { continue }
            let demand = display.clock.demand
            guard let target = display.clock.tick(nowNs: nowNs) else { continue }
            due.append(display)
            presentations[display.id] = target
            if traceFrameDemand {
                logRuntime(
                    "frame-demand: output=\(display.id) reasons=0x\(String(demand.rawValue, radix: 16)) target=\(target) lead=\(display.clock.leadNs)"
                )
            }
        }
        guard !due.isEmpty else { return [:] }
        // The latch: layout transactions that are ready apply, and the scene
        // publishes what changed since the last frame, once for every output
        // composing now.
        wayland.latchScene(nowNs: nowNs, targets: presentations)
        let latchedNs = backend.time.nowNs
        for display in due {
            display.clock.sceneLatched(nowNs: latchedNs)
        }
        composingLock = wayland.sessionLockGeneration
        let lock = wayland.sessionLockComposition()
        backend.setLockComposition(lock)
        wayland.choosePacingOutputs(tree: store.snapshot(), lock: lock)
        for display in due {
            backend.updateCursor(outputID: display.id, image: server.outputCursor(on: display.id))
            wayland.latchCaptureCursor(outputID: display.id)
        }
        prepare(backend)
        let dispatch = Trace.beginZone("desktop.render_dispatch")
        let attempts = backend.renderOutputs(presentations)
        dispatch.end()
        composingLock = nil
        wayland.renderPassEnded()
        // FIFO waits for a latching deadline. Passing that deadline says
        // nothing about sampling, acceptance or presentation.
        wayland.finishContentLatch(nowNs: nowNs, targets: presentations)
        for display in due {
            guard let attempt = attempts[display.id] else {
                preconditionFailure("missing outcome for due output")
            }
            if traceFrameDemand { logRuntime("frame-demand: output=\(display.id) \(attempt)") }
            switch attempt.outcome {
            case .submitted:
                // The synchronous submission already installed the flight.
                break
            case .unchanged:
                display.clock.unchanged(nowNs: backend.time.nowNs)
                wayland.estimateCallbacks(outputID: display.id, targetNs: attempt.targetNs)
                observation.noteUnchanged(outputID: display.id)
            case .blocked:
                guard let generation = attempt.generation else {
                    preconditionFailure("blocked output has no binding")
                }
                display.clock.blocked(generation: generation)
                continue
            case .rejected, .failed:
                observation.noteRejection(outputID: display.id, attempt: attempt)
                display.clock.retry(nowNs: backend.time.nowNs)
                continue
            }
            display.clock.acknowledgedRevision = attempt.revision
            for work in afterComposition.removeValue(forKey: display.id) ?? [] {
                work()
            }
        }
        return attempts
    }

    /// Run `work` once `outputID`'s next frame is composed, which this asks
    /// for: what it reads of the output's composition then reflects the
    /// desktop as it is now. False, without running it, for an unknown
    /// output.
    package func afterNextComposition(
        of outputID: UInt64, _ work: @escaping @MainActor () -> Void
    ) -> Bool {
        guard let display = server.layout.display(id: outputID) else { return false }
        afterComposition[outputID, default: []].append(work)
        display.requestRedraw(.screencopy)
        return true
    }
}

/// Each output's commits and flips drive its clock, the session-lock present
/// ack, and the client-facing tick: `wl_surface.frame` and
/// `wp_presentation_feedback`. The `locked` security invariant is confirmed
/// by a real present here; the author-time blank filter in the scene author
/// is the other half.
extension Desktop: OutputPresentationSink {
    package func outputReady(outputID: UInt64, generation: UInt64) {
        server.layout.display(id: outputID)?.clock.ready(
            generation: generation, nowNs: backend.time.nowNs)
    }

    package func outputSubmitted(_ submission: OutputSubmission) {
        guard let display = server.layout.display(id: submission.outputID) else { return }
        let submittedNs = backend.time.nowNs
        submittedFrames[submission.outputID] = (
            submission.outputGeneration, submission.submissionID
        )
        if Trace.enabled {
            let zone = Trace.beginZone("desktop.accept")
            Trace.plot("frame.output", submission.outputID)
            Trace.plot("frame.generation", submission.outputGeneration)
            Trace.plot("frame.submission", submission.submissionID)
            Trace.plot("frame.serial", submission.frameSerial ?? 0)
            Trace.plot("frame.revision", store.revision)
            Trace.plot("frame.in_flight", UInt64(submittedFrames.count))
            Trace.plot("frame.direct", UInt64(submission.directScanout ? 1 : 0))
            Trace.plot("frame.prime", UInt64(submission.decision?.copy == true ? 1 : 0))
            Trace.plot("frame.pipelines", submission.compiledPipelines)
            Trace.plot("frame.views", UInt64(submission.contributions.count))
            if let timing = display.clock.composing {
                Trace.plot("frame.target", timing.targetNs)
                Trace.plot("frame.scheduled", timing.scheduledNs)
                Trace.plot("frame.latch", timing.latchNs)
                if let scene = timing.sceneNs { Trace.plot("frame.scene", scene) }
                if let requested = timing.requestedNs { Trace.plot("frame.request", requested) }
            }
            Trace.plot("frame.submit", submittedNs)
            zone.end()
        }
        let clientDriven = display.clock.composingClientUpdate
        let repeatedOverrun = overruns.continues(
            output: submission.outputID, generation: submission.outputGeneration,
            clock: display.clock, request: display.clock.composing?.requestedNs)
        _ = display.clock.submitted(
            nowNs: submittedNs, compiledPipelines: submission.compiledPipelines)
        frameDemand.didSubmit(display)
        if !submission.directScanout {
            onComposition?(display.clock.refreshNs, repeatedOverrun)
        }
        observation.noteSubmitted(submission, hdr: display.state.color.hdr != nil)
        wayland.noteSubmitted(
            outputID: submission.outputID,
            outputGeneration: submission.outputGeneration,
            submissionID: submission.submissionID,
            contributions: submission.contributions, lockGeneration: composingLock,
            clientDriven: clientDriven)
    }

    package func outputPresented(_ presentation: OutputPresentation) {
        // The backend's presentation timestamp and sequence, never a
        // re-sampled wall clock, drive the clock's grid, the session-lock
        // ack, and the client-facing tick.
        let outputID = presentation.outputID
        guard let frame = submittedFrames[outputID],
            frame == (presentation.outputGeneration, presentation.submissionID)
        else { return }
        submittedFrames[outputID] = nil
        let display = server.layout.display(id: outputID)
        if let display {
            let nowNs = backend.time.nowNs
            let target: UInt64?
            if case .frame(_, let timing) = display.clock.flight {
                target = timing.targetNs
            } else {
                target = nil
            }
            display.clock.setVariableRefresh(presentation.variableRefresh, nowNs: nowNs)
            overruns.presented(presentation, clock: display.clock)
            display.clock.presented(
                atNs: presentation.presentationNs, readyNs: presentation.readyNs, nowNs: nowNs)
            frameDemand.didPresent(
                display, presentationNs: presentation.presentationNs, targetNs: target)
            commitPendingCursor(display)
        }
        // Under variable refresh the mode's rate is the panel's fastest.
        let refreshNs = UInt32(truncatingIfNeeded: display?.clock.refreshNs ?? 16_666_666)
        wayland.notePresented(
            outputID, presentation.outputGeneration, presentation.submissionID,
            presentation.presentationNs, refreshNs, presentation.sequence,
            variableRefresh: presentation.variableRefresh, hardwareFlip: presentation.hardwareFlip)
        if Trace.enabled {
            let zone = Trace.beginZone("desktop.flip")
            Trace.plot("frame.output", outputID)
            Trace.plot("frame.generation", presentation.outputGeneration)
            Trace.plot("frame.submission", presentation.submissionID)
            Trace.plot("frame.present", presentation.presentationNs)
            if let ready = presentation.readyNs { Trace.plot("frame.ready", ready) }
            zone.end()
        }
        observation.notePresented(presentation, timing: display?.clock.lastPresented)
        onPresentation?()
    }

    package func outputPresentationDiscarded(
        outputID: UInt64, outputGeneration: UInt64, submissionID: UInt64
    ) {
        guard let frame = submittedFrames[outputID], frame == (outputGeneration, submissionID)
        else { return }
        submittedFrames[outputID] = nil
        if let display = server.layout.display(id: outputID) {
            // The flip itself completed, but its timestamp was unusable: the
            // grid keeps its phase and the frame composes again.
            display.clock.discarded(nowNs: backend.time.nowNs)
            overruns = CompositionOverruns()
            commitPendingCursor(display)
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

    package func outputCursorSubmitted(outputID: UInt64) {
        observation.noteCursorSubmitted(outputID: outputID)
    }

    package func outputCursorPresented(outputID: UInt64, presentationNs: UInt64, sequence: UInt64) {
        guard let display = server.layout.display(id: outputID) else { return }
        observation.noteCursorPresented(
            outputID: outputID, sequence: sequence, presentationNs: presentationNs)
        display.clock.cursorPresented(atNs: presentationNs, nowNs: backend.time.nowNs)
        wayland.noteCursorPresented(outputID: outputID)
        commitPendingCursor(display)
    }

    /// The cursor that moved while `display`'s pipeline was busy commits now,
    /// once per flip, unless a frame due before the next vblank carries it.
    private func commitPendingCursor(_ display: Display) {
        guard !outputs.draining.contains(display.id) else { return }
        guard display.clock.takeCursorCommit(nowNs: backend.time.nowNs) else { return }
        backend.updateCursor(outputID: display.id, image: server.outputCursor(on: display.id))
        let events = server.events
        if backend.commitCursor(outputID: display.id, x: events.cursorX, y: events.cursorY) {
            display.clock.cursorCommitted()
        } else {
            display.requestRedraw(.cursor)
        }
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
        outputs.apply(requests, testing: testing, isLive: isLive, finish: finish)
    }
}
