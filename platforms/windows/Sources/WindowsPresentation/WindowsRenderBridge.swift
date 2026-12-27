#if os(Windows)
package import NucleusApp
package import NucleusPresentation
import NucleusRendering
import NucleusDiagnostics
import NucleusSynchronization
import RenderModel
import RendererD3D12
import WinSDK
import WindowsGraphicsLoader
import WindowsImages

/// What a fixture sees of the render thread, and does to it. Every closure
/// runs on that thread.
package struct WindowsFrameProbe: Sendable {
    /// Called before opening each device.
    package var attempting: (@Sendable (WindowsGraphicsPath) -> Void)?
    /// Called after initial swapchain configuration. A fixture can reject
    /// the candidate to exercise cleanup before the next attempt.
    package var admit: (@Sendable (WindowsGraphicsPath) -> Bool)?
    /// The selected path, before any frame requests.
    package var selected: (@Sendable (WindowsGraphicsPath) -> Void)?
    /// A frame was selected and is about to be recorded.
    package var beforeRecording: (@Sendable () -> Void)?
    /// Whether to lose the device before the frame is recorded.
    package var losesDevice: (@Sendable () -> Bool)?
    /// The display accepted a frame: its scene revision, its presentation
    /// target, and whether it sampled a retained animation.
    package var accepted: (@Sendable (UInt64, UInt64, Bool) -> Void)?
    /// The GPU finished one of Graphite's submissions, which took this many
    /// nanoseconds.
    package var gpuFinished: (@Sendable (UInt64) -> Void)?

    package init() {}
}

// HWND and HINSTANCE are opaque tokens. Only the UI may destroy an HWND,
// after retirement or the final device shutdown acknowledgement.
struct WindowsGeometry: Sendable, Equatable {
    let window, instance: UInt
    let width, height: Int32
    let scale: Double
    let interval: UInt64
    var visible: Bool { width > 0 && height > 0 }
}

package struct WindowsTick: Sendable {
    let generation: UInt64
    package let target: FrameTarget
}

package struct WindowsReplies: Sendable {
    package var ticks: [UInt64: WindowsTick] = [:]
    package var retired: Set<UInt64> = []
    /// Windows whose first frame the display has accepted.
    package var drawn: Set<UInt64> = []
    /// Run once after the UI makes the submitted window visible.
    package var afterShow: [UInt64: @Sendable () -> Void] = [:]
    package var stopped = false
    var settled: UInt64?
    /// The device windows composite on, when it changed.
    var device: DeviceChange?

    enum DeviceChange: Sendable {
        case lost
        case opened(D3D12WindowDevice)
        /// Windows cannot show what applications draw.
        case unsupported
    }
}

/// What an application does with a view's content.
enum WindowsImageCommand: Sendable {
    case show(UInt64, D3D12ClientImage, from: D3D12WindowDevice)
    case release(UInt64)
}

struct WindowsBatch: Sendable {
    struct Window: Sendable {
        let geometry: WindowsGeometry
        let generation: UInt64
        var requested = true
        var frame: FrameTarget?
    }
    var windows: [UInt64: Window] = [:]
    var removed: Set<UInt64> = []
    var publication: ScenePublication?
    var animated = false
    var release = false
    /// The system is short of memory.
    var relieve = false
    /// In the order the UI sent them.
    var images: [WindowsImageCommand] = []
    var stopping = false
}

/// Auto-reset events are thread-safe and outlive both users. A command
/// replaces only the unclaimed value for its window. Retirements survive
/// replacement. The owner never calls Win32 or releases a scene under lock.
@safe final class WindowsRenderBridge: AsyncRenderWakeSink, @unchecked Sendable {
    private struct State: Sendable {
        var batch = WindowsBatch()
        var replies = WindowsReplies()
    }
    private let state = Lock(State())
    private let wake: HANDLE
    let delivery: HANDLE
    let uiThread = GetCurrentThreadId()

    let probe: WindowsFrameProbe

    init?(probe: WindowsFrameProbe) {
        self.probe = probe
        guard let wake = unsafe CreateEventW(nil, false, false, nil) else { return nil }
        guard let delivery = unsafe CreateEventW(nil, false, false, nil) else {
            _ = unsafe CloseHandle(wake)
            return nil
        }
        unsafe self.wake = wake
        unsafe self.delivery = delivery
    }

