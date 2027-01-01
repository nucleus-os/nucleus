import Glibc
internal import AppHostBundle
import CompositorPolicy
internal import CompositorRenderRuntime
internal import CompositorRendererLinux
import CompositorRenderSession
internal import CompositorServer  // private framework implementation
import CompositorServerTypes
import CompositorSignalC
internal import CompositorWaylandRuntime
internal import CompositorWindowManager
internal import CompositorWindowScene
internal import BitmeadowConfig
import BitmeadowDiagnostics
import LinuxDBus
import LinuxReactor
import RenderHost
internal import RenderModel
internal import BitmeadowSessionProtocol
internal import ControlProtocol
internal import ControlTransport
import Tracy

// The compositor runtime root. `CompositorRuntime` owns the awaitable Linux host
// reactor, brings the compositor up (CompositorBringup.swift),
// and tears it down. It is the single composition root: bring-up, the loop, dispatch,
// and teardown are all Swift, calling the platform-fd owners (DRM session + render
// runtime in CompositorRenderRuntime and input / xwm / router hosts in
// CompositorWaylandRuntime) by direct Swift call.
//
// The runtime state stays main-actor isolated, while each wait suspends that actor.
// The shared reactor owns io_uring registration, cancellation, submission, stale
// completion rejection, and deadline/control eventfds. This type only describes
// live interests and routes readiness to the source that owns each descriptor.
@MainActor
final class CompositorRuntime {
    private static let loopKindShift: UInt64 = 56
    private static let instMask: UInt64 = (UInt64(1) << 56) - 1

    private enum LoopKind: UInt8 {
        case seat = 3
        case input = 4
        case udev = 9
        case xwaylandListen = 14
        case xwaylandReady = 15
        case xwaylandXwm = 16
        case xwaylandTrace = 17
        case waylandLoop = 21
        case exitSignal = 22
        case configService = 25
        case controlService = 26
        case shellPolicyAttachment = 27
        case shellPolicy = 28
        case bufferReadiness = 31
        case xwaylandTransfer = 32
        case wakeRequests = 33
        case memoryPressure = 34
    }

    private let scheduling = DesktopScheduling.detect()
    private let reactor: LinuxHostReactor
    private let exitSignalFD: Int32
    let drmSession = DrmSession()
    let renderWake: CompositorRenderWakeSink
    /// The desktop this session shows, over the seat's DRM connectors.
    let desktop: Desktop<DRMOutputBackend>
    let policyServices: CompositorPolicyServices
    /// Nil when the kernel reports no memory pressure.
    private let memoryPressure = LinuxMemoryPressure()
    var readinessReporter: SessionReadinessReporter?
    let configuration: SessionConfiguration
    var liveConfiguration: RenderServerConfiguration
    /// When night light is next evaluated, on the monotonic clock; nil while
    /// the configuration never changes it.
    var nightLightDeadlineNs: UInt64? = 0
    var configurationEpoch: ConfigurationServiceEpoch
    var configurationGeneration: ConfigurationGeneration
    let configurationChannel: ConfigurationClientChannel?
    let controlChannel: CompositorControlChannel
    /// Whether the session is locked, as the supervisor last heard.
    var reportedSessionLock: Bool
    let shellPolicyAttachments: ShellPolicyAttachmentChannel?
    var shellPolicyChannel: ShellPolicyChannel?
    var offeredWindowMenuID: UInt64?
    /// The recordings `record` requests started, by the session's request id.
    var recordings: [UInt64: OutputRecording] = [:]
    /// The session bus's requests to keep the display on, while it answers.
    private var wakeRequests: WakeRequests?
    private var exitRequested = false
    /// The user quit the session, which the exit status tells the supervisor.
    private(set) var endsSession = false
    /// The switch to another session under way.
    private var departure: Departure?
    private struct Departure {
        var vt: Int32
        /// Whether the seat was asked for the session.
        var requested = false
        /// When to ask whatever the displays answered or, once asked, to
        /// conclude that the seat stays here.
        var deadlineNs: UInt64
    }
    private var paused = false
    /// The wait for the display, once the session ends.
    private var shutdown: SessionShutdown?
    /// The renderer or the display, once its thread is given up for one
    /// that does not come back from its driver, or for a device that
    /// finishes nothing. Nothing can end it, so the process ends without it.
    private(set) var abandonedOwner: BusyOwner.Role?
    /// How long the renderer's or the display's thread may spend on one piece
    /// of work. Bringing up a replacement device and compiling its pipelines
    /// from an empty cache take a fraction of it.
    static let ownerLimitNanoseconds: UInt64 = 10_000_000_000
    var shutdownDisposition = SessionShutdown.Disposition.outputsDisabled
    // Frame pacing is deadline-driven off each output's DisplayLink (vblank-phased predicted
    // present, corrected by real page-flip timestamps); `frameIntervalNs` is only the fallback
    // wait before any output exists. There is no free-running frame clock.

