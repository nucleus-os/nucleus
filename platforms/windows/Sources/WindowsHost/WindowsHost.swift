// The Win32 application host. The host owns the process's message loop: it
// dispatches each window's messages, runs the main queue's work when
// Dispatch signals it, and renders the frames the windows ask for, one per
// refresh of their display. With nothing to render, the loop sleeps until a
// message or main-queue work arrives. The
// application ends with its last window.

#if os(Windows)
import Layers
package import NucleusApp
import NucleusDiagnostics
import NucleusPresentation
import NucleusRendering
import NucleusSynchronization
import NucleusUI
import WindowsHostC
import WindowsPresentation
import WinSDK

@MainActor
final class NucleusWindowsHost: PlatformAppHost {
    let services: WindowsApplicationServices
    private let clock: WindowsFrameClock
    private var controllers: [SceneID: WindowsSceneController] = [:]
    private var nextOutputID: UInt64 = 1
    let lifetime = ApplicationLifetime()

    init(services: WindowsApplicationServices, clock: WindowsFrameClock) {
        self.services = services
        self.clock = clock
    }

    // MARK: PlatformAppHost

    func makeContext(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> Context {
        let sceneID = request.id
        return try services.makeContext { [weak self] in
            self?.controllers[sceneID]?.requestFrame()
        }
    }

    func makeServices(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> UIHostServices {
        services.makeServices(for: request)
    }

    func present(
        _ scene: WindowScene,
        request: ScenePresentationRequest
    ) throws(PlatformAppHostError) {
        guard !lifetime.isDetached else {
            throw .presentationFailed("the application has terminated")
        }
        guard let window = scene.windows.first else {
            throw .presentationFailed("scene \(request.id.rawValue) has no window")
        }
        let outputID = nextOutputID
        nextOutputID &+= 1
        let controller = try WindowsSceneController(
            host: self, request: request, scene: scene, window: window, outputID: outputID)
        controllers[request.id] = controller
        scene.transition(to: .active)
        controller.show()
    }

    /// Run the application's message loop. Returns when its last window
    /// closes.
    func run() {
        let mainQueue = unsafe _dispatch_get_main_queue_handle_4CF()
        var message = unsafe MSG()
        loop: while !lifetime.isDetached && !controllers.isEmpty {
            while unsafe PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
                if unsafe message.message == UINT(WM_QUIT) { break loop }
                unsafe TranslateMessage(&message)
                unsafe DispatchMessageW(&message)
            }
            _dispatch_main_queue_callback_4CF(nil)
            // Frames follow the fastest display a rendering window shows on.
            // A window that could not present keeps its frame pending and
            // tries again at the next refresh.
            let rendering = controllers.values.filter(\.wantsFrame)
            if let interval = rendering.map(\.refreshInterval).min(),
                let target = clock.due(now: WindowsTime.nanoseconds(), interval: interval)
            {
                for controller in rendering { controller.renderFrame(at: target) }
                continue
            }
            // A window closed by a message or by main-queue work leaves
            // nothing that would wake the wait.
            if lifetime.isDetached || controllers.isEmpty { break }
            var handles = unsafe [mainQueue, clock.timer]
            _ = unsafe MsgWaitForMultipleObjectsEx(
                2, &handles, INFINITE, DWORD(QS_ALLINPUT), DWORD(MWMO_INPUTAVAILABLE))
        }
        detach()
    }

    /// Asynchronous render work (a decoded image) arrived: every window may
    /// need to present it.
    func renderWorkArrived() {
        for controller in controllers.values { controller.requestFrame() }
    }

    func sceneDidClose(_ controller: WindowsSceneController) {
        if controllers[controller.request.id] === controller {
            controllers[controller.request.id] = nil
        }
    }

    /// Close every scene. The render core and the device release by
    /// ownership.
    func tearDownScenes() {
        for controller in Array(controllers.values) { controller.close() }
        services.invalidate()
    }
}

/// Product assembly owns the device and the text and image integrations.
@MainActor
package enum WindowsApplicationAssembly {
    package static func makeHost() -> (any PlatformAppHost)? {
        // Windows reports sizes in each monitor's own pixels, and the host
        // scales its content by the monitor's DPI.
        _ = unsafe SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT(bitPattern: -4))
        let wakeSink = WindowsRenderWakeSink()
        guard let services = WindowsApplicationServices(wakeSink: wakeSink),
            let clock = WindowsFrameClock()
        else { return nil }
        let host = NucleusWindowsHost(services: services, clock: clock)
        wakeSink.attach(host)
        return host
    }
}

/// Wakes the windows when render work finishes off the main thread.
final class WindowsRenderWakeSink: AsyncRenderWakeSink {
    private struct Target: Sendable {
        weak var host: NucleusWindowsHost?
    }

    private let target = Lock(Target())

    func attach(_ host: NucleusWindowsHost) {
        target.withLock { $0.host = host }
    }

    nonisolated func signalRenderWork() {
        guard let host = target.withLock({ $0.host }) else { return }
        Task { @MainActor in host.renderWorkArrived() }
    }
}

/// The clock frames and input share: the performance counter, which
/// Windows' own frame statistics and input timestamps also read.
enum WindowsTime {
    private static let frequency: UInt64 = {
        var frequency = LARGE_INTEGER()
        _ = unsafe QueryPerformanceFrequency(&frequency)
        return UInt64(max(1, unsafe frequency.QuadPart))
    }()

    static func nanoseconds() -> UInt64 {
        var counter = LARGE_INTEGER()
        _ = unsafe QueryPerformanceCounter(&counter)
        let ticks = UInt64(max(0, unsafe counter.QuadPart))
        let (seconds, remainder) = ticks.quotientAndRemainder(dividingBy: frequency)
        return seconds &* 1_000_000_000 &+ remainder &* 1_000_000_000 / frequency
    }
}
#endif