    deinit {
        _ = unsafe CloseHandle(wake)
        _ = unsafe CloseHandle(delivery)
    }

    private func notify() { _ = unsafe SetEvent(wake) }
    private func deliver() { _ = unsafe SetEvent(delivery) }

    func configure(_ id: UInt64, _ geometry: WindowsGeometry) {
        state.withLock {
            let old = $0.batch.windows[id]
            guard old?.geometry != geometry else { return }
            $0.replies.ticks[id] = nil
            $0.batch.windows[id] = .init(geometry: geometry, generation: (old?.generation ?? 0) + 1)
        }
        notify()
    }

    func request(_ id: UInt64) {
        let changed = state.withLock {
            guard $0.batch.windows[id]?.requested == false else { return false }
            $0.batch.windows[id]?.requested = true
            return true
        }
        if changed { notify() }
    }

    func remove(_ id: UInt64) {
        state.withLock {
            $0.batch.windows[id] = nil
            $0.batch.removed.insert(id)
            $0.replies.ticks[id] = nil
        }
        notify()
    }

    var stopping: Bool { state.withLock { $0.batch.stopping } }

    /// Queue `command`, unless the render thread takes no more.
    func send(_ command: WindowsImageCommand) -> Bool {
        let accepted = state.withLock {
            guard !$0.batch.stopping else { return false }
            $0.batch.images.append(command)
            return true
        }
        if accepted { notify() }
        return accepted
    }

    /// Tell the UI which device windows composite on from now.
    func deviceChanged(_ change: WindowsReplies.DeviceChange) {
        state.withLock { $0.replies.device = change }
        deliver()
    }

    func current(_ id: UInt64, _ generation: UInt64) -> Bool {
        state.withLock { !$0.batch.stopping && $0.batch.windows[id]?.generation == generation }
    }

    func publish(_ publication: ScenePublication, frames: [UInt64: WindowsTick], animated: Bool) {
        let previous = state.withLock { state in
            let old = state.batch.publication
            state.batch.publication = publication
            state.batch.animated = animated
            state.batch.release = false
            for (id, tick) in frames where state.batch.windows[id]?.generation == tick.generation {
                state.batch.windows[id]?.frame = tick.target
            }
            return old
        }
        withExtendedLifetime(previous) {}
        notify()
    }

    func releaseBaseline() {
        state.withLock { $0.batch.release = true }
        notify()
    }

    /// Have the renderer let go of what it can draw again.
    func relieveMemory() {
        state.withLock { $0.batch.relieve = true }
        notify()
    }

    func signalRenderWork() {
        state.withLock { state in
            for id in state.batch.windows.keys { state.batch.windows[id]?.requested = true }
        }
        notify()
    }

    func take() -> WindowsBatch {
        state.withLock { state in
            let batch = state.batch
            state.batch.removed.removeAll()
            state.batch.publication = nil
            state.batch.release = false
            state.batch.relieve = false
            state.batch.images.removeAll()
            for id in batch.windows.keys {
                state.batch.windows[id]?.requested = false
                state.batch.windows[id]?.frame = nil
            }
            return batch
        }
    }

    func tick(_ id: UInt64, _ tick: WindowsTick) {
        let accepted = state.withLock {
            guard !$0.batch.stopping, $0.batch.windows[id]?.generation == tick.generation else {
                return false
            }
            $0.replies.ticks[id] = tick
            return true
        }
        if accepted { deliver() }
    }

    func retire(_ id: UInt64) {
        _ = state.withLock { $0.replies.retired.insert(id) }
        deliver()
    }

    /// The display accepted the first frame of an output.
    func drew(_ id: UInt64, afterShow: (@Sendable () -> Void)? = nil) {
        state.withLock {
            $0.replies.drawn.insert(id)
            $0.replies.afterShow[id] = afterShow
        }
        deliver()
    }

    func settle(_ revision: UInt64) {
        state.withLock { $0.replies.settled = revision }
        deliver()
    }

    func receive() -> WindowsReplies {
        state.withLock { state in
            defer { state.replies = WindowsReplies() }
            return state.replies
        }
    }

    func stop() {
        state.withLock {
            $0.batch.stopping = true
            $0.replies.ticks.removeAll()
        }
        notify()
    }

