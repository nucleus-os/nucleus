// The Win32 loop owns input, window lifetime and scene publication.
// It continues dispatching messages until Vulkan releases the last HWND.
#if os(Windows)
import Layers
package import NucleusApp
import NucleusDiagnostics
import NucleusUI
import WindowsHostC
import WindowsPresentation
import WinSDK

@MainActor
final class NucleusWindowsHost: PlatformAppHost {
    let services: WindowsApplicationServices
    private var retiring: [UInt64: WindowsSceneController] = [:]
    private var started = false
    private var controllers: [SceneID: WindowsSceneController] = [:]
    private var nextOutputID: UInt64 = 1
    let lifetime = ApplicationLifetime()

    init(services: WindowsApplicationServices) {
        self.services = services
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
        guard services.start() else {
            NucleusLogger(subsystem: "windows-host").error("cannot start render thread")
            detach()
            return
        }
        started = true
        let mainQueue = unsafe _dispatch_get_main_queue_handle_4CF()
        var message = unsafe MSG()
        while true {
            // A continuous stream of input must still leave a turn for ticks.
            for _ in 0..<128 {
                guard unsafe PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) else { break }
                if unsafe message.message == UINT(WM_QUIT) { detach(); break }
                unsafe TranslateMessage(&message)
                unsafe DispatchMessageW(&message)
            }
            _dispatch_main_queue_callback_4CF(nil)
            let replies = services.receive()
            for id in replies.retired { retiring.removeValue(forKey: id)?.destroy() }
            if replies.stopped {
                detach()
                for controller in retiring.values { controller.destroy() }
                retiring.removeAll()
                services.invalidate()
                return
            }
            for controller in Array(controllers.values) {
                if let tick = replies.ticks[controller.outputID] { controller.renderFrame(tick) }
            }
            services.publish()
            if controllers.isEmpty { detach() }
            var handles = unsafe [mainQueue, services.delivery]
            _ = unsafe MsgWaitForMultipleObjectsEx(
                2, &handles, INFINITE, DWORD(QS_ALLINPUT), DWORD(MWMO_INPUTAVAILABLE))
        }
    }

    func sceneDidClose(_ controller: WindowsSceneController) {
        services.remove(controller.outputID)
        if started {
            retiring[controller.outputID] = controller
        } else {
            controller.destroy()
        }
        if controllers[controller.request.id] === controller {
            controllers[controller.request.id] = nil
        }
    }

    /// Close every scene. The render core and the device release by
    /// ownership.
    func tearDownScenes() {
        for controller in Array(controllers.values) { controller.close() }
        if started { services.stop() } else { services.invalidate() }
    }
}

/// Product assembly owns the device and the text and image integrations.
@MainActor
package enum WindowsApplicationAssembly {
    package static func makeHost() -> (any PlatformAppHost)? {
        makeHost(observing: nil)
    }

    /// Observe frame selection and the submitted revision, presentation target
    /// and retained sampling decision. Both callbacks run on the device thread.
    package static func makeHost(
        beforeRecording: (@Sendable () -> Void)? = nil,
        observing: (@Sendable (UInt64, UInt64, Bool) -> Void)?
    ) -> (any PlatformAppHost)? {
        // Windows reports sizes in each monitor's own pixels, and the host
        // scales its content by the monitor's DPI.
        _ = unsafe SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT(bitPattern: -4))
        guard
            let services = WindowsApplicationServices(
                beforeRecording: beforeRecording, observe: observing)
        else { return nil }
        return NucleusWindowsHost(services: services)
    }
}
#endif
