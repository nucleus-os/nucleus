// The window thread delivers lifecycle and input, runs the UI frame at
// the received target and stages its roots for a shared publication.

#if os(Windows)
import BitmeadowApp
import BitmeadowDiagnostics
import BitmeadowPresentation
import BitmeadowUI
import WindowsHostC
import WindowsUIC
import WindowsTranslation
import WindowsPresentation
import WinSDK

@MainActor
@safe final class WindowsSceneController {
    private unowned let host: BitmeadowWindowsHost
    let request: ScenePresentationRequest
    let scene: WindowScene
    let window: Window
    let outputID: UInt64
    private let handle: HWND
    private let instance: HINSTANCE
    private var input = WindowsInputState()
    private let textInput: WindowsTextInput
    private let accessibility: WindowsAccessibilityTree
    private var dropTarget: WindowsDropTarget?
    private var isShown = false
    private var isClosed = false

    init(
        host: BitmeadowWindowsHost,
        request: ScenePresentationRequest,
        scene: WindowScene,
        window: Window,
        outputID: UInt64
    ) throws(PlatformAppHostError) {
        let instance = unsafe bitmeadow_windows_instance()
        guard let instance = unsafe instance, unsafe WindowsWindowClass.register(instance) else {
            throw .presentationFailed("cannot register the window class")
        }
        let title = request.title.isEmpty ? "Bitmeadow" : request.title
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
        unsafe self.instance = instance
        self.host = host
        self.request = request
        self.scene = scene
        self.window = window
        self.outputID = outputID
        unsafe self.handle = created
        unsafe textInput = WindowsTextInput(window: created)
        unsafe accessibility = WindowsAccessibilityTree(window: created) { [weak scene] request in
            scene?.accessibilityTree.perform(request)
        }
        window.installTextInputAdapter(textInput)
        _ = unsafe SetWindowLongPtrW(
            created, GWLP_USERDATA,
            LONG_PTR(Int(bitPattern: Unmanaged.passUnretained(self).toOpaque())))
        scene.setFrameRequestHandler { [weak self] in
            self?.requestFrame()
        }
        scene.onCursorChange = { [weak self] _ in
            self?.showCursor()
        }
        window.orderFront()
        geometryDidChange()
        let dropTarget = unsafe WindowsDropTarget(window: created, scene: scene) {
            [weak self] point in
            self?.scenePoint(screen: point) ?? .zero
        }
        if dropTarget.register() {
            self.dropTarget = dropTarget
        } else {
            BitmeadowLogger(subsystem: "windows-host").error(
                "the window takes no drops: OLE refused its target")
        }
    }

    /// A screen pixel as a point in the scene.
    private func scenePoint(screen point: POINTL) -> Point {
        var client = POINT(x: point.x, y: point.y)
        _ = unsafe ScreenToClient(handle, &client)
        let scale = Double(max(96, unsafe GetDpiForWindow(handle))) / 96
        return scene.scenePoint(
            Point(x: Double(client.x) / scale, y: Double(client.y) / scale), in: window)
    }

    /// Show the window once its first frame is on its swapchain. Until then
    /// the window stays hidden: opening the device and compiling pipelines
    /// can take seconds, and an earlier window would show nothing drawn.
    func show() {
        guard !isShown, !isClosed else { return }
        isShown = true
        _ = unsafe ShowWindow(handle, SW_SHOWNORMAL)
        _ = unsafe SetForegroundWindow(handle)
    }

    // MARK: Frames

    func requestFrame() {
        if !isClosed { host.services.request(outputID) }
    }

    /// Ask for the frame that shows `time`, in presentation nanoseconds.
    func requestFrame(at time: UInt64) {
        if !isClosed { scene.uiContext.requestFrame(at: time) }
    }