    private var loopTurns: UInt64 = 0
    private var idleWakeupWindowStartNs =
        CompositorRuntime.monotonicNowNs()
    private var idleWakeupsInWindow: UInt64 = 0

    init?(
        configuration: SessionConfiguration = .defaults,
        liveConfiguration: RenderServerConfiguration =
            BitmeadowConfiguration.defaults.renderServerProjection,
        configurationEpoch: ConfigurationServiceEpoch =
            ConfigurationServiceEpoch(high: 0, low: 0),
        configurationGeneration: ConfigurationGeneration =
            ConfigurationGeneration(rawValue: 0),
        configurationChannel: ConfigurationClientChannel? = nil,
        controlChannel: CompositorControlChannel,
        shellPolicyAttachments:
            ShellPolicyAttachmentChannel? = nil,
        readinessReporter: SessionReadinessReporter? = nil,
        startsLocked: Bool = false,
        sessionBus: String? = nil
    ) {
        let exitSignalFD = bitmeadow_compositor_create_exit_signal_fd()
        guard exitSignalFD >= 0 else { return nil }
        guard let reactor = try? LinuxHostReactor(queueDepth: 256) else {
            close(exitSignalFD)
            return nil
        }
        self.reactor = reactor
        self.exitSignalFD = exitSignalFD
        self.renderWake = CompositorRenderWakeSink { reactor.wake() }
        self.configuration = configuration
        self.liveConfiguration = liveConfiguration
        self.configurationEpoch = configurationEpoch
        self.configurationGeneration = configurationGeneration
        self.configurationChannel = configurationChannel
        self.controlChannel = controlChannel
        reportedSessionLock = startsLocked
        self.shellPolicyAttachments = shellPolicyAttachments
        self.readinessReporter = readinessReporter
        guard
            let desktop = Desktop(
                defaultScale: configuration.outputScale,
                waylandDiagnostics: WaylandRuntimeDiagnostics(
                    traceProtocolEffects: configuration.traceProtocol),
                makeBackend: { server in
                    DRMOutputBackend(server: server, wake: { reactor.wake() })
                })
        else {
            close(exitSignalFD)
            return nil
        }
        // A released snapshot makes room for a publication the store refused.
        desktop.store.publicationWake = { [renderWake] in renderWake.signalRenderWork() }
        desktop.outputs.onChangeEnded = { [reactor] in reactor.wake() }
        desktop.wayland.configureCopyWorkers(scheduling.copyWorkers)
        Trace.plot("swift.runtime.cpu_allowance", Int64(scheduling.cpus))
        Trace.plot("swift.runtime.copy_workers", Int64(scheduling.copyWorkers))
        desktop.traceFrameDemand = configuration.traceDrmDemand
        self.desktop = desktop
        policyServices = CompositorPolicyServices(
            server: desktop.server,
            windowManager: desktop.windowManager,
            binds: liveConfiguration.binds,
            configurationEpoch: configurationEpoch,
            configurationGeneration: configurationGeneration)
        desktop.onPresentation = { [weak self] in
            self?.reportCompositorReadyAfterPresentation()
        }
        desktop.backend.onDevicesChanged = { [weak self] in
            guard let self, !paused, !exitRequested else { return }
            self.desktop.changeOutputs { await $0.reconcile() }
        }
        desktop.backend.onRendererJoined = { [weak self] place in
            self?.desktop.wayland.rendererJoined(place)
        }
        memoryPressure?.onPressure = { [weak self] in
            self?.desktop.backend.renderService?.relieveMemory()
        }
        if let sessionBus {
            do {
                wakeRequests = try WakeRequests(address: sessionBus)
            } catch {
                logRuntime("wake requests: connecting to the session bus failed: \(error)")
            }
        }
    }

    deinit {
        close(exitSignalFD)
    }

    func endSession() {
        endsSession = true
        requestExit()
    }

