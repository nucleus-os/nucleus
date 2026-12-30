#if os(Linux)
import Dispatch
import Glibc
internal import Tracy
internal import Drm
internal import Gbm
internal import NucleusDmaBuf
internal import NucleusPresentation
internal import NucleusWindowClientWayland
internal import NucleusRendering
internal import NucleusSynchronization
internal import PaintingVulkan
internal import RenderModel
internal import Renderer
internal import RendererVulkan
internal import Vulkan
internal import WaylandClientDispatch

struct RenderStartup: Sendable {
    let target: DmaBufTarget
    let validation: VulkanValidationReport?
}

struct SurfaceFrame: Sendable {
    let id: UInt64
    let routes: SurfaceRoutes
    let state: WaylandRenderState
    let config: SurfaceConfiguration
    let geometry: UInt64
    var target: FrameTarget
    var probe: WindowFrameProbe?
    var retained = false
    /// How often this frame was drawn and found to show nothing new.
    var tries: UInt64 = 0
    let ticking: Bool
    let watched: Set<UInt64>?
}

/// Qualification barriers run only on the renderer, outside mailbox locks.
package enum WindowRenderMilestone: Sendable {
    case recording(UInt64)
    case retiring(UInt64)
    case committed(UInt64)
}

enum RenderCommand: Sendable {
    case observe(@Sendable (WindowRenderMilestone) -> Void)
    case frame([SurfaceFrame], ScenePublication)
    case remove(UInt64)
    case event(UInt64, UInt, WaylandRenderEvent)
    case image(ExternalFrame)
    case release(UInt64)
    /// Fingers moved what a waiting surface shows.
    case moved(UInt64)
    case baseline
    /// The machine is short of memory.
    case relieve
    case poll
}

enum RenderReply: Sendable {
    case due(UInt64, FrameTarget)
    case idle(UInt64)
    case posted(UInt64, Set<UInt64>)
    case settled(UInt64)
    case lost
    case released(UInt64)
}

/// A dedicated thread is the only consumer. Producers signal once on the
/// empty transition. A finite snapshot prevents a callback extending its turn.
final class RenderMailbox: AsyncRenderWakeSink {
    private struct State {
        var messages: [RenderCommand] = []
        var stopped = false
        var polling = false
        var executing = 0
    }
    private let state = Lock(State())
    private let wake = DispatchSemaphore(value: 0)
    private let reply: @Sendable (RenderReply) -> Void
    let uiWake: any AsyncRenderWakeSink

    init(wake: any AsyncRenderWakeSink, reply: @escaping @Sendable (RenderReply) -> Void) {
        uiWake = wake
        self.reply = reply
    }

    func report(_ result: RenderReply) { reply(result) }

    func send(_ message: RenderCommand) {
        let signal = state.withLock { state -> Bool? in
            guard !state.stopped else { return false }
            if case .poll = message {
                if state.polling { return false }
                state.polling = true
            }
            if state.messages.count + state.executing >= 4096 {
                state.stopped = true
                return nil
            }
            state.messages.append(message)
            return state.messages.count == 1
        }
        if signal == nil { report(.lost) }
        if signal != false { wake.signal() }
    }

    func signalRenderWork() {
        send(.poll)
        uiWake.signalRenderWork()
    }

    func stop() {
        state.withLock { $0.stopped = true }
        wake.signal()
    }

    func next(pollAfter delay: UInt64? = nil) -> [RenderCommand]? {
        state.withLock { $0.executing = 0 }
        if let delay {
            if wake.wait(timeout: .now() + .nanoseconds(Int(delay))) == .timedOut { return [] }
        } else {
            wake.wait()
        }
        return state.withLock {
            if $0.stopped { return nil }
            $0.executing = $0.messages.count
            defer { $0.messages = []; $0.polling = false }
            return $0.messages
        }
    }

    private final class Entry: Sendable {
        let run: @Sendable () -> Void
        init(_ run: @escaping @Sendable () -> Void) { self.run = run }
    }