    private final class Entry: Sendable {
        let bridge: WindowsRenderBridge
        let resources: SwiftResourceHost
        let graphics: WindowsGraphicsRequest
        init(
            bridge: WindowsRenderBridge, resources: SwiftResourceHost,
            graphics: WindowsGraphicsRequest
        ) {
            self.bridge = bridge
            self.resources = resources
            self.graphics = graphics
        }

        /// Each attempt owns its device until rejection or final shutdown.
        /// Only the winning owner consumes the bridge's pending work.
        func run() {
            nucleus_windows_graphics_loader()
            let log = NucleusLogger(subsystem: "windows-render")
            let candidates = graphics.candidates(packaged: [.vulkan, .direct3D12])
            guard !candidates.isEmpty else {
                log.error("requested graphics path is not packaged: \(graphics)")
                return
            }
            while let windows = bridge.launchWindows() {
                for path in candidates {
                    guard !bridge.stopping else { return }
                    bridge.probe.attempting?(path)
                    if attempt(path, windows) { return }
                    if !bridge.matches(windows) { break }
                    log.warning("rejected \(path.rawValue) for Windows presentation")
                }
                if bridge.matches(windows) {
                    log.error("no eligible Windows graphics path for \(graphics)")
                    return
                }
            }
        }

        private func attempt(
            _ path: WindowsGraphicsPath, _ windows: [UInt64: WindowsBatch.Window]
        ) -> Bool {
            switch path {
            case .vulkan:
                return run(
                    WindowsVulkanDevice(resourceHost: resources, wake: bridge), path, windows)
            case .direct3D12:
                return run(
                    WindowsDirect3D12Device(resourceHost: resources, wake: bridge), path, windows)
            }
        }

        private func run<Device: WindowsGraphicsDevice>(
            _ device: Device?, _ path: WindowsGraphicsPath, _ windows: [UInt64: WindowsBatch.Window]
        ) -> Bool {
            guard let device, let owner = WindowsRenderOwner(bridge: bridge, device: device),
                owner.prepare(windows), bridge.probe.admit?(path) != false,
                bridge.matches(windows)
            else { return false }
            NucleusLogger(subsystem: "windows-render").info("selected \(path.rawValue)")
            bridge.probe.selected?(path)
            owner.run()
            return true
        }
    }

    private func matches(_ windows: [UInt64: WindowsBatch.Window]) -> Bool {
        state.withLock { state in
            !state.batch.stopping
                && state.batch.windows.filter { $0.value.geometry.visible }.mapValues(\.generation)
                    == windows.mapValues(\.generation)
        }
    }

    private func launchWindows() -> [UInt64: WindowsBatch.Window]? {
        while true {
            let batch = state.withLock { state in
                let batch = state.batch
                state.batch.removed.removeAll()
                return batch
            }
            if batch.stopping { return nil }
            for id in batch.removed { retire(id) }
            let windows = batch.windows.filter { $0.value.geometry.visible }
            if !windows.isEmpty { return windows }
            precondition(unsafe WaitForSingleObject(wake, INFINITE) == WAIT_OBJECT_0)
        }
    }

    func start(resources: SwiftResourceHost, graphics: WindowsGraphicsRequest) -> Bool {
        let entry = unsafe Unmanaged.passRetained(
            Entry(bridge: self, resources: resources, graphics: graphics))
        guard
            let thread = unsafe CreateThread(
                nil, 0,
                { pointer in
                    let start = unsafe Unmanaged<Entry>.fromOpaque(pointer!).takeRetainedValue()
                    let bridge = start.bridge
                    precondition(GetCurrentThreadId() != bridge.uiThread)
                    start.run()
                    bridge.stop()
                    bridge.state.withLock { $0.replies.stopped = true }
                    bridge.deliver()
                    return 0
                }, entry.toOpaque(), 0, nil)
        else {
            unsafe entry.release()
            return false
        }
        _ = unsafe CloseHandle(thread)
        return true
    }

    func wait(timer: HANDLE, armed: Bool) {
        var handles: [HANDLE?] = unsafe [wake, timer]
        let result = unsafe WaitForMultipleObjects(armed ? 2 : 1, &handles, false, INFINITE)
        precondition(result != DWORD.max)
    }
}
#endif