    func requestExit() {
        exitRequested = true
        reactor.wake()
    }

    func reportCompositorReadyAfterPresentation() {
        guard let readinessReporter else { return }
        do {
            try readinessReporter.reportCompositorReady(
                x11Display: desktop.wayland.x11DisplayNumber)
            self.readinessReporter = nil
            logRuntime(
                "session: compositor ready after first physical presentation")
        } catch {
            self.readinessReporter = nil
            logRuntime("session supervisor readiness failed: \(error)")
            requestExit()
        }
    }

    func stopReactor() {
        renderWake.shutdown()
        reactor.shutdown()
    }

    func sessionResume() -> Bool {
        // A session that ends shows nothing again.
        guard !exitRequested else { return false }
        guard desktop.backend.resumeSession() else {
            paused = true
            logRuntime("session: DRM recovery failed; remaining suspended")
            return false
        }
        for display in desktop.server.layout.displays {
            display.resumeRedraws()
        }
        paused = false
        // Every output attaches again, and takes no frame before it has. One
        // that cannot waits for the next hotplug or resume.
        desktop.changeOutputs { await $0.reconcile() }
        return true
    }

    /// The seat's lid closed or opened. A paused session takes the change
    /// with its resume.
    func lidChanged(closed: Bool) {
        desktop.changeOutputs { [weak self] outputs in
            outputs.lidClosed = closed
            guard let self, !self.paused, !self.exitRequested else { return }
            await outputs.reconcile()
        }
    }

    /// Clear the displays' color programs, then ask the seat for the session
    /// on `vt`. The seat revokes the devices before it reports the switch, so
    /// that is too late. A display that does not answer holds up the switch no
    /// longer than half a second.
    func switchSession(to vt: Int32) {
        guard !paused, !exitRequested, departure?.requested != true else {
            desktop.wayland.switchSession(to: vt)
            return
        }
        guard departure == nil else {
            departure?.vt = vt
            return
        }
        departure = Departure(vt: vt, deadlineNs: Self.monotonicNowNs() + 500_000_000)
        for display in desktop.server.layout.displays { display.suspendRedraws() }
        desktop.backend.clearColor { [weak self] in self?.requestDeparture() }
    }

    private func requestDeparture() {
        guard let departure, !departure.requested else { return }
        self.departure = Departure(
            vt: departure.vt, requested: true, deadlineNs: Self.monotonicNowNs() + 1_000_000_000)
        desktop.wayland.switchSession(to: departure.vt)
    }

    /// Go on with a switch whose deadline passed. The seat stays here for
    /// this session's own terminal, or one it cannot switch to.
    private func continueDeparture() {
        guard let departure, Self.monotonicNowNs() >= departure.deadlineNs else { return }
        guard departure.requested else {
            requestDeparture()
            return
        }
        self.departure = nil
        guard !paused, !exitRequested else { return }
        desktop.backend.showAgain()
        for display in desktop.server.layout.displays { display.resumeRedraws() }
    }

    func sessionPause() {
        departure = nil
        desktop.wayland.invalidateLockCoverage()
        suspendOutputs { runtime, result in
            if result != .complete {
                logRuntime("session: failed to retire DRM state cleanly")
            }
            runtime.desktop.wayland.completeSessionPause()
        }
    }

    /// Give up the owner whose thread spent `ownerLimitNanoseconds` on one
    /// piece of work, as a driver call that does not return keeps it.
    private func watchOwners() {
        guard abandonedOwner == nil, let busy = desktop.backend.busiestOwner else { return }
        let now = Self.monotonicNowNs()
        guard now >= busy.sinceNanoseconds else { return }
        let busyNs = now - busy.sinceNanoseconds
        guard busyNs >= Self.ownerLimitNanoseconds else { return }
        abandon(
            busy.role, because: "its thread spent \(busyNs / 1_000_000) ms on one piece of work")
    }

    /// How long the loop may wait before `watchOwners` has to look again.
    /// A thread that starts work during the wait is looked at once the
    /// limit passed.
    private func ownerWatchDelay() -> UInt64 {
        guard abandonedOwner == nil, let busy = desktop.backend.busiestOwner else {
            return Self.ownerLimitNanoseconds
        }
        let deadline = busy.sinceNanoseconds &+ Self.ownerLimitNanoseconds
        let now = Self.monotonicNowNs()
        return deadline > now ? min(deadline - now, Self.ownerLimitNanoseconds) : 0
    }