    func start(
        device: UInt64, validation: Bool, resources: SwiftResourceHost,
        finished: @escaping @Sendable () -> Void
    ) async -> RenderStartup? {
        await withCheckedContinuation { continuation in
            let entry = Entry { [self] in
                defer { finished() }
                guard
                    let renderer = RenderOwner(
                        mainDevice: device, enableValidation: validation,
                        resourceHost: resources, mailbox: self)
                else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: renderer.startup)
                renderer.run()
            }
            // The thread takes this one retained reference on entry.
            let retained = unsafe Unmanaged.passRetained(entry)
            var thread = pthread_t()
            let error = unsafe pthread_create(
                &thread, nil,
                { pointer in
                    let entry = unsafe Unmanaged<Entry>.fromOpaque(pointer!).takeRetainedValue()
                    entry.run()
                    return nil
                }, retained.toOpaque())
            guard error == 0 else {
                unsafe retained.release()
                continuation.resume(returning: nil)
                return
            }
            pthread_detach(thread)
        }
    }
}

/// Constructed, run and released on the same private pthread.
private final class RenderOwner {
    let startup: RenderStartup
    private let core: RenderCore<VulkanRenderGPU>
    private let gbm: GbmDevice
    private let drmDevice: DrmDeviceLifetime
    private let mailbox: RenderMailbox
    private let thread = pthread_self()
    private var outputs: [UInt64: WaylandBufferPresenter] = [:]
    private var geometry: [UInt64: UInt64] = [:]
    private var turns = FrameTurns<SurfaceFrame>()
    /// The frames that showed nothing new while fingers rested on what they
    /// scroll. Each keeps its surface's turn for the next movement.
    private var waiting: [UInt64: SurfaceFrame] = [:]
    private var revisions = OutputRevisions()
    private var settledRevision: UInt64?
    private var plans: [UInt64: SurfaceFrame] = [:]
    private var latest: ScenePublication?
    private var observe: (@Sendable (WindowRenderMilestone) -> Void)?
    // The rendering context counts unfinished submissions. Never hold a
    // frame, buffer, or callback on presentation while awaiting retirement.
    private var retiring: [SubmissionIdentity: (WindowFrameProbe, WindowFrameProbe.ID)] = [:]
    private var recording: (WindowFrameProbe, UInt64)?

    private func record(_ event: FrameRecord) {
        switch event {
        case .submitted(let attempt, let submission):
            if let (probe, generation) = recording {
                retiring[submission] = (
                    probe,
                    .init(window: attempt.output, generation: generation, serial: submission.serial)
                )
            }
        case .completed(let submission, let result):
            guard let (probe, id) = retiring.removeValue(forKey: submission) else { return }
            probe.observe(id, .retired(time: renderNow(), success: result != .unobserved))
        case .started, .ended: break
        }
    }

