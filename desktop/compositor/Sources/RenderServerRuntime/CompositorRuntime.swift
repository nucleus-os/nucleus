import Glibc
internal import AppHostBundle
import CompositorPolicy
internal import CompositorRenderRuntime
import CompositorRenderSession
internal import CompositorDisplayPlanning
internal import CompositorServer  // private framework implementation
import CompositorServerTypes
import CompositorSignalC
internal import CompositorWaylandRuntime
internal import CompositorWindowManager
internal import CompositorWindowScene
internal import NucleusConfig
import NucleusDiagnostics
import LinuxDBus
import LinuxReactor
import RenderHost
internal import RenderModel
internal import NucleusSessionProtocol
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
        case drm = 1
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
        case outputCompletion = 30
        case bufferReadiness = 31
        case xwaylandClipboard = 32
    }

    private let scheduling = DesktopScheduling.detect()
    private let reactor: LinuxHostReactor
    private let exitSignalFD: Int32
    let drmSession = DrmSession()
    let renderWake: CompositorRenderWakeSink
    /// The desktop this session shows, over the seat's DRM connectors.
    let desktop: Desktop<DRMOutputBackend>
    let policyServices: CompositorPolicyServices
    var readinessReporter: SessionReadinessReporter?
    let configuration: SessionConfiguration
    var liveConfiguration: RenderServerConfiguration
    /// When night light is next evaluated, on the monotonic clock; nil until a
    /// renderer exists to apply it.
    var nightLightDeadlineNs: UInt64? = 0
    /// The GPU performance lease input and sustained composition hold, once
    /// the renderer is up.
    var performanceLease: GPUPerformanceLease?
    var configurationEpoch: ConfigurationServiceEpoch
    var configurationGeneration: ConfigurationGeneration
    let configurationChannel: ConfigurationClientChannel?
    let controlChannel: CompositorControlChannel
    let shellPolicyAttachments: ShellPolicyAttachmentChannel?
    var shellPolicyChannel: ShellPolicyChannel?
    var offeredWindowMenuID: UInt64?
    /// The recordings `record` requests started, by the session's request id.
    var recordings: [UInt64: OutputRecording] = [:]
    private var exitRequested = false
    private var paused = false
    private var retirement = RendererRetirementCoordinator(
        retryDelayNanoseconds: 5_000_000,
        shutdownGraceNanoseconds: 1_000_000_000)
    var shutdownDisposition =
        RendererRetirementCoordinator.ShutdownDisposition.outputsDisabled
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
            NucleusConfiguration.defaults.renderServerProjection,
        configurationEpoch: ConfigurationServiceEpoch =
            ConfigurationServiceEpoch(high: 0, low: 0),
        configurationGeneration: ConfigurationGeneration =
            ConfigurationGeneration(rawValue: 0),
        configurationChannel: ConfigurationClientChannel? = nil,
        controlChannel: CompositorControlChannel,
        shellPolicyAttachments:
            ShellPolicyAttachmentChannel? = nil,
        readinessReporter: SessionReadinessReporter? = nil
    ) {
        let exitSignalFD = nucleus_compositor_create_exit_signal_fd()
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
        self.shellPolicyAttachments = shellPolicyAttachments
        self.readinessReporter = readinessReporter
        guard
            let desktop = Desktop(
                defaultScale: configuration.outputScale,
                waylandDiagnostics: WaylandRuntimeDiagnostics(
                    traceProtocolEffects: configuration.traceProtocol),
                makeBackend: { server, _ in DRMOutputBackend(server: server) })
        else {
            close(exitSignalFD)
            return nil
        }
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
        desktop.frameDemand.onAnimationDemand = { [weak self] in
            guard let self, !paused, !exitRequested else { return }
            performanceLease?.noteMotionDemand(nowNs: Self.monotonicNowNs())
        }
        desktop.onComposition = { [weak self] refreshNs, repeatedOverrun in
            self?.performanceLease?.noteComposition(
                nowNs: Self.monotonicNowNs(), refreshNs: refreshNs,
                repeatedOverrun: repeatedOverrun)
        }
    }

    deinit {
        close(exitSignalFD)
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

    func stopReactor() async {
        renderWake.shutdown()
        await reactor.shutdown()
    }

    func sessionResume() -> Bool {
        let resumed =
            desktop.backend.resumeSession()
            && desktop.outputs.reconcile()
        retirement.noteResume(succeeded: resumed)
        guard resumed else {
            paused = true
            logRuntime("session: DRM recovery failed; remaining suspended")
            return false
        }
        for display in desktop.server.layout.displays {
            display.resumeRedraws()
        }
        paused = false
        return true
    }

    func sessionPause() -> Bool {
        paused = true
        desktop.wayland.invalidateLockCoverage()
        desktop.outputs.cancelPendingReconcile()
        for display in desktop.server.layout.displays {
            display.suspendRedraws()
        }
        switch retirement.applyPauseResult(
            desktop.backend.pauseSession(),
            nowNanoseconds: Self.monotonicNowNs())
        {
        case .acknowledge(let cleanlyRetired):
            if !cleanlyRetired {
                logRuntime("session: failed to retire DRM state cleanly")
            }
            return true
        case .waiting:
            return false
        }
    }

    private func continuePendingSessionPause() {
        let now = Self.monotonicNowNs()
        guard retirement.pauseRetryIsDue(at: now) else { return }
        switch retirement.applyPauseResult(
            desktop.backend.pauseSession(), nowNanoseconds: now)
        {
        case .waiting:
            return
        case .acknowledge(let cleanlyRetired):
            if !cleanlyRetired {
                logRuntime("session: deferred DRM retirement failed")
            }
            desktop.wayland.completeSessionPause()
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

    private func appendLinuxSource<Source: LinuxReactorSource>(
        _ kind: LoopKind,
        source: Source?,
        to interests: inout [LinuxReactorInterest]
    ) {
        guard let source else { return }
        appendInterest(
            kind,
            fileDescriptor: source.fileDescriptor,
            events: source.pollEvents,
            to: &interests)
    }

    /// Rebuild the desired descriptor set from live owners each turn. The
    /// reactor diffs this keyed snapshot, cancels replaced registrations, and
    /// rejects completions from their old kernel contexts.
    private func currentInterests() -> [LinuxReactorInterest] {
        var interests: [LinuxReactorInterest] = []
        interests.reserveCapacity(14)
        appendInterest(
            .drm,
            fileDescriptor: drmSession.fd,
            instance: drmSession.generation,
            mode: .multishot,
            to: &interests)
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
        for fence in desktop.backend.pendingCompletionFences {
            appendInterest(
                .outputCompletion, fileDescriptor: fence, instance: instOf(fence), to: &interests)
        }
        // A queued content update's buffers turn ready; the turn's content
        // servicing applies it.
        for descriptor in desktop.wayland.bufferReadinessDescriptors {
            appendInterest(
                .bufferReadiness, fileDescriptor: descriptor, instance: instOf(descriptor),
                to: &interests)
        }
        // A clipboard transfer between an X and a Wayland client waits on the
        // pipe its Wayland end reads or writes.
        for pipe in desktop.wayland.xwaylandClipboardPipes {
            appendInterest(
                .xwaylandClipboard, fileDescriptor: pipe.fileDescriptor,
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
        // During DRM retirement a closed supervisor socket stays readable.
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
            .udev,
            fileDescriptor: desktop.wayland.drmHotplugFileDescriptor,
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
        Trace.setThreadName("Nucleus compositor main")

        runtimeLoop: while true {
            if retirement.pauseRetryIsDue(
                at: Self.monotonicNowNs())
            {
                continuePendingSessionPause()
            }
            if exitRequested {
                paused = true
                desktop.outputs.cancelPendingReconcile()
                let now = Self.monotonicNowNs()
                if !retirement.hasStartedShutdown {
                    for display in desktop.server.layout.displays {
                        display.suspendRedraws()
                    }
                }
                switch retirement.applyShutdownResult(
                    desktop.backend.prepareShutdown(),
                    nowNanoseconds: now)
                {
                case .readyToExit(let disposition):
                    shutdownDisposition = disposition
                    if disposition == .drmDeviceCloseRequired {
                        logRuntime(
                            "shutdown: atomic retirement did not complete; DRM device close will terminate kernel scanout ownership"
                        )
                    }
                    break runtimeLoop
                case .waiting:
                    // The normal DRM interest remains armed below. A completion
                    // or the next bounded loop turn retries the retained disable.
                    break
                }
            }
            loopTurns &+= 1
            Trace.plot("swift.runtime.loop.turn", loopTurns)
            let renderZone = Trace.beginZone("runtime.render_turn", color: Trace.Color.green)
            if !paused && desktop.server.outputAvailability == .available {
                desktop.renderDueOutputs { backend in
                    prepareScanout(backend)
                }
            }
            renderZone.end()

            // Arm every output from what this turn's events and frames left:
            // a frame that committed nothing flips nothing, so no event would
            // follow it to ask for the next one.
            desktop.armFrames()
            if desktop.server.layout.displays.allSatisfy({ $0.clock.isIdle }) {
                desktop.wayland.releaseRetiredStorage()
            }

            // Block up to the earliest output's repaint deadline. A real event (a page-flip
            // completion, a client request, input) arrives on its fd and preempts this bound, so
            // it is a ceiling, not a fixed cadence.
            let timeout: UInt64?
            if exitRequested,
                let deadline = retirement.shutdownRetryDeadlineNanoseconds
            {
                let now = Self.monotonicNowNs()
                timeout = now >= deadline ? 0 : deadline - now
            } else if let retry = retirement.pauseRetryDeadlineNanoseconds {
                let now = Self.monotonicNowNs()
                timeout = now >= retry ? 0 : retry - now
            } else {
                timeout = paused ? nil : earliestDeadlineNanoseconds()
            }
            let waitZone = Trace.beginZone("runtime.ioring_wait", color: Trace.Color.blue)
            let batch: LinuxReactorBatch
            do {
                batch = try await reactor.wait(
                    interests: currentInterests(),
                    timeoutNanoseconds: timeout)
            } catch {
                logRuntime("host reactor failed: \(error)")
                exitRequested = true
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

            desktop.wayland.idleTick(nowNs: Self.monotonicNowNs())
            desktop.wayland.expireXwaylandClipboardTransfers(nowNs: Self.monotonicNowNs())
            performanceLease?.update(nowNs: Self.monotonicNowNs())
            if let deadline = nightLightDeadlineNs, Self.monotonicNowNs() >= deadline {
                refreshNightLight()
            }
            desktop.wayland.serviceContentUpdates(nowNs: desktop.server.layout.now())
            if let renderService =
                desktop.server.renderService
            {
                renderService.pollGpuWork()
                if renderService.captureWorkStalled {
                    logRuntime(
                        "capture: GPU completion made no progress; shutting down renderer safely")
                    exitRequested = true
                }
            }
            desktop.wayland.flushClients(until: interactionEnd)
            processDueLinuxReactorSources()

            // Post-drain: always dispatch libseat after the reactor batch.
            desktop.wayland.dispatchSeat()
            // Changes made outside client dispatch (input, control actions,
            // motion) reach observers on the turn that made them.
            desktop.server.drainChanges()
            publishControlEvents()
        }
    }

    /// Apply night light as the configuration and the local time have it,
    /// and arm the next evaluation. A wall-clock step, such as a time-zone
    /// change, is noticed within five minutes.
    func refreshNightLight() {
        let now = Self.monotonicNowNs()
        guard let renderService = desktop.server.renderService else {
            nightLightDeadlineNs = now + 1_000_000_000
            return
        }
        let state = liveConfiguration.nightLight.state(atSecondOfDay: localSecondOfDay())
        if renderService.setNightLight(kelvin: state.kelvin) {
            desktop.frameDemand.requestFrame(reason: .outputChange)
        }
        nightLightDeadlineNs = state.holdsForSeconds.map {
            now + UInt64(min(max($0, 1), 300) * 1e9)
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
    /// output, the idle timer, or the capture poll. Zero composes at once when a deadline has
    /// passed. Idle and in-flight outputs contribute no timeout.
    private func earliestDeadlineNanoseconds() -> UInt64? {
        let now = Self.monotonicNowNs()
        var earliest: UInt64 = .max
        if let idleDeadline = desktop.wayland.nextIdleDeadlineNs() {
            earliest = min(earliest, idleDeadline)
        }
        if let contentDeadline = desktop.wayland.nextContentDeadlineNs() {
            earliest = min(earliest, contentDeadline)
        }
        if let clipboardDeadline = desktop.wayland.xwaylandClipboardDeadlineNs {
            earliest = min(earliest, clipboardDeadline)
        }
        if let gpuDelay = desktop.server.renderService?.gpuWorkPollDelay {
            let gpuPoll = now.addingReportingOverflow(gpuDelay)
            earliest = min(
                earliest,
                gpuPoll.overflow ? UInt64.max : gpuPoll.partialValue)
        }
        if let tick = desktop.nextTickNs() {
            earliest = min(earliest, tick)
        }
        if let nightLight = nightLightDeadlineNs {
            earliest = min(earliest, nightLight)
        }
        if let lapse = performanceLease?.releaseDeadlineNs {
            earliest = min(earliest, lapse)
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
        if kind == .xwaylandClipboard {
            desktop.wayland.xwaylandClipboardPipeReady(
                Int32(truncatingIfNeeded: token & Self.instMask))
            return
        }
        if let failure = event.failureCode {
            descriptorFailure(kind: kind, result: failure)
            return
        }
        let result = LinuxPollResult(returnedEvents: event.returnedEvents)

        switch kind {
        case .drm:
            guard (token & Self.instMask) == drmSession.generation else {
                return
            }
            if result.isReadable {
                desktop.backend.handleDrmEvents()
                if !paused && !exitRequested {
                    _ = desktop.outputs.continuePendingReconcile()
                }
                continuePendingSessionPause()
            } else if result.isTerminal {
                descriptorFailure(kind: kind, result: event.result)
            }
        case .seat:
            if result.isReadable {
                desktop.wayland.dispatchSeat()
            } else if result.isTerminal {
                descriptorFailure(kind: kind, result: event.result)
            }
        case .input:
            if result.isReadable {
                performanceLease?.noteMotionDemand(nowNs: Self.monotonicNowNs())
                desktop.wayland.drainLibinput()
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
        case .outputCompletion:
            desktop.backend.handleDrmEvents()
        case .bufferReadiness, .xwaylandClipboard:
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
                if desktop.wayland.drainDrmHotplug(),
                    !paused, !exitRequested
                {
                    _ = desktop.outputs.reconcile()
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
                _ = nucleus_compositor_consume_exit_signal(exitSignalFD)
                exitRequested = true
            }
        }
    }

    private func descriptorFailure(kind: LoopKind, result: Int32) {
        logRuntime(
            "required descriptor kind=\(kind.rawValue) failed: \(result)")
        exitRequested = true
    }

    private func addLinuxReactorDeadline<Source: LinuxReactorSource>(
        source: Source?,
        nowNanoseconds: UInt64,
        earliest: inout UInt64
    ) {
        guard let microseconds = source?.timeoutMicroseconds() else { return }
        let delta = microseconds.multipliedReportingOverflow(by: 1_000)
        guard !delta.overflow else { return }
        let addition = nowNanoseconds.addingReportingOverflow(
            delta.partialValue)
        earliest = min(
            earliest,
            addition.overflow ? UInt64.max : addition.partialValue)
    }

    private func processLinuxSource<Source: LinuxReactorSource>(
        _ source: Source?,
        pollResult: LinuxPollResult,
        failureOperation: String
    ) {
        guard let source else { return }
        if pollResult.isTerminal {
            source.transportDidFail(operation: failureOperation)
            return
        }
        if pollResult.returnedEvents != 0, source.process() {
            desktop.frameDemand.requestFrame()
        }
    }

    private func processDueLinuxSource<Source: LinuxReactorSource>(
        _ source: Source?
    ) {
        guard let source else { return }
        if source.timeoutMicroseconds() == 0, source.process() {
            desktop.frameDemand.requestFrame()
        }
    }

    private func processDueLinuxReactorSources() {
    }

    /// Give the DRM backend what only it uses before it renders: the
    /// fullscreen surfaces each output may scan out directly.
    private func prepareScanout(_ backend: DRMOutputBackend) {
        let facts = desktop.wayland.scanoutFacts()
        let generations = backend.bindingGenerations
        var offers: [UInt64: ScanoutCandidate] = [:]
        for display in desktop.server.layout.displays {
            guard let generation = generations[display.id], let scene = facts[display.id] else {
                continue
            }
            let rect = display.logicalRect
            let pixels = display.pixelSize
            offers[display.id] = scene.primaryPlane(
                generation: generation,
                x: rect.x, y: rect.y, width: rect.width, height: rect.height,
                pixelWidth: pixels.width, pixelHeight: pixels.height)
        }
        backend.setScanoutCandidates(offers)
        desktop.wayland.refreshDmabufScanoutCandidates(facts)
    }

    private static func monotonicNowNs() -> UInt64 {
        var ts = timespec(tv_sec: 0, tv_nsec: 0)
        unsafe clock_gettime(CLOCK_MONOTONIC, &ts)
        return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
    }
}

func logRuntime(_ message: String) {
    NucleusLogger(subsystem: "compositor-runtime").info(message)
}

// The composition root's conformer to the inverted session-control seam. The input
// host (`.nucleus_compositor_substrate`) drives VT resume/pause + exit through
// the desktop.server's `sessionControl`, installed at bring-up.
extension CompositorRuntime: CompositorSessionControl {
}
