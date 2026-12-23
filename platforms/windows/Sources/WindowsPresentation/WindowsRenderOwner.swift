#if os(Windows)
import Dispatch
import NucleusDiagnostics
import NucleusPresentation
import NucleusRendering
import RenderModel
import Renderer
import RendererD3D12
import SkiaGraphiteBridge
import WinSDK
import WindowsImages

@safe final class WindowsRenderOwner<Device: WindowsGraphicsDevice> {
    private let bridge: WindowsRenderBridge
    private let thread = GetCurrentThreadId()
    private let device: Device
    private var core: RenderCore<Device.GPU> { device.core }
    private let timer: HANDLE
    private var outputs: [UInt64: WindowsSwapchainOutput<Device.Swapchain>] = [:]
    private var latest: ScenePublication?
    /// The newest submission whose GPU time the probe has seen.
    private var timedSubmission: UInt64 = 0
    /// The device applications may draw for, once windows present from it.
    private var shared: D3D12WindowDevice?
    private var generation: UInt64 = 0
    private let log = NucleusLogger(subsystem: "windows-render")

    init?(bridge: WindowsRenderBridge, device: Device) {
        self.bridge = bridge
        self.device = device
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

    /// Qualify the actual launch surfaces without consuming pending frames,
    /// requests or retirement messages. Keep these swapchains on success.
    func prepare(_ windows: [UInt64: WindowsBatch.Window]) -> Bool {
        for (id, window) in windows.sorted(by: { $0.key < $1.key }) {
            guard bridge.current(id, window.generation), configure(id, window) != nil else {
                return false
            }
        }
        return true
    }

    private func configure(
        _ id: UInt64, _ window: WindowsBatch.Window
    ) -> WindowsSwapchainOutput<Device.Swapchain>? {
        if outputs[id] == nil { outputs[id] = makeOutput(id, window.geometry) }
        guard let output = outputs[id] else {
            log.error("cannot create a swapchain for output \(id)")
            return nil
        }
        let size = window.geometry
        if output.generation != window.generation {
            guard
                output.swapchain.configure(
                    width: size.width, height: size.height, hasAlpha: false)
            else {
                log.error("cannot configure output \(id)")
                return nil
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
        return output
    }

    func run() {
        if bridge.probe.gpuFinished != nil { device.timeSubmissions() }
        announceDevice()
        while true {
            precondition(thread == GetCurrentThreadId())
            if core.checkForDeviceLoss(), !recover() {
                log.error("the graphics device was lost and none replaces it")
                return
            }
            let batch = bridge.take()
            take(batch.images)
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
                guard let output = configure(id, window) else {
                    if !bridge.current(id, window.generation) { continue }
                    return
                }
                let size = window.geometry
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
                    if output.requested {
                        bridge.tick(id, WindowsTick(generation: window.generation, target: tick))
                        output.requested = false
                    }
                    if animated || output.retry { target = tick }
                }
                if let target, let latest, bridge.current(id, window.generation) {
                    draw(output, publication: latest, target: target, window: size.window)
                }
                if output.requested || output.retry || animated {
                    deadline = min(deadline ?? .max, output.next)
                }
            }
            core.pollCaptureWork()
            if let delay = core.capturePollDelay {
                deadline = min(deadline ?? .max, WindowsTime.nanoseconds() + delay)
            }
            core.releaseRetiredGpuResources()
            reportGpuTime()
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

    /// Tell the probe how long the GPU took over what it has finished since.
    private func reportGpuTime() {
        guard let gpuFinished = bridge.probe.gpuFinished, !core.isDeviceLost else { return }
        let completed = core.pollCompletedSubmissionSerial()
        while timedSubmission < completed {
            timedSubmission += 1
            if let elapsed = core.takeCompletedSubmissionGpuElapsedNs(timedSubmission) {
                gpuFinished(elapsed)
            }
        }
    }

    /// Tell the UI which device to draw on, when windows can show its images.
    private func announceDevice() {
        guard let adapter = device.imageAdapter else {
            bridge.deviceChanged(.unsupported)
            return
        }
        generation += 1
        let opened = D3D12WindowDevice(adapter: adapter, generation: generation)
        shared = opened
        bridge.deviceChanged(.opened(opened))
    }

    private func take(_ commands: [WindowsImageCommand]) {
        for command in commands {
            switch command {
            case .show(let surface, let image, let origin):
                // An image of a lost device goes back with the rest of it.
                if origin != shared || !device.show(image, on: surface) { image.giveBack() }
            case .release(let surface): device.releaseImages(of: surface)
            }
        }
    }

    /// Replace the lost device, then draw every window again on swapchains
    /// of the new one. A driver that restarted may need a moment before it
    /// opens a device.
    private func recover() -> Bool {
        for id in outputs.keys { core.detachOutputGeometry(outputID: id) }
        outputs.removeAll()
        // Applications must let go of the lost device too.
        if shared != nil { bridge.deviceChanged(.lost) }
        shared = nil
        for attempt in 0..<20 {
            if bridge.stopping { return true }
            if attempt > 0 { Sleep(250) }
            if device.replaceLostDevice() {
                announceDevice()
                if let latest { core.adopt(latest) }
                bridge.signalRenderWork()
                return true
            }
        }
        return false
    }

    private func draw(
        _ output: WindowsSwapchainOutput<Device.Swapchain>, publication: ScenePublication,
        target: FrameTarget, window: UInt
    ) {
        let sample = publication.scene.samplingAnimations(at: target.presentationNanoseconds)
        let frame = sample.map { ScenePublication(scene: $0, elapsedNs: 0) } ?? publication
        output.sampling = publication.scene.isAnimating
        output.swapchain.targetPresentationNanoseconds = target.presentationNanoseconds
        defer { output.swapchain.targetPresentationNanoseconds = nil }
        var outcome = OutputRenderOutcome.failed(.unavailable)
        bridge.probe.beforeRecording?()
        if bridge.probe.losesDevice?() == true { unsafe core.gpu.graphiteContext.loseDevice() }
        if !output.drawn && output.launchCheck == nil {
            output.launchCheck = core.beginLaunchCheck(outputID: output.id)
        }
        core.renderReady(backend: output, adopted: frame) { outcome = $0.outcome }
        if outcome == .submitted {
            output.lastSubmission = target.presentationNanoseconds
            if !output.drawn {
                output.drawn = true
                let id = output.id
                if let check = output.launchCheck {
                    output.launchCheck = nil
                    // Present runs while the HWND is still hidden. Flush
                    // pending composition after ShowWindow, off both owners.
                    bridge.drew(id) { [bridge, generation = output.generation] in
                        DispatchQueue.global().async {
                            guard bridge.current(id, generation),
                                DwmFlush() >= 0,
                                bridge.current(id, generation),
                                unsafe IsWindowVisible(HWND(bitPattern: window)),
                                unsafe !IsIconic(HWND(bitPattern: window))
                            else {
                                check.resolve("Windows could not confirm a visible presentation.")
                                return
                            }
                            check.resolve()
                        }
                    }
                } else {
                    bridge.drew(id)
                }
            }
            bridge.probe.accepted?(
                frame.scene.revision, target.presentationNanoseconds, sample != nil)
        }
        switch outcome {
        case .submitted, .unchanged:
            output.retry = false
            if core.everyOutputShows(frame.scene.revision) { bridge.settle(frame.scene.revision) }
        case .blocked, .rejected, .failed, .offered:
            output.retry = true
        }
    }

    private func makeOutput(
        _ id: UInt64, _ geometry: WindowsGeometry
    ) -> WindowsSwapchainOutput<Device.Swapchain>? {
        device.makeSwapchain(output: id, on: geometry, audited: bridge.probe.accepted != nil).map {
            WindowsSwapchainOutput(swapchain: $0, id: id, bridge: bridge)
        }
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