    /// End the compositor without `owner`, which nothing can end: the
    /// display, if it still answers, disables the outputs, every client is
    /// disconnected, and the process ends without waiting for the owner or
    /// running anything that could call into its driver. The session
    /// relaunches the compositor.
    private func abandon(_ owner: BusyOwner.Role, because reason: String) {
        logRuntime("\(owner.rawValue): \(reason); ending the compositor without it")
        abandonedOwner = owner
        exitRequested = true
    }

    private func beginShutdown() {
        shutdown = SessionShutdown(
            startedAtNanoseconds: Self.monotonicNowNs(), graceNanoseconds: 1_000_000_000)
        suspendOutputs { runtime, result in runtime.shutdown?.displayAnswered(result) }
    }

    /// Ask for no more frames, and have the display disable the outputs after
    /// their last ones. `done` hears in a later turn whether it did.
    private func suspendOutputs(
        _ done: @escaping @MainActor (CompositorRuntime, RendererRetirementResult) -> Void
    ) {
        paused = true
        desktop.outputs.cancelChanges()
        for display in desktop.server.layout.displays {
            display.suspendRedraws()
        }
        desktop.backend.suspend { [weak self] result in
            if let self { done(self, result) }
        }
    }

    private static func token(_ kind: LoopKind, _ inst: UInt64) -> UInt64 {
        (UInt64(kind.rawValue) << loopKindShift) | (inst & instMask)
    }

    private func instOf(_ fd: Int32) -> UInt64 { UInt64(UInt32(bitPattern: fd)) }

    private func appendInterest(
        _ kind: LoopKind,
        fileDescriptor: Int32,
        instance: UInt64 = 0,
        events: Int16 = Int16(POLLIN),
        mode: LinuxReactorPollMode = .oneShot,
        to interests: inout [LinuxReactorInterest]
    ) {
        guard fileDescriptor >= 0, events != 0 else { return }
        interests.append(
            LinuxReactorInterest(
                token: Self.token(kind, instance),
                fileDescriptor: fileDescriptor,
                events: events,
                mode: mode))
    }

    /// Rebuild the desired descriptor set from live owners each turn. The
    /// reactor diffs this keyed snapshot, cancels replaced registrations, and
    /// rejects completions from their old kernel contexts.
    private func currentInterests() -> [LinuxReactorInterest] {
        var interests: [LinuxReactorInterest] = []
        interests.reserveCapacity(14)
        let abstractFD = desktop.wayland.xwaylandAbstractFileDescriptor
        appendInterest(
            .xwaylandListen,
            fileDescriptor: abstractFD,
            instance: instOf(abstractFD),
            mode: .multishot,
            to: &interests)
        let fileSystemFD = desktop.wayland.xwaylandFilesystemFileDescriptor
        appendInterest(
            .xwaylandListen,
            fileDescriptor: fileSystemFD,
            instance: instOf(fileSystemFD),
            mode: .multishot,
            to: &interests)
        let readyFD = desktop.wayland.xwaylandReadyFileDescriptor
        appendInterest(
            .xwaylandReady,
            fileDescriptor: readyFD,
            instance: instOf(readyFD),
            to: &interests)
        let xwmFD = desktop.wayland.xwaylandWindowManagerFileDescriptor
        appendInterest(
            .xwaylandXwm,
            fileDescriptor: xwmFD,
            instance: instOf(xwmFD),
            to: &interests)
        let xwaylandTraceFD =
            desktop.wayland.xwaylandTraceFileDescriptor
        appendInterest(
            .xwaylandTrace,
            fileDescriptor: xwaylandTraceFD,
            instance: instOf(xwaylandTraceFD),
            to: &interests)
        appendInterest(
            .seat,
            fileDescriptor: desktop.wayland.seatFileDescriptor,
            mode: .multishot,
            to: &interests)
        appendInterest(
            .input,
            fileDescriptor: desktop.wayland.libinputFileDescriptor,
            mode: .multishot,
            to: &interests)
        // A queued content update's buffers turn ready; the turn's content
        // servicing applies it.
        for descriptor in desktop.wayland.bufferReadinessDescriptors {
            appendInterest(
                .bufferReadiness, fileDescriptor: descriptor, instance: instOf(descriptor),
                to: &interests)
        }
        // A transfer between an X and a Wayland client waits on the
        // pipe its Wayland end reads or writes.
        for pipe in desktop.wayland.xwaylandTransferPipes {
            appendInterest(
                .xwaylandTransfer, fileDescriptor: pipe.fileDescriptor,
                instance: instOf(pipe.fileDescriptor), events: pipe.events, to: &interests)
        }
        appendInterest(
            .configService,
            fileDescriptor: configurationChannel?.fileDescriptor ?? -1,
            to: &interests)
        appendInterest(
            .controlService,
            fileDescriptor: controlChannel.fileDescriptor,
            to: &interests)
        // While the display retires the outputs, a closed supervisor socket
        // stays readable.
        // No shell can be installed once shutdown has started.
        if !exitRequested {
            appendInterest(
                .shellPolicyAttachment,
                fileDescriptor:
                    shellPolicyAttachments?.fileDescriptor ?? -1,
                to: &interests)
            appendInterest(
                .shellPolicy,
                fileDescriptor:
                    shellPolicyChannel?.fileDescriptor ?? -1,
                to: &interests)
        }
        appendInterest(
            .wakeRequests,
            fileDescriptor: wakeRequests?.fileDescriptor ?? -1,
            events: wakeRequests?.pollEvents ?? 0,
            to: &interests)
        appendInterest(
            .memoryPressure,
            fileDescriptor: memoryPressure?.fileDescriptor ?? -1,
            events: memoryPressure?.pollEvents ?? 0,
            to: &interests)
        appendInterest(
            .udev,
            fileDescriptor: desktop.backend.hotplugFileDescriptor,
            mode: .multishot,
            to: &interests)
        appendInterest(
            .waylandLoop,
            fileDescriptor: desktop.wayland.eventLoopFd(),
            mode: .multishot,
            to: &interests)
        appendInterest(
            .exitSignal,
            fileDescriptor: exitSignalFD,
            mode: .multishot,
            to: &interests)
        return interests
    }

