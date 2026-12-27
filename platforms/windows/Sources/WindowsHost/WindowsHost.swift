// The Win32 loop owns input, window lifetime and scene publication.
// It continues dispatching messages until the renderer releases the last HWND.
#if os(Windows)
import Layers
package import NucleusApp
import NucleusDiagnostics
import NucleusUI
import WindowsHostC
package import WindowsPresentation
import WindowsTranslation
import WinSDK

@MainActor
@safe final class NucleusWindowsHost: PlatformAppHost {
    let services: WindowsApplicationServices
    private var retiring: [UInt64: WindowsSceneController] = [:]
    private var started = false
    private var controllers: [SceneID: WindowsSceneController] = [:]
    private var nextOutputID: UInt64 = 1
    private(set) var colorScheme: SystemColorScheme
    /// Owns what the application writes to the clipboard.
    private let clipboardOwner: HWND?
    /// Signaled for as long as the system is short of memory.
    private let lowMemory: HANDLE?
    private var isMemoryLow = false
    let lifetime = ApplicationLifetime()

    init(services: WindowsApplicationServices) {
        self.services = services
        // Drag and drop needs OLE, which makes this a single-threaded
        // apartment whose window procedures OLE calls.
        if OleInitialize(nil) < 0 {
            NucleusLogger(subsystem: "windows-host").error(
                "OLE did not start: windows take no drops")
        }
        colorScheme = SystemColorScheme(WindowsSystemSettings.appearance())
        unsafe lowMemory = unsafe CreateMemoryResourceNotification(LowMemoryResourceNotification)
        unsafe clipboardOwner = unsafe nucleus_windows_instance().flatMap {
            unsafe WindowsClipboard.makeOwner($0)
        }
    }

    isolated deinit {
        if let lowMemory = unsafe lowMemory { _ = unsafe CloseHandle(lowMemory) }
    }

    /// Release memory once each time the system runs short of it.
    private func checkMemory() {
        guard let lowMemory = unsafe lowMemory else { return }
        // This module has a WindowsBool of its own.
        var state: WinSDK.WindowsBool = false
        let known = unsafe QueryMemoryResourceNotification(lowMemory, &state)
        let isLow = known && state.boolValue
        defer { isMemoryLow = isLow }
        guard isLow, !isMemoryLow else { return }
        for controller in controllers.values {
            controller.scene.uiContext.handleMemoryPressure()
        }
        services.relieveMemory()
    }

    // MARK: PlatformAppHost

    func makeContext(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> Context {
        return try services.makeContext()
    }

    func makeServices(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> UIHostServices {
        let pasteboard: any PasteboardAdapter =
            unsafe clipboardOwner.map { unsafe WindowsClipboard(owner: $0) }
            ?? UnavailablePasteboardAdapter()
        return services.makeServices(for: request, pasteboard: pasteboard)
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
        controller.apply(colorScheme)
        scene.transition(to: .active)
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
                if replies.drawn.contains(controller.outputID) {
                    controller.show()
                    replies.afterShow[controller.outputID]?()
                }
                if let tick = replies.ticks[controller.outputID] { controller.renderFrame(tick) }
            }
            if let end = services.publish() {
                for controller in controllers.values { controller.requestFrame(at: end) }
            }
            if controllers.isEmpty { detach() }
            checkMemory()
            var handles = unsafe [mainQueue, services.delivery]
            // The handle stays signaled while memory is low, so ask again
            // now and then until it is not.
            if let lowMemory = unsafe lowMemory, !isMemoryLow {
                unsafe handles.append(lowMemory)
            }
            _ = unsafe MsgWaitForMultipleObjectsEx(
                DWORD(handles.count), &handles, isMemoryLow ? 5_000 : INFINITE,
                DWORD(QS_ALLINPUT), DWORD(MWMO_INPUTAVAILABLE))
        }
    }

    /// Windows reports that a setting changed: every scene takes the
    /// scheme the settings now give.
    func systemSettingsDidChange() {
        let scheme = SystemColorScheme(WindowsSystemSettings.appearance())
        guard scheme != colorScheme else { return }
        colorScheme = scheme
        for controller in controllers.values { controller.apply(scheme) }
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
    /// Draw and present according to `graphics`, with a fixture's `probe` on the
    /// render thread.
    package static func makeHost(
        graphics: WindowsGraphicsRequest, probe: WindowsFrameProbe = WindowsFrameProbe()
    ) -> (any PlatformAppHost)? {
        // Windows reports sizes in each monitor's own pixels, and the host
        // scales its content by the monitor's DPI.
        _ = unsafe SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT(bitPattern: -4))
        guard
            let services = WindowsApplicationServices(graphics: graphics, probe: probe)
        else { return nil }
        return NucleusWindowsHost(services: services)
    }
}
#endif
