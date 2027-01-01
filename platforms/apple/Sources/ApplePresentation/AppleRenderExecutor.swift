import Foundation
import Metal
import BitmeadowPresentation
import BitmeadowRendering
import BitmeadowSynchronization
import QuartzCore
import Renderer
import RendererMetal
import RenderModel

final class AppleRenderExecutor: AsyncRenderWakeSink {
    enum Command: Sendable {
        case configure(AppleAttachment)
        case arm(UInt64)
        #if os(macOS)
        case retryLaunch(UInt64, UInt64)
        #endif
        /// The GPU failed a frame of the attachment with this generation.
        case redraw(UInt64, UInt64)
        case detach(UInt64)
        case publish(UInt64, UInt64, ScenePublication, WindowFrameProbe?, Float, FrameTarget)
        #if os(macOS)
        case drawable(MacTransitionDrawable)
        #endif
        case settle(DispatchSemaphore)
        case dropBaseline
        case resources
        case image(UInt64, MetalClientImage)
        case release(UInt64)
        /// The system is short of memory.
        case relieve
        case stop
    }

    // Only CFRunLoopPerformBlock and CFRunLoopWakeUp cross threads. The
    // loop is registered and removed by the thread that runs it.
    private struct Inbox: @unchecked Sendable {
        var loop: CFRunLoop?
        var commands: [Command] = []
        var windows: Set<UInt64> = []
        var surfaces: Set<UInt64> = []
        var images = 0
        var stopping = false
        var stopped = false
        var reply: (@MainActor @Sendable () -> Void)?
    }
    private let inbox = Lock(Inbox())

    // Charge slots until the render owner processes detach. A stalled
    // renderer cannot accumulate windows by repeated open/close.
    func reserveWindow(_ id: UInt64) -> Bool {
        inbox.withLock {
            !$0.stopping && $0.windows.count < 128 && $0.windows.insert(id).inserted
        }
    }

    func signalRenderWork() {
        send(.resources)
    }