    func renderFrame(_ tick: WindowsTick) {
        guard !isClosed, scene.activationState != .disconnected,
            host.services.accepts(outputID, tick: tick)
        else { return }
        let target = tick.target
        // Its clients read a tree of their own, which only a frame refreshes.
        scene.uiContext.describesEveryFrame = UiaClientsAreListening()
        do {
            let frame = try scene.runFrame(
                FrameTime(
                    targetPresentationNanoseconds: target.presentationNanoseconds,
                    deadlineNanoseconds: target.deadlineNanoseconds,
                    refreshIntervalNanoseconds: target.refreshIntervalNanoseconds))
            let root = frame.published.visualContent.first {
                $0.id == window.id.rawValue && $0.visible && $0.rootLayerID != 0
            }?.rootLayerID
            guard !isClosed else { return }
            if scene.uiContext.describesEveryFrame { publishAccessibility() }
            host.services.stage(
                outputID, tick: tick, contextID: scene.visualContext.id.rawValue, root: root)
        } catch {
            BitmeadowLogger(subsystem: "windows-host").error(
                "scene \(request.id.rawValue) publication failed: \(error)")
        }
    }

    // MARK: Accessibility

    /// Give UI Automation's providers the scene's current tree, and tell its
    /// clients where focus went.
    private func publishAccessibility() {
        let update = scene.accessibilityTree.publish()
        accessibility.update(
            scene.accessibilityTree.snapshot, root: window.accessibilityID,
            origin: window.frame.origin, scale: Double(max(96, unsafe GetDpiForWindow(handle))) / 96
        )
        for notification in update.notifications where notification.kind == .focus {
            if let target = notification.target, target != window.accessibilityID {
                accessibility.raiseFocus(target)
            }
        }
    }

    // MARK: Geometry

