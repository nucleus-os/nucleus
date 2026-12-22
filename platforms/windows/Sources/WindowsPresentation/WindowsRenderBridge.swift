#if os(Windows)
package import NucleusPresentation
import NucleusRendering
import NucleusSynchronization
import RenderModel
import WinSDK

/// What a fixture sees of the render thread, and does to it. Every closure
/// runs on that thread.
package struct WindowsFrameProbe: Sendable {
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
    package var stopped = false
    var settled: UInt64?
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
    func drew(_ id: UInt64) {
        _ = state.withLock { $0.replies.drawn.insert(id) }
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
        let path: WindowsGraphicsPath
        init(
            bridge: WindowsRenderBridge, resources: SwiftResourceHost, path: WindowsGraphicsPath
        ) {
            self.bridge = bridge
            self.resources = resources
            self.path = path
        }

        /// Draw until the host stops, on a device this thread makes.
        func run() {
            switch path {
            case .vulkan:
                run(WindowsVulkanDevice(resourceHost: resources, wake: bridge))
            case .direct3D12:
                run(WindowsDirect3D12Device(resourceHost: resources, wake: bridge))
            }
        }

        private func run<Device: WindowsGraphicsDevice>(_ device: Device?) {
            guard let device else { return }
            WindowsRenderOwner(bridge: bridge, device: device)?.run()
        }
    }

    func start(resources: SwiftResourceHost, path: WindowsGraphicsPath) -> Bool {
        let entry = unsafe Unmanaged.passRetained(
            Entry(bridge: self, resources: resources, path: path))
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