    // Drive the loop until exit. Waiting suspends the main actor, allowing
    // process callbacks, UI tasks, and transfer continuations to run promptly.
    func run() async {
        Trace.setThreadName("Bitmeadow compositor main")

        while true {
            watchOwners()
            continueDeparture()
            if exitRequested, shutdown == nil { beginShutdown() }
            if let disposition = shutdown?.disposition(
                atNanoseconds: Self.monotonicNowNs())
            {
                shutdownDisposition = disposition
                if disposition == .drmDeviceCloseRequired {
                    logRuntime(
                        "shutdown: atomic retirement did not complete; DRM device close will terminate kernel scanout ownership"
                    )
                }
                break
            }
            loopTurns &+= 1
            Trace.plot("swift.runtime.loop.turn", loopTurns)
            let renderZone = Trace.beginZone("runtime.render_turn", color: Trace.Color.green)
            if !paused && desktop.server.outputAvailability == .available {
                desktop.renderDueOutputs()
            }
            renderZone.end()

            // Arm every output from what this turn's events and frames left:
            // a frame that committed nothing flips nothing, so no event would
            // follow it to ask for the next one.
            desktop.armFrames()
            // Freeing staging holds up the renderer, so it goes between frames.
            let now = Self.monotonicNowNs()
            desktop.wayland.releaseRetiredStorage(
                nextFrameIn: desktop.nextCompositionNs(nowNs: now).map {
                    .nanoseconds($0 - min($0, now))
                })

            // Block up to the earliest output's repaint deadline. A real event preempts this
            // bound, so it is a ceiling, not a fixed cadence: a client request or input arrives
            // on its fd, and an answer of the renderer or the display, such as a page flip,
            // wakes the reactor.
            var timeout: UInt64?
            if let deadline = shutdown?.deadlineNanoseconds {
                let now = Self.monotonicNowNs()
                timeout = now >= deadline ? 0 : deadline - now
            } else if paused {
                timeout = nil
            } else {
                timeout = earliestDeadlineNanoseconds()
            }
            timeout = min(timeout ?? .max, ownerWatchDelay())
            if let deadline = departure?.deadlineNs {
                let now = Self.monotonicNowNs()
                timeout = min(timeout ?? .max, deadline > now ? deadline - now : 0)
            }
            // Input left over from the last turn, or queued in libinput
            // without making its descriptor readable, is served at once,
            // until the session exits and serves no more.
            if !exitRequested && desktop.wayland.inputWaits { timeout = 0 }
            let waitZone = Trace.beginZone("runtime.ioring_wait", color: Trace.Color.blue)
            let batch: LinuxReactorBatch
            do {
                batch = try await reactor.wait(
                    interests: currentInterests(),
                    timeoutNanoseconds: timeout)
            } catch {
                logRuntime("host reactor failed: \(error)")
                exitRequested = true
                shutdownDisposition = .drmDeviceCloseRequired
                waitZone.end()
                break
            }
            waitZone.end()

            let dispatchZone = Trace.beginZone(
                "runtime.completion_drain", color: Trace.Color.yellow)
            // A multishot poll can report the same readable aggregate more
            // than once. Its level-triggered scheduler owns the actual queue.
            // Resolve invalidations, completions and seat input first.
            var clientsReady = false
            for event in batch.events {
                dispatch(event, clientsReady: &clientsReady)
            }
            if batch.wasExplicitlyWoken, renderWake.drain() {
                desktop.frameDemand.requestFrame()
            }
            // Before the clients, who may wait for a buffer or memory that an
            // answer gives back.
            if let renderService = desktop.backend.renderService {
                let answers = Trace.beginZone("runtime.render_answers")
                renderService.deliverAnswers()
                answers.end()
                switch renderService.failure {
                case .stalled where abandonedOwner == nil:
                    abandon(
                        .renderer,
                        because: "its GPU finished no work and reported no loss")
                case .deviceLost where !exitRequested:
                    logRuntime("renderer: the GPU device was lost; shutting down")
                    exitRequested = true
                case .stalled, .deviceLost, nil:
                    break
                }
            }
            // Seat input goes before the clients' requests, a bounded number
            // of records a turn, so a burst of motion delays neither.
            if !exitRequested {
                let inputZone = Trace.beginZone("runtime.input", color: Trace.Color.green)
                _ = desktop.wayland.serveInput()
                inputZone.end()
            }
            let interactionEnd = interactionDeadline()
            if clientsReady && !exitRequested {
                desktop.wayland.dispatch(until: interactionEnd)
            }
            let completionCount = UInt64(batch.events.count)
            dispatchZone.value(completionCount)
            dispatchZone.end()
            Trace.plot("swift.runtime.loop.completions", completionCount)
            Trace.plot(
                "swift.runtime.loop.completion_budget_exhausted",
                UInt64(batch.didExhaustCompletionBudget ? 1 : 0))
            if let latency = batch.executorResumeLatencyNanoseconds {
                Trace.plot("swift.runtime.loop.main_actor_resume_ns", latency)
            }
            recordIdleWakeupRate(batch)

            // A call to the bus that went unanswered ends on its deadline.
            if wakeRequests?.timeoutMicroseconds() == 0 { serveWakeRequests() }
            desktop.wayland.idleTick(
                nowNs: Self.monotonicNowNs(),
                isHeldByRequest: wakeRequests?.isHoldingDisplayOn == true)
            desktop.wayland.expireXwaylandTransfers(nowNs: Self.monotonicNowNs())
            if let deadline = nightLightDeadlineNs, Self.monotonicNowNs() >= deadline {
                refreshNightLight()
            }
            desktop.wayland.serviceContentUpdates(nowNs: desktop.server.layout.now())
            // Before any locker hears that the session is locked.
            publishSessionLock()
            desktop.wayland.flushClients(until: interactionEnd)

            // Post-drain: always dispatch libseat after the reactor batch.
            desktop.wayland.dispatchSeat()
            // Changes made outside client dispatch (input, control actions,
            // motion) reach observers on the turn that made them.
            desktop.server.drainChanges()
            publishControlEvents()
        }
        // A change to the outputs keeps the desktop, so it ends first.
        desktop.outputs.cancelChanges()
        await desktop.outputs.changesEnded()
    }