    /// Replace the output generation and publish the new logical bounds.
    private func geometryDidChange() {
        guard !isClosed else { return }
        var client = RECT()
        guard unsafe GetClientRect(handle, &client) else { return }
        let scale = self.scale
        let pixelWidth = client.right - client.left
        let pixelHeight = client.bottom - client.top
        unsafe host.services.configure(
            outputID, window: handle, instance: instance,
            width: pixelWidth, height: pixelHeight, scale: scale,
            interval: WindowsMonitor.refreshInterval(of: handle))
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

    // MARK: Appearance and cursor

    func apply(_ colorScheme: SystemColorScheme) {
        guard !isClosed else { return }
        scene.uiContext.updateEnvironment(colorScheme.environment)
        scene.palette = colorScheme.palette
        unsafe WindowsSystemSettings.applyFrame(
            handle, dark: colorScheme.environment.appearance == .dark)
        requestFrame()
    }

    /// Show the cursor the hovered view wants while the pointer is over the
    /// client area; Windows asks again with WM_SETCURSOR as it moves.
    private func showCursor() {
        var point = POINT()
        var client = RECT()
        guard unsafe GetCursorPos(&point), unsafe ScreenToClient(handle, &point),
            unsafe GetClientRect(handle, &client), unsafe PtInRect(&client, point)
        else { return }
        setCursor()
    }

    private func setCursor() {
        let resource = WindowsCursor.resource(scene.cursor)
        let cursor = unsafe LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: UInt(resource)))
        _ = unsafe SetCursor(cursor)
    }

    // MARK: Messages

    /// Handle one of the window's messages. Nil leaves it to Windows.
    func handle(_ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        // DefWindowProc destroys an HWND on WM_CLOSE. Consume repeats
        // until the device has retired its swapchain and surface.
        if isClosed { return Int32(message) == WM_CLOSE ? 0 : nil }
        switch Int32(message) {
        case WM_SIZE:
            // A minimized window presents nothing until it is restored,
            // which sizes it again.
            if wParam == WPARAM(SIZE_MINIMIZED) {
                unsafe host.services.configure(
                    outputID, window: handle, instance: instance,
                    width: 0, height: 0, scale: scale,
                    interval: WindowsMonitor.refreshInterval(of: handle))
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
            if !(unsafe IsIconic(handle)) { geometryDidChange() }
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
        case WM_SETCURSOR:
            // Over the frame Windows shows its own resize cursors.
            guard Int32(truncatingIfNeeded: lParam & 0xFFFF) == HTCLIENT else { return nil }
            setCursor()
            return 1
        case WM_IME_SETCONTEXT:
            // The composition shows inside the text client, so the input
            // method's own composition window stays hidden.
            let shown = wParam != 0 ? lParam & ~LPARAM(Int(bitPattern: 0x8000_0000)) : lParam
            return unsafe DefWindowProcW(handle, message, wParam, shown)
        case WM_IME_STARTCOMPOSITION where textInput.isActive:
            return 0
        case WM_IME_COMPOSITION where textInput.isActive:
            textInput.compose(UInt32(truncatingIfNeeded: lParam))
            return 0
        case WM_IME_ENDCOMPOSITION where textInput.isActive:
            textInput.endComposition()
            return 0
        case WM_GETOBJECT where Int32(truncatingIfNeeded: lParam) == UiaRootObjectId:
            // A client starts reading the window: it reads the tree as of now.
            publishAccessibility()
            let root = unsafe accessibility.rootProvider()
            defer { _ = unsafe root.pointee.lpVtbl.pointee.Release(root) }
            // UI Automation holds its own reference to the root.
            return unsafe UiaReturnRawElementProvider(handle, wParam, lParam, root)
        case WM_SETTINGCHANGE, WM_THEMECHANGED, WM_SYSCOLORCHANGE:
            host.systemSettingsDidChange()
            return nil
        case let pointer where WindowsPointerInput.messages[UINT(pointer)] != nil:
            // Windows turns a pointer message it receives back into the
            // mouse messages of the mouse and the touchpad.
            guard
                let message = WindowsPointerInput.messages[UINT(pointer)],
                let sample = unsafe WindowsPointerInput.sample(
                    message, wParam: wParam, window: handle, scale: scale,
                    timestamp: WindowsTime.nanoseconds())
            else { return nil }
            for var event in WindowsPointerTranslation.events(sample) {
                event.location = scene.scenePoint(event.location, in: window)
                scene.receiveInput(event)
            }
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
                message: message, wParam: wParam, lParam: clientCoordinates(message, lParam),
                scale: scale,
                timestamp: timestamp, characters: characters)
        else { return nil }
        if let effect { unsafe WindowsInputState.perform(effect, on: handle) }
        deliver(record)
        return 0
    }

    /// A wheel message's pointer, which Windows gives in screen
    /// coordinates, in the client area's; every other message's lParam.
    private func clientCoordinates(_ message: UINT, _ lParam: LPARAM) -> LPARAM {
        guard [WM_MOUSEWHEEL, WM_MOUSEHWHEEL].contains(Int32(message)) else { return lParam }
        var point = POINT(
            x: LONG(Int16(truncatingIfNeeded: lParam & 0xFFFF)),
            y: LONG(Int16(truncatingIfNeeded: (lParam >> 16) & 0xFFFF)))
        _ = unsafe ScreenToClient(handle, &point)
        return LPARAM(UInt16(truncatingIfNeeded: point.x)) | LPARAM(
            UInt16(truncatingIfNeeded: point.y)) << 16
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

    /// Disconnect the scene and revoke the output. The host keeps the
    /// controller alive until the render thread confirms retirement.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        do {
            try scene.disconnect()
        } catch {
            BitmeadowLogger(subsystem: "windows-host").error(
                "scene \(request.id.rawValue) disconnect failed: \(error)")
        }
        scene.uiContext.imageRequests.shutdown()
        scene.uiContext.services.pasteboard.shutdown()
        window.installTextInputAdapter(nil)
        dropTarget?.revoke()
        dropTarget = nil
        host.sceneDidClose(self)
    }

    func destroy() {
        precondition(isClosed)
        _ = unsafe SetWindowLongPtrW(handle, GWLP_USERDATA, 0)
        // Clients holding the window's providers find them gone.
        _ = unsafe UiaReturnRawElementProvider(handle, 0, 0, nil)
        _ = unsafe DestroyWindow(handle)
    }
}

/// The window class every scene's window belongs to. Its procedure hands
/// each message to the window's controller.
@MainActor
enum WindowsWindowClass {
    static let name = "BitmeadowWindow"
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
