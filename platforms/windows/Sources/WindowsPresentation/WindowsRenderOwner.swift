#if os(Windows)
import NucleusDiagnostics
import NucleusRendering
import NucleusPresentation
import RenderModel
import Renderer
import RendererVulkan
import Vulkan
import VulkanC
import WinSDK

@safe final class WindowsRenderOwner {
    private let bridge: WindowsRenderBridge
    private let thread = GetCurrentThreadId()
    private let bootstrap: VulkanBootstrap
    private let core: RenderCore<VulkanRenderGPU>
    private let timer: HANDLE
    private var outputs: [UInt64: WindowsSwapchainOutput] = [:]
    private var latest: ScenePublication?
    private let log = NucleusLogger(subsystem: "windows-render")

    init?(bridge: WindowsRenderBridge, resourceHost: SwiftResourceHost) {
        self.bridge = bridge
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: "Nucleus", pipelineCache: .user(), presentation: .swapchain)
        else {
            log.error("no Vulkan 1.4 instance with Win32 presentation")
            return nil
        }
        guard let qualification = bootstrap.win32Presentation() else {
            log.error("the Vulkan instance cannot query Win32 presentation")
            return nil
        }
        guard
            let core = RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap, qualification: qualification,
                resourceHost: resourceHost, asyncRenderWakeSink: bridge)
        else {
            log.error("no Vulkan device presents to Win32 windows and records with Graphite")
            return nil
        }
        self.bootstrap = bootstrap
        self.core = core
        guard
            let timer = unsafe CreateWaitableTimerExW(
                nil, nil, DWORD(CREATE_WAITABLE_TIMER_HIGH_RESOLUTION),
                DWORD(TIMER_MODIFY_STATE) | DWORD(SYNCHRONIZE))
        else {
            log.error("cannot create presentation timer")
            return nil
        }
        unsafe self.timer = timer
    }

    deinit {
        precondition(thread == GetCurrentThreadId())
        core.waitForGpuIdle()
        outputs.removeAll()
        _ = unsafe CloseHandle(timer)
    }

    func run() {
        while true {
            precondition(thread == GetCurrentThreadId())
            let batch = bridge.take()
            if batch.stopping { return }
            for id in batch.removed {
                core.detachOutputGeometry(outputID: id)
                outputs[id] = nil
                bridge.retire(id)
            }
            if batch.release || batch.windows.isEmpty {
                latest = nil
                core.releaseSceneBaseline()
            }
            if let scene = batch.publication {
                latest = scene
                core.adopt(scene)
            }
            var deadline: UInt64?
            for (id, window) in batch.windows.sorted(by: { $0.key < $1.key }) {
                guard bridge.current(id, window.generation) else { continue }
                guard window.geometry.visible else {
                    if let output = outputs[id], output.generation != 0 {
                        core.detachOutputGeometry(outputID: id)
                        output.generation = 0
                    }
                    continue
                }
                if outputs[id] == nil { outputs[id] = makeOutput(id, window.geometry) }
                guard let output = outputs[id] else {
                    log.error("cannot create Win32 surface for output \(id)")
                    return
                }
                let size = window.geometry
                if output.generation != window.generation {
                    guard
                        output.swapchain.configure(
                            width: size.width, height: size.height, hasAlpha: false)
                    else {
                        if !bridge.current(id, window.generation) { continue }
                        log.error("cannot configure output \(id)")
                        return
                    }
                    let width = max(1, output.swapchain.lastExtentWidth)
                    let height = max(1, output.swapchain.lastExtentHeight)
                    core.attachOutputGeometry(
                        outputID: id, logicalX: 0, logicalY: 0,
                        logicalWidth: Double(width) / size.scale,
                        logicalHeight: Double(height) / size.scale,
                        pixelWidth: UInt32(width), pixelHeight: UInt32(height),
                        fractionalScale: size.scale)
                    output.generation = window.generation
                    output.published = false
                    output.next = 0
                    output.lastSubmission = 0
                    output.retry = false
                }
                output.requested = output.requested || window.requested
                let now = WindowsTime.nanoseconds()
                var target = window.frame
                if let frame = target {
                    output.published = true
                    // A retained sample may already have used this UI target.
                    // Carry the newer publication to the next refresh.
                    if frame.presentationNanoseconds <= output.lastSubmission {
                        target = nil
                        output.retry = true
                    }
                }
                let animated = batch.animated && latest != nil && output.published
                if (output.requested || output.retry || animated) && output.next <= now {
                    output.next =
                        (now >= output.next + size.interval ? now : output.next) + size.interval
                    let tick = FrameTarget(
                        presentationNanoseconds: output.next,
                        deadlineNanoseconds: nil, refreshIntervalNanoseconds: size.interval)
                    if output.requested || animated {
                        bridge.tick(id, WindowsTick(generation: window.generation, target: tick))
                        output.requested = false
                    }
                    if animated || output.retry { target = tick }
                }
                if let target, let latest, bridge.current(id, window.generation) {
                    draw(output, publication: latest, target: target)
                }
                if output.requested || output.retry || animated {
                    deadline = min(deadline ?? .max, output.next)
                }
            }
            core.releaseRetiredGpuResources()
            if let deadline {
                let now = WindowsTime.nanoseconds()
                if deadline <= now { continue }
                var due = LARGE_INTEGER()
                unsafe due.QuadPart = -Int64(clamping: (deadline - now + 99) / 100)
                guard unsafe SetWaitableTimer(timer, &due, 0, nil, nil, false) else {
                    log.error("cannot arm presentation timer")
                    return
                }
            }
            unsafe bridge.wait(timer: timer, armed: deadline != nil)
        }
    }

    private func draw(
        _ output: WindowsSwapchainOutput, publication: ScenePublication, target: FrameTarget
    ) {
        let sample = publication.scene.samplingAnimations(at: target.presentationNanoseconds)
        let frame = sample.map { ScenePublication(scene: $0, elapsedNs: 0) } ?? publication
        output.sampling = sample != nil
        output.swapchain.targetPresentationNanoseconds = target.presentationNanoseconds
        defer { output.swapchain.targetPresentationNanoseconds = nil }
        var outcome = OutputRenderOutcome.failed(.unavailable)
        bridge.beforeRecording?()
        core.renderReady(backend: output, adopted: frame) { outcome = $0.outcome }
        if outcome == .submitted {
            output.lastSubmission = target.presentationNanoseconds
            bridge.observe?(frame.scene.revision, target.presentationNanoseconds, sample != nil)
        }
        switch outcome {
        case .submitted, .unchanged:
            output.retry = false
            if core.everyOutputShows(frame.scene.revision) { bridge.settle(frame.scene.revision) }
        case .blocked, .rejected, .failed, .offered:
            output.retry = true
        }
    }

    private func makeOutput(_ id: UInt64, _ geometry: WindowsGeometry) -> WindowsSwapchainOutput? {
        guard let window = unsafe HWND(bitPattern: geometry.window),
            let instance = unsafe HINSTANCE(bitPattern: geometry.instance)
        else { return nil }
        guard
            let surface = unsafe bootstrap.createSurface(
                over: WindowsWindowReference(window),
                { vulkan, dispatch in
                    guard let create = unsafe dispatch.vkCreateWin32SurfaceKHR else {
                        return nil
                    }
                    var info = unsafe VkWin32SurfaceCreateInfoKHR()
                    unsafe info.sType = VK_STRUCTURE_TYPE_WIN32_SURFACE_CREATE_INFO_KHR
                    unsafe info.hinstance = instance
                    unsafe info.hwnd = window
                    var surface: VkSurfaceKHR?
                    guard unsafe create(vulkan, &info, nil, &surface) == VK_SUCCESS else {
                        return nil
                    }
                    return unsafe surface
                })
        else { return nil }

        return WindowsSwapchainOutput(gpu: core.gpu, id: id, surface: surface, bridge: bridge)
    }
}

/// The window a Vulkan surface presents to. The host destroys the window
/// only after its output, and with it the surface, is released.
@safe private final class WindowsWindowReference {
    let window: HWND

    init(_ window: HWND) {
        unsafe self.window = window
    }
}

/// The clock frames and input share: the performance counter, which
/// Windows' own frame statistics and input timestamps also read.
package enum WindowsTime {
    private static let frequency: UInt64 = {
        var frequency = LARGE_INTEGER()
        _ = unsafe QueryPerformanceFrequency(&frequency)
        return UInt64(max(1, unsafe frequency.QuadPart))
    }()

    package static func nanoseconds() -> UInt64 {
        var counter = LARGE_INTEGER()
        _ = unsafe QueryPerformanceCounter(&counter)
        let ticks = UInt64(max(0, unsafe counter.QuadPart))
        let (seconds, remainder) = ticks.quotientAndRemainder(dividingBy: frequency)
        return seconds &* 1_000_000_000 &+ remainder &* 1_000_000_000 / frequency
    }
}
#endif