    @discardableResult
    func send(_ command: Command) -> Bool {
        inbox.withLock { state in
            guard !state.stopping else { return false }
            // Publications are credit limited by the store and require a
            // render tick. Never drop their intervening damage or releases.
            let wake = state.commands.isEmpty
            switch command {
            case .resources:
                if state.commands.contains(where: {
                    if case .resources = $0 { true } else { false }
                }) {
                    return true
                }
            case .configure(let attachment):
                state.commands.removeAll {
                    if case .configure(let prior) = $0 {
                        return prior.output.id == attachment.output.id
                    }
                    return false
                }
            case .arm(let id):
                if state.commands.contains(where: { if case .arm(id) = $0 { true } else { false } })
                {
                    return true
                }
            case .image(let id, _):
                // Reserve replacement capacity beyond current content.
                guard state.images < 128,
                    state.surfaces.contains(id) || state.surfaces.count < 64
                else { return false }
                state.images += 1
                state.surfaces.insert(id)
            case .release(let id):
                guard state.surfaces.remove(id) != nil else { return false }
            case .stop: state.stopping = true
            default: break
            }
            state.commands.append(command)
            if wake, let loop = state.loop {
                CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
                    CFRunLoopStop(CFRunLoopGetCurrent())
                }
                CFRunLoopWakeUp(loop)
            }
            return true
        }
    }

    func whenStopped(_ reply: @escaping @MainActor @Sendable () -> Void) {
        if inbox.withLock({ state in
            if state.stopped { return true }
            state.reply = reply
            return false
        }) {
            Task { @MainActor in reply() }
        }
    }

    func start(
        device: any MTLDevice, resources: SwiftResourceHost,
        makeComposer:
            @escaping @Sendable (
                MetalRenderGPU, FrameDriver
            ) -> (any FrameComposer<MetalFrameTarget>)?
    ) {
        Thread.detachNewThread { [self] in
            Thread.current.name = "Bitmeadow Metal"
            autoreleasepool {
                guard let gpu = MetalRenderGPU(device: device),
                    let core = RenderCore(
                        gpu: gpu, resourceHost: resources, asyncRenderWakeSink: self,
                        makeComposer: makeComposer)
                else { fatalError("Cannot initialize the Metal render device") }
                run(core)
            }
            let reply = inbox.withLock {
                $0.loop = nil
                $0.stopped = true
                defer { $0.reply = nil }
                return $0.reply
            }
            if let reply { Task { @MainActor in reply() } }
        }
    }

    private func run(_ core: RenderCore<MetalRenderGPU>) {
        precondition(!Thread.isMainThread)
        #if os(iOS)
        // This thread finishes UIKit's frame before the display-link deadline.
        // Set its priority after device and composer initialization.
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        #endif
        let port = Port()
        RunLoop.current.add(port, forMode: .default)
        defer { port.invalidate() }
        inbox.withLock { $0.loop = CFRunLoopGetCurrent() }
        let session = Session(core: core, executor: self)
        while !session.stopping {
            autoreleasepool {
                session.drain()
                core.pollWork()
                if core.gpu.hasRetiredClientImages { core.releaseRetiredGpuResources() }
                // Graphite tells of a painting the GPU stopped only when it is
                // asked, and the frame that reads the painting waits till then.
                if core.gpu.unfinishedPaintings != nil { _ = core.pollCompletedSubmissionSerial() }
                if !session.stopping {
                    var delay = core.workPollDelay.map { Double($0) / 1e9 } ?? 86400
                    // Retirement can outlive the last visible window.
                    if core.gpu.hasRetiredClientImages { delay = min(delay, 0.01) }
                    if core.gpu.unfinishedPaintings != nil { delay = min(delay, 0.25) }
                    CFRunLoopRunInMode(.defaultMode, delay, true)
                }
            }
        }
        core.gpu.waitForIdle()
    }

    /// The owner drains one finite batch before returning to the display
    /// loop. Offscreen consumers can drive the same batch explicitly.
    final class Session {
        private let core: RenderCore<MetalRenderGPU>
        private let executor: AppleRenderExecutor
        private let owner = Thread.current
        private var outputs: [UInt64: MetalLayerPresenter] = [:]
        private var publication: ScenePublication?
        private(set) var stopping = false

        init(core: RenderCore<MetalRenderGPU>, executor: AppleRenderExecutor) {
            self.core = core
            self.executor = executor
            core.onSurfaceReleaseSync = { [inbox = executor.inbox] _ in
                inbox.withLock { $0.images -= 1 }
            }
        }

        func drain() {
            precondition(Thread.current === owner)
            let inbox = executor.inbox
            let commands = inbox.withLock {
                defer { $0.commands = [] }
                return $0.commands
            }
            for command in commands {
                switch command {
                case .configure(let attachment):
                    let id = attachment.output.id
                    let output =
                        outputs[id]
                        ?? MetalLayerPresenter(core: core, outputID: id, executor: executor)
                    outputs[id] = output
                    output.configure(attachment, publication: publication)
                case .arm(let id): outputs[id]?.arm()
                case .resources:
                    guard let consumers = core.resourceConsumers() else {
                        for output in outputs.values where output.isVisible { output.arm() }
                        continue
                    }
                    if consumers.isEmpty { continue }
                    var armed = false
                    for id in consumers {
                        guard let output = outputs[id], output.isVisible else { continue }
                        output.resourcesReady()
                        armed = true
                    }
                    // A hidden or detached consumer cannot drain the bounded decode queue.
                    if !armed { outputs.values.first(where: { $0.isVisible })?.resourcesReady() }
                #if os(macOS)
                case .retryLaunch(let id, let generation):
                    outputs[id]?.retryLaunch(generation)
                #endif
                case .redraw(let id, let generation): outputs[id]?.redraw(generation)
                case .detach(let id):
                    outputs.removeValue(forKey: id)?.invalidate()
                    core.detachOutputGeometry(outputID: id)
                    _ = inbox.withLock { $0.windows.remove(id) }
                #if os(macOS)
                case .drawable(let result):
                    outputs[result.attachment.output.id]?.receive(result)
                #endif
                case .settle(let settled):
                    core.gpu.waitForIdle()
                    settled.signal()
                case .publish(
                    let id, let generation, let scene, let probe, let headroom, let target):
                    var probe = probe
                    probe?.received = FrameTarget.nanoseconds(CACurrentMediaTime())
                    core.setOutputHeadroom(outputID: id, headroom: headroom)
                    core.adopt(scene)
                    publication = scene
                    for output in outputs.values {
                        output.adopt(scene, publisher: id, probe: probe)
                    }
                    outputs[id]?.renderReply(to: target, generation: generation)
                case .dropBaseline:
                    publication = nil
                    for output in outputs.values { output.publication = nil }
                    core.releaseSceneBaseline()
                case .image(let id, let image):
                    if !core.registerClientSurfaceImage(
                        clientSurfaceID: id, image: image,
                        width: UInt32(clamping: image.texture.width),
                        height: UInt32(clamping: image.texture.height),
                        contentGeneration: core.freshContentGeneration())
                    {
                        image.release()
                        inbox.withLock { $0.images -= 1 }
                    }
                case .release(let id): core.releaseSurfaceTexture(clientSurfaceID: id)
                case .relieve: core.relieveMemory()
                case .stop:
                    for output in outputs.values { output.invalidate() }
                    outputs.removeAll()
                    stopping = true
                }
            }
        }
    }
}
