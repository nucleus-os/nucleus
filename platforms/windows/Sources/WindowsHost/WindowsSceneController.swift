// One presented scene: its Win32 window and its output in the shared render
// core. The controller turns the window's messages into scene lifecycle and
// input, and runs the scene's frames: the scene's own frame at the target
// presentation (its held input, per-frame callbacks, animations, layout and
// one publication), then the output's recording and presentation.

#if os(Windows)
import NucleusApp
import NucleusDiagnostics
import NucleusPresentation
import NucleusUI
import WindowsHostC
import WindowsInput
import WindowsPresentation
import WinSDK

@MainActor
@safe final class WindowsSceneController {
    private unowned let host: NucleusWindowsHost
    let request: ScenePresentationRequest
    let scene: WindowScene
    let window: Window
    let outputID: UInt64
    private let handle: HWND
    private var output: WindowsSwapchainOutput?
    private var input = WindowsInputState()
    /// The refresh interval of the monitor the window shows on.
    private(set) var refreshInterval: UInt64 = 1_000_000_000 / 60

    /// Set when something changed that a frame has not presented yet.
    private var framePending = true
    /// Set while the scene animates, so frames continue.
    private var animating = false
    private var isClosed = false

    init(
        host: NucleusWindowsHost,
        request: ScenePresentationRequest,
        scene: WindowScene,
        window: Window,
        outputID: UInt64
    ) throws(PlatformAppHostError) {
        let instance = unsafe nucleus_windows_instance()
        guard let instance = unsafe instance, unsafe WindowsWindowClass.register(instance) else {
            throw .presentationFailed("cannot register the window class")
        }
        let title = request.title.isEmpty ? "Nucleus" : request.title
        let scale = Double(GetDpiForSystem()) / 96
        let created = title.withCString(encodedAs: UTF16.self) { title in
            WindowsWindowClass.name.withCString(encodedAs: UTF16.self) { name in
                unsafe CreateWindowExW(
                    0, name, title, DWORD(WS_OVERLAPPEDWINDOW),
                    CW_USEDEFAULT, CW_USEDEFAULT,
                    Int32(800 * scale), Int32(600 * scale),
                    nil, nil, instance, nil)
            }
        }
        guard let created = unsafe created else {
            throw .presentationFailed("CreateWindowExW failed: \(GetLastError())")
        }
        guard
            let output = unsafe host.services.makeOutput(
                id: outputID, window: created, instance: instance)
        else {
            _ = unsafe DestroyWindow(created)
            throw .presentationFailed("the Vulkan device cannot present to the window")
        }
        self.host = host
        self.request = request
        self.scene = scene
        self.window = window
        self.outputID = outputID
        unsafe self.handle = created
        self.output = output
        _ = unsafe SetWindowLongPtrW(
            created, GWLP_USERDATA,
            LONG_PTR(Int(bitPattern: Unmanaged.passUnretained(self).toOpaque())))
        scene.setFrameRequestHandler { [weak self] in
            self?.requestFrame()
        }
        window.orderFront()
        geometryDidChange()
    }

    func show() {
        _ = unsafe ShowWindow(handle, SW_SHOWNORMAL)
        _ = unsafe SetForegroundWindow(handle)
    }

    // MARK: Frames

    /// Ask for a frame. The message loop renders it once it has dispatched
    /// the messages that are waiting.
    func requestFrame() {
        guard !isClosed else { return }
        framePending = true
    }

    var wantsFrame: Bool {
        !isClosed && (output?.isVisible ?? false) && (framePending || animating)
    }

    /// Run one frame at `target`. A frame the output could not present
    /// stays pending.
    func renderFrame(at target: FrameTarget) {
        guard !isClosed, let output else { return }
        // The scene asks for its own next frame while it runs this one.
        framePending = false
        runSceneFrame(target)
        guard !isClosed else { return }
        let outcome = output.render(at: target)
        if !outcome.consumed { framePending = true }
        animating = outcome.needsFrame
    }

    private func runSceneFrame(_ target: FrameTarget) {
        guard !isClosed, scene.activationState != .disconnected, let output else { return }
        do {
            let frame = try scene.runFrame(
                FrameTime(
                    targetPresentationNanoseconds: target.presentationNanoseconds,
                    deadlineNanoseconds: target.deadlineNanoseconds,
                    refreshIntervalNanoseconds: target.refreshIntervalNanoseconds))
            let root = frame.published.visualContent.first {
                $0.id == window.id.rawValue && $0.visible && $0.rootLayerID != 0
            }?.rootLayerID
            output.publish(contextID: scene.visualContext.id.rawValue, root: root)
        } catch {
            NucleusLogger(subsystem: "windows-host").error(
                "scene \(request.id.rawValue) publication failed: \(error)")
        }
    }

    // MARK: Geometry

    /// The client area or its monitor's DPI changed: resize the swapchain,
    /// tell the window and the render core, and redraw.
    private func geometryDidChange() {
        guard !isClosed, let output else { return }
        refreshInterval = unsafe WindowsFrameClock.refreshInterval(of: handle)
        var client = RECT()
        guard unsafe GetClientRect(handle, &client) else { return }
        let scale = self.scale
        let pixelWidth = client.right - client.left
        let pixelHeight = client.bottom - client.top
        guard output.resize(pixelWidth: pixelWidth, pixelHeight: pixelHeight, scale: scale) else {
            NucleusLogger(subsystem: "windows-host").error(
                "scene \(request.id.rawValue) cannot present at \(pixelWidth)x\(pixelHeight)")
            return
        }
        let width = max(1, Double(pixelWidth) / scale)
        let height = max(1, Double(pixelHeight) / scale)
        window.setFrame(Rect(x: 0, y: 0, width: width, height: height))
        window.setSurfaceAssociation(
            WindowSurfaceAssociation(
                surfaceID: PresentationSurfaceID(rawValue: outputID),
                transform: WindowSurfaceTransform(
                    backingScaleFactor: BackingScaleFactor(scale))))
        scene.displayBounds = Rect(x: 0, y: 0, width: width, height: height)
        requestFrame()
    }