    /// Apply night light as the configuration and the local time have it,
    /// and arm the next evaluation. A wall-clock step, such as a time-zone
    /// change, is noticed within five minutes.
    func refreshNightLight() {
        let state = liveConfiguration.nightLight.state(atSecondOfDay: localSecondOfDay())
        desktop.server.setNightLight(kelvin: state.kelvin)
        nightLightDeadlineNs = state.holdsForSeconds.map {
            Self.monotonicNowNs() + UInt64(min(max($0, 1), 300) * 1e9)
        }
    }

    private func recordIdleWakeupRate(_ batch: LinuxReactorBatch) {
        let now = Self.monotonicNowNs()
        let displays =
            desktop.server.layout.displays
        if !displays.isEmpty,
            displays.allSatisfy({ $0.clock.isIdle })
        {
            idleWakeupsInWindow &+= 1
            if Trace.enabled {
                // One wake can carry several sources. Report only fixed
                // source kinds, never descriptor numbers or input payload.
                Trace.plot("swift.runtime.idle.turn", idleWakeupsInWindow)
                if batch.didReachDeadline { Trace.plot("swift.runtime.idle.timer", Int64(1)) }
                if batch.wasExplicitlyWoken { Trace.plot("swift.runtime.idle.control", Int64(1)) }
                for event in batch.events {
                    Trace.plot("swift.runtime.idle.source", event.token >> Self.loopKindShift)
                }
            }
        }
        let elapsed =
            now &- idleWakeupWindowStartNs
        guard elapsed >= 1_000_000_000 else {
            return
        }
        Trace.plot(
            "swift.runtime.idle_wakeups_per_second",
            UInt64(idleWakeupsInWindow) &* 1_000_000_000 / elapsed)
        idleWakeupsInWindow = 0
        idleWakeupWindowStartNs = now
    }