    init?(
        mainDevice: UInt64, enableValidation: Bool, resourceHost: SwiftResourceHost,
        mailbox: RenderMailbox
    ) {
        guard let drmDevice = DrmDeviceLifetime(renderNodeOf: mainDevice),
            let renderNode = drmDevice.deviceID, let gbm = GbmDevice(drmDevice)
        else {
            return nil
        }
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: "Nucleus Window Client", pipelineCache: .user(),
                presentation: .dmaBuf,
                enableValidation: enableValidation),
            let core = unsafe RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap,
                qualification: .platformProbe { getProperties, physicalDevice, _ in
                    unsafe physicalDeviceMatchesRenderDevice(
                        physicalDevice,
                        matchesRenderDevice: renderNode,
                        getProperties: getProperties)
                },
                resourceHost: resourceHost,
                asyncRenderWakeSink: mailbox,
                makeComposer: { VulkanFrameComposer($0, $1) }
            )
        else { return nil }

        self.core = core
        self.gbm = gbm
        self.drmDevice = drmDevice
        self.mailbox = mailbox
        startup = RenderStartup(
            target: DmaBufTarget(
                renderDevice: renderNode,
                formats: core.dmabufSupportedFormats().map {
                    DmaBufFormat(fourcc: $0.format, modifier: $0.modifier)
                }),
            validation: core.gpu.device.instance.validation)
        core.onSurfaceReleaseSync = { id in mailbox.report(.released(id)) }
    }

    func run() {
        Trace.setThreadName("client-render")
        while let batch = mailbox.next(pollAfter: core.workPollDelay) {
            precondition(pthread_equal(thread, pthread_self()) != 0)
            for command in batch { consume(command) }
            for frame in turns.pending.values.sorted(by: {
                ($0.target.presentationNanoseconds, $0.id) < (
                    $1.target.presentationNanoseconds, $1.id
                )
            }) {
                Trace.zone("window-client.renderer.frame", color: Trace.Color.green) { draw(frame) }
            }
            core.pollWork()
            core.releaseRetiredGpuResources()
            if outputs.values.contains(where: \.failed) { mailbox.report(.lost); break }
        }
        mailbox.stop()
        core.waitForGpuIdle()
        outputs.removeAll()
    }

    private func consume(_ command: RenderCommand) {
        switch command {
        case .observe(let observer): observe = observer
        case .frame(let frames, let publication):
            for var frame in frames {
                frame.probe?.received = renderNow()
                let id = frame.id
                if outputs[id] == nil {
                    outputs[id] = WaylandBufferPresenter(
                        gpu: core.gpu, outputID: id, routes: frame.routes,
                        drmDevice: drmDevice, gbm: gbm, releaseWake: mailbox
                    ) { [weak mailbox] key, event in
                        mailbox?.send(.event(id, key, event))
                    }
                }
                let c = frame.config
                if geometry[id] != frame.geometry {
                    core.attachOutputGeometry(
                        outputID: id, logicalX: c.x, logicalY: c.y,
                        logicalWidth: c.logicalWidth, logicalHeight: c.logicalHeight,
                        pixelWidth: UInt32(c.width), pixelHeight: UInt32(c.height),
                        fractionalScale: c.scale)
                    geometry[id] = frame.geometry
                }
                if let color = c.color {
                    core.setOutputColor(outputID: id, color: color, targetBits: 8)
                } else {
                    core.clearOutputColor(outputID: id)
                }
                core.setOutputHeadroom(outputID: id, headroom: c.headroom)
                turns.add(frame, for: id)
                var plan = frame
                plan.retained = true
                plans[id] = plan
            }
            core.adopt(publication)
            latest = publication
            settledRevision = nil
        case .remove(let id):
            plans[id] = nil
            outputs[id] = nil
            geometry[id] = nil
            turns.remove(id)
            waiting[id] = nil
            revisions.remove(id)
            core.detachOutputGeometry(outputID: id)
            if outputs.isEmpty { latest = nil; core.releaseSceneBaseline() }
        case .event(let id, let key, let event):
            guard let presenter = outputs[id] else { return }
            presenter.receive(key, event)
            let clock = presenter.frameClock
            if case .submission(let outcome) = event {
                if let frame = revisions.finish(id, committed: outcome == .committed) {
                    if outcome == .committed {
                        observe?(.committed(frame.revision))
                        if let resident = frame.resident {
                            mailbox.report(.posted(id, resident))
                        }
                        settle(frame.revision)
                    } else {
                        geometry[id] = nil
                        mailbox.report(.idle(id))
                        mailbox.uiWake.signalRenderWork()
                    }
                }
            }
            if clock.ready, let target = clock.takeTarget() {
                // A still publication has no independent sample to draw.
                // Replaying its UI tick would commit an empty callback ahead
                // of the new publication and consume every other refresh.
                if turns.tick(
                    id, at: target, animating: latest?.scene.isAnimating == true,
                    retained: plans[id].flatMap { $0.state.current ? $0 : nil })
                {
                    mailbox.report(.due(id, target))
                }
            }
        case .image(let image):
            if !image.install(core) { mailbox.report(.lost); mailbox.stop() }
        case .moved(let id):
            guard var frame = waiting.removeValue(forKey: id), turns.pending[id] == nil,
                let clock = outputs[id]?.frameClock
            else { return }
            let now = renderNow()
            if now >= frame.target.presentationNanoseconds {
                frame.target = clock.grid.target(tickedAt: now)
            }
            frame.tries += 1
            turns.add(frame, for: id)
        case .release(let id): core.releaseSurfaceTexture(clientSurfaceID: id)
        case .baseline:
            if turns.pending.isEmpty { latest = nil; core.releaseSceneBaseline() }
        case .relieve: core.relieveMemory()
        case .poll: break
        }
    }

    private func settle(_ revision: UInt64) {
        if settledRevision != revision, core.everyOutputShows(revision),
            !revisions.awaits(revision)
        {
            settledRevision = revision
            mailbox.report(.settled(revision))
        }
    }

    private func draw(_ frame: SurfaceFrame) {
        let id = frame.id
        guard let presenter = outputs[id], presenter.frameClock.ready else { return }
        turns.remove(id)
        waiting[id] = nil
        guard frame.state.current, let latest else {
            if !frame.retained { mailbox.report(.idle(id)); mailbox.uiWake.signalRenderWork() }
            return
        }
        // A scroll gives one answer for one time, so another try for the same
        // refresh asks a nanosecond later.
        let sample = latest.sampled(at: frame.target.presentationNanoseconds + frame.tries)
        let publication = sample ?? latest
        presenter.sampling = sample != nil
        presenter.configure(frame.config)
        presenter.state = frame.state
        presenter.frameTarget = frame.target
        presenter.observation = frame.probe.map { ($0, frame.geometry) }
        guard presenter.isReadyToPresent(id) else { turns.add(frame, for: id); return }
        observe?(.recording(publication.scene.revision))
        if presenter.launchCheck == nil {
            presenter.launchCheck = core.beginLaunchCheck(outputID: id)
        }
        if frame.routes.presentation == nil, let check = presenter.launchCheck {
            presenter.launchCheck = nil
            check.resolve("The Wayland compositor does not provide wp_presentation feedback.")
        }
        recording = presenter.observation
        if recording != nil, core.onFrameRecord == nil {
            core.onFrameRecord = { [weak self] in self?.record($0) }
        }
        let before = core.compiledRecordCount
        var measurement: (serial: UInt64, renderer: UInt64, work: WindowFrameProbe.Work)?
        let rendering = frame.probe.map { _ in renderNow() }
        let submitted = core.renderReady(
            backend: presenter, adopted: publication, timesPaintings: frame.probe != nil
        ) { report in
            if let probe = frame.probe, let rendering, let telemetry = report.telemetry {
                measurement = (
                    telemetry.frameSerial, telemetry.timings.totalNs,
                    telemetry.windowWork(
                        compiled: core.compiledRecordCount &- before, probe: probe,
                        rendering: rendering, reported: renderNow())
                )
            }
        }
        recording = nil
        if submitted {
            if let probe = frame.probe, let sample = measurement {
                probe.observe(
                    .init(window: id, generation: frame.geometry, serial: sample.serial),
                    .submitted(
                        revision: publication.scene.revision, target: frame.target,
                        end: renderNow(), renderer: sample.renderer, work: sample.work))
            }
            // A different surface can upload a decoded image before the
            // Wayland reply. Only this draw can attest to what it used.
            let resident = frame.watched?.filter { core.imageResidency(for: $0) == .resident }
            revisions.submit(publication.scene.revision, to: id, resident: resident)
            observe?(.retiring(publication.scene.revision))
            return
        }
        settle(publication.scene.revision)
        // Fingers can rest, or move after this frame looked. Waiting for them
        // keeps the turn, where an empty commit would give up a refresh.
        let held = frame.ticking ? [] : latest.scene.heldScrolls
        if !held.isEmpty {
            if !frame.retained { mailbox.report(.idle(id)) }
            var frame = frame
            frame.retained = true
            waiting[id] = frame
            let moved: @Sendable () -> Void = { [weak mailbox] in mailbox?.send(.moved(id)) }
            for scroll in held where !scroll.awaitMove(moved) {
                moved()
                break
            }
            return
        }
        // A step of an animation can round to the pixels already shown. The
        // next step still needs a tick, which a held UI cannot ask for.
        if frame.ticking || latest.scene.isAnimating {
            do {
                try presenter.frameClock.commit(
                    frame.state, use: nil, target: frame.target,
                    completion: { [mailbox] outcome in
                        if outcome != .committed {
                            mailbox.report(.idle(id)); mailbox.uiWake.signalRenderWork()
                        }
                    }
                ) {}
                return
            } catch { mailbox.uiWake.signalRenderWork() }
        }
        if !frame.retained { mailbox.report(.idle(id)) }
    }
}
#endif