    /// Pixels per logical point on the window's monitor.
    private var scale: Double {
        Double(max(96, unsafe GetDpiForWindow(handle))) / 96
    }

    // MARK: Messages

    /// Handle one of the window's messages. Nil leaves it to Windows.
    func handle(_ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        guard !isClosed else { return nil }
        switch Int32(message) {
        case WM_SIZE:
            // A minimized window presents nothing until it is restored,
            // which sizes it again.
            if wParam == WPARAM(SIZE_MINIMIZED) {
                output?.suspend()
                return 0
            }
            geometryDidChange()
            return 0
        case WM_DPICHANGED:
            // Windows suggests the window's rectangle at the new DPI.
            let suggested = unsafe UnsafePointer<RECT>(bitPattern: Int(lParam))
            if let suggested = unsafe suggested {
                let rect = unsafe suggested.pointee
                _ = unsafe SetWindowPos(
                    handle, nil, rect.left, rect.top, rect.right - rect.left,
                    rect.bottom - rect.top, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
            }
            geometryDidChange()
            return 0
        case WM_MOVE, WM_DISPLAYCHANGE:
            // The window may now show on a monitor with another refresh.
            refreshInterval = unsafe WindowsFrameClock.refreshInterval(of: handle)
            return nil
        case WM_PAINT:
            _ = unsafe ValidateRect(handle, nil)
            requestFrame()
            return 0
        case WM_ERASEBKGND:
            // The swapchain covers the whole client area.
            return 1
        case WM_SETFOCUS, WM_KILLFOCUS:
            setKey(Int32(message) == WM_SETFOCUS)
            return 0
        case WM_CLOSE:
            close()
            return 0
        default:
            break
        }
        // Windows calls send the window messages of their own, which this
        // procedure handles: every call happens outside the input state's
        // mutation.
        let scale = self.scale
        let timestamp = WindowsTime.nanoseconds()
        let characters =
            [WM_KEYDOWN, WM_SYSKEYDOWN].contains(Int32(message))
            ? unsafe WindowsInputState.typedCharacters(handle) : nil
        guard
            let (record, effect) = input.record(
                message: message, wParam: wParam, lParam: lParam, scale: scale,
                timestamp: timestamp, characters: characters)
        else { return nil }
        if let effect { unsafe WindowsInputState.perform(effect, on: handle) }
        deliver(record)
        return 0
    }

    private func deliver(_ record: WindowsInputRecord) {
        for var event in WindowsInputTranslation.events(record) {
            if event.isPointerEvent {
                event.location = scene.scenePoint(event.location, in: window)
            }
            scene.receiveInput(event)
        }
    }

    private func setKey(_ key: Bool) {
        if key {
            scene.makeKey(window)
        } else if scene.keyWindow === window {
            scene.resignKey()
        }
        requestFrame()
    }

    /// Tear the scene down: disconnect it, release its output and with it
    /// the swapchain and the surface, then destroy the window. Idempotent.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        do {
            try scene.disconnect()
        } catch {
            NucleusLogger(subsystem: "windows-host").error(
                "scene \(request.id.rawValue) disconnect failed: \(error)")
        }
        scene.uiContext.imageRequests.shutdown()
        scene.uiContext.services.pasteboard.shutdown()
        output?.detach()
        output = nil
        _ = unsafe SetWindowLongPtrW(handle, GWLP_USERDATA, 0)
        _ = unsafe DestroyWindow(handle)
        host.sceneDidClose(self)
    }
}

/// The window class every scene's window belongs to. Its procedure hands
/// each message to the window's controller.
@MainActor
enum WindowsWindowClass {
    static let name = "NucleusWindow"
    private static var registered = false

    static func register(_ instance: HINSTANCE) -> Bool {
        if registered { return true }
        var description = unsafe WNDCLASSEXW()
        unsafe description.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        unsafe description.style = UINT(CS_HREDRAW | CS_VREDRAW)
        unsafe description.lpfnWndProc = windowProcedure
        unsafe description.hInstance = instance
        // IDC_ARROW.
        unsafe description.hCursor = unsafe LoadCursorW(
            nil, UnsafePointer<WCHAR>(bitPattern: 32512))
        let atom = name.withCString(encodedAs: UTF16.self) { name in
            unsafe description.lpszClassName = name
            return unsafe RegisterClassExW(&description)
        }
        registered = atom != 0
        return registered
    }
}

private func windowProcedure(
    _ handle: HWND?, _ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM
) -> LRESULT {
    let stored = unsafe GetWindowLongPtrW(handle, GWLP_USERDATA)
    if stored != 0, let pointer = unsafe UnsafeRawPointer(bitPattern: Int(stored)) {
        let controller = unsafe Unmanaged<WindowsSceneController>.fromOpaque(pointer)
            .takeUnretainedValue()
        let handled = MainActor.assumeIsolated {
            controller.handle(message, wParam, lParam)
        }
        if let handled { return handled }
    }
    return unsafe DefWindowProcW(handle, message, wParam, lParam)
}
#endif