    /// The wait ceiling until the next frame is due: the earliest repaint deadline armed on any
    /// output or the idle timer. Zero composes at once when a deadline has passed. Idle and in-flight
    /// outputs contribute no timeout, and neither does the renderer, whose answers wake the loop.
    private func earliestDeadlineNanoseconds() -> UInt64? {
        let now = Self.monotonicNowNs()
        var earliest: UInt64 = .max
        if let idleDeadline = desktop.wayland.nextIdleDeadlineNs() {
            earliest = min(earliest, idleDeadline)
        }
        if let contentDeadline = desktop.wayland.nextContentDeadlineNs() {
            earliest = min(earliest, contentDeadline)
        }
        if let transferDeadline = desktop.wayland.xwaylandTransferDeadlineNs {
            earliest = min(earliest, transferDeadline)
        }
        if let tick = desktop.nextTickNs() {
            earliest = min(earliest, tick)
        }
        if let nightLight = nightLightDeadlineNs {
            earliest = min(earliest, nightLight)
        }
        if let microseconds = wakeRequests?.timeoutMicroseconds() {
            earliest = min(earliest, now + microseconds * 1_000)
        }
        guard earliest != .max else { return nil }
        if now >= earliest { return 0 }
        return earliest - now
    }

    private func interactionDeadline() -> ContinuousClock.Instant {
        let start = ContinuousClock.now
        let refresh = desktop.server.layout.displays.lazy.map { $0.clock.refreshNs }.min() ?? .max
        let now = Self.monotonicNowNs()
        let remaining = desktop.nextTickNs().map { $0 - min($0, now) }
        let slice = scheduling.interactionNs(refresh: refresh, remaining: remaining)
        Trace.plot("swift.runtime.loop.interaction_budget_ns", slice)
        return start + .nanoseconds(Int64(slice))
    }

    private func dispatch(_ event: LinuxReactorEvent, clientsReady: inout Bool) {
        let token = event.token
        guard
            let kind = LoopKind(
                rawValue: UInt8(
                    truncatingIfNeeded: token >> Self.loopKindShift))
        else { return }
        Trace.plot(
            "swift.runtime.loop.last_completion_kind",
            UInt64(kind.rawValue))

        // A buffer's readiness descriptor closes with its update, which a
        // client can discard at any time; the turn's content servicing reads
        // readiness from the updates themselves.
        if kind == .bufferReadiness { return }
        // A transfer's pipe ends with the client at its other end, whose
        // closing it is the transfer's ordinary end and never the loop's.
        if kind == .xwaylandTransfer {
            desktop.wayland.xwaylandTransferPipeReady(
                Int32(truncatingIfNeeded: token & Self.instMask))
            return
        }
        // A bus that closed says so when it is read.
        if kind == .wakeRequests {
            serveWakeRequests()
            return
        }
        // The desktop goes on without the signal.
        if kind == .memoryPressure {
            if event.failureCode == nil, event.returnedEvents & Int16(POLLERR) == 0 {
                memoryPressure?.process()
            } else {
                memoryPressure?.transportDidFail(operation: "polling memory pressure")
            }
            return
        }
        if let failure = event.failureCode {
            descriptorFailure(kind: kind, result: failure)
            return
        }
        let result = LinuxPollResult(returnedEvents: event.returnedEvents)

        switch kind {
        case .seat:
            if result.isReadable {
                desktop.wayland.dispatchSeat()
            } else if result.isTerminal {
                descriptorFailure(kind: kind, result: event.result)
            }
        case .input:
            if result.isReadable {
                // libinput can synchronously release a removed device here,
                // before the separate input delivery budget starts.
                let read = Trace.beginZone("runtime.input_read")
                desktop.wayland.readInput()
                read.end()
            } else if result.isTerminal {
                descriptorFailure(kind: kind, result: event.result)
            }
        case .configService:
            if result.isReadable {
                receiveConfigurationPublication()
            } else if result.isTerminal {
                descriptorFailure(
                    kind: kind,
                    result: event.result)
            }
        case .bufferReadiness, .xwaylandTransfer, .wakeRequests, .memoryPressure:
            break
        case .controlService:
            if result.isReadable {
                receiveControlRequest()
            } else if result.isTerminal {
                logRuntime("control service channel closed")
            }
        case .shellPolicyAttachment:
            guard !exitRequested else { return }
            if result.isTerminal {
                logRuntime("shell policy attachment channel closed")
                requestExit()
            } else if result.isReadable {
                receiveShellPolicyAttachment()
            }
        case .shellPolicy:
            if result.isReadable {
                receiveShellPolicyRequest()
            } else if result.isTerminal {
                revokeShellSession()
            }
        case .udev:
            if result.isReadable {
                if desktop.backend.hearHotplug(), !paused, !exitRequested {
                    desktop.changeOutputs { await $0.reconcile() }
                }
            } else if result.isTerminal {
                descriptorFailure(kind: kind, result: event.result)
            }
        case .xwaylandListen:
            if result.isReadable {
                let descriptor = Int32(
                    bitPattern: UInt32(
                        truncatingIfNeeded: token & Self.instMask))
                _ = desktop.wayland.xwaylandDisplayReadable(descriptor)
            } else if result.isTerminal {
                logRuntime("Xwayland listen descriptor closed")
            }
        case .xwaylandReady:
            if result.isReadable || result.isHungUp {
                desktop.wayland.xwaylandReadyReadable()
            } else if result.isTerminal {
                logRuntime("Xwayland readiness descriptor failed")
            }
        case .xwaylandXwm:
            if result.isReadable || result.isHungUp {
                _ = desktop.wayland.dispatchXwaylandWindowManager()
            } else if result.isTerminal {
                logRuntime("Xwayland window-manager descriptor failed")
            }
        case .xwaylandTrace:
            if result.isReadable || result.isHungUp {
                if !desktop.wayland.drainXwaylandTrace() {
                    let dropped =
                        desktop.wayland.xwaylandTraceDroppedBytes
                    if dropped != 0 {
                        logRuntime(
                            "Xwayland trace dropped \(dropped) bytes")
                    }
                }
            } else if result.isTerminal {
                logRuntime("Xwayland trace descriptor failed")
            }
        case .waylandLoop:
            if result.isReadable {
                clientsReady = true
            } else if result.isTerminal {
                descriptorFailure(kind: kind, result: event.result)
            }
        case .exitSignal:
            if result.isReadable || result.isTerminal {
                _ = bitmeadow_compositor_consume_exit_signal(exitSignalFD)
                exitRequested = true
            }
        }
    }

    /// The session ends with its bus, so a failed one is not opened again.
    private func serveWakeRequests() {
        do {
            try wakeRequests?.process()
        } catch {
            wakeRequests = nil
            logRuntime("wake requests: the session bus failed: \(error)")
        }
    }

    private func descriptorFailure(kind: LoopKind, result: Int32) {
        logRuntime(
            "required descriptor kind=\(kind.rawValue) failed: \(result)")
        exitRequested = true
    }

    private static func monotonicNowNs() -> UInt64 {
        var ts = timespec(tv_sec: 0, tv_nsec: 0)
        unsafe clock_gettime(CLOCK_MONOTONIC, &ts)
        return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
    }
}

func logRuntime(_ message: String) {
    BitmeadowLogger(subsystem: "compositor-runtime").info(message)
}

// The composition root's conformer to the inverted session-control seam. The input
// host (`.bitmeadow_compositor_substrate`) drives VT resume/pause + exit through
// the desktop.server's `sessionControl`, installed at bring-up.
extension CompositorRuntime: CompositorSessionControl {
}
