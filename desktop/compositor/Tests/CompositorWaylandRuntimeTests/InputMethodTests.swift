import CompositorServer
import CompositorServerTypes
import CompositorWindowScene
import Glibc
import Layers
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import CompositorInput
@testable import CompositorWaylandRuntime

/// An input method takes the keys, hands on those it has no use for, and shows
/// its candidates at the text of whatever is typed in.
@MainActor
@Suite struct InputMethodTests {
    typealias Client = MenuTests.Client
    typealias Mapped = MenuTests.Mapped

    private let graph = WaylandTestGraph()
    private let runtime: WaylandRouterRuntime
    private let input: InputDispatch
    private let app: Client
    private let window: Mapped
    private let text: UInt32
    private let method: Client
    private let inputMethod: UInt32
    private let keyA: UInt32 = 30
    private let shift: UInt32 = 42

    // Events of zwp_input_method_v2, its grab and its popup, and of wl_keyboard.
    private let activate: UInt16 = 0
    private let deactivate: UInt16 = 1
    private let grabbedKey: UInt16 = 1
    private let grabbedModifiers: UInt16 = 2
    private let key: UInt16 = 3
    private let modifiers: UInt16 = 4

    /// An application with a window of 300 by 200, typed in, and an input
    /// method.
    init() throws {
        let sink = InMemoryCommitSink()
        runtime = try #require(
            graph.routerRuntime(author: WindowSceneAuthor(commitSinkFactory: { sink })))
        var mode = WireDisplayMode()
        mode.pixelWidth = 1280
        mode.pixelHeight = 960
        mode.refreshMhz = 60_000
        graph.server.applyDisplay(OutputState(id: 1, name: "Test", mode: mode), primary: true)
        // A layout whose apostrophe is an accent key.
        let keymap = try #require(XkbKeyboard(rules: XkbRules(layout: "us", variant: "intl")))
        input = InputDispatch(xkb: keymap, graph: runtime)
        graph.host.attach(input: input)
        runtime.seat.updateCapabilities(pointer: true, keyboard: true, touch: false)

        app = try Client(runtime)
        let texts = try Self.bind("zwp_text_input_manager_v3", for: app)
        text = app.object()
        var request = WireBuilder()
        request.message(object: texts, opcode: 1) { [app, text] in
            $0.newId(text)
            $0.object(app.seat)
        }
        app.send(request)
        window = try app.window()
        runtime.seatDriver.setKeyboardFocus(toSurfaceId: window.surface.objectId)

        method = try Client(runtime)
        let methods = try Self.bind("zwp_input_method_manager_v2", for: method)
        inputMethod = method.object()
        request = WireBuilder()
        request.message(object: methods, opcode: 0) { [method, inputMethod] in
            $0.object(method.seat)
            $0.newId(inputMethod)
        }
        method.send(request)
        _ = app.events()
        _ = method.events()
    }

    private static func bind(_ interface: String, for client: Client) throws -> UInt32 {
        let global = try #require(client.globals.first { $0.interface == interface })
        let id = client.object()
        var request = WireBuilder()
        request.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
            $0.uint(global.name)
            $0.string(interface)
            $0.uint(1)
            $0.newId(id)
        }
        client.send(request)
        return id
    }

    /// The application says where its text is, typed in from now on.
    private func type(at x: Int32, _ y: Int32, in text: UInt32? = nil) {
        let text = text ?? self.text
        var request = WireBuilder()
        request.message(object: text, opcode: 1) { _ in }
        request.message(object: text, opcode: 6) {
            for value in [x, y, 2, 16] { $0.int(value) }
        }
        request.message(object: text, opcode: 7) { _ in }
        app.send(request)
    }

    private func grab() -> UInt32 {
        let grab = method.object()
        var request = WireBuilder()
        request.message(object: inputMethod, opcode: 5) { $0.newId(grab) }
        method.send(request)
        _ = method.events()
        return grab
    }

    /// A virtual keyboard of `client`, ready for keys.
    private func keyboard(for client: Client) throws -> UInt32 {
        let keyboards = try Self.bind("zwp_virtual_keyboard_manager_v1", for: client)
        let keyboard = client.object()
        var request = WireBuilder()
        request.message(object: keyboards, opcode: 0) {
            $0.object(client.seat)
            $0.newId(keyboard)
        }
        request.message(object: keyboard, opcode: 0) {
            $0.uint(1)
            $0.uint(4096)
        }
        let fd = unsafe memfd_create("bitmeadow-keymap", 0)
        try #require(fd >= 0)
        try client.wire.send(request, fds: OwnedTestFD(fd))
        client.wire.pump()
        return keyboard
    }

    private func forward(_ key: UInt32, _ pressed: Bool, from keyboard: UInt32) {
        var request = WireBuilder()
        request.message(object: keyboard, opcode: 1) {
            $0.uint(0)
            $0.uint(key)
            $0.uint(pressed ? 1 : 0)
        }
        method.send(request)
    }

    private func press(_ key: UInt32, _ down: Bool) {
        _ = input.dispatch(
            WireEventRecord(kind: down ? .keyDown : .keyUp, data0: UInt64(key)),
            location: .annotatedSession)
    }

    /// The keys a keyboard or a grab reported, as a code and whether it is down.
    private func keys(_ events: [WireMessage], of object: UInt32, opcode: UInt16) -> [[UInt32]] {
        events.filter { $0.objectId == object && $0.opcode == opcode }.map {
            [$0.u32(8), $0.u32(12)]
        }
    }

    private func appKeys() -> [[UInt32]] { keys(app.events(), of: app.keyboard, opcode: key) }

    @Test func aKeyHandedOnReachesTheApplicationAloneAndOnce() throws {
        type(at: 20, 30)
        let grab = grab()
        let keyboard = try keyboard(for: method)

        press(keyA, true)
        #expect(keys(method.events(), of: grab, opcode: grabbedKey) == [[keyA, 1]])
        #expect(appKeys().isEmpty)
        // The key is still held on the user's keyboard.
        forward(keyA, true, from: keyboard)
        #expect(appKeys() == [[keyA, 1]])
        #expect(keys(method.events(), of: grab, opcode: grabbedKey).isEmpty)
        forward(keyA, false, from: keyboard)
        #expect(appKeys() == [[keyA, 0]])
        press(keyA, false)
        #expect(keys(method.events(), of: grab, opcode: grabbedKey) == [[keyA, 0]])
        #expect(appKeys().isEmpty)
    }

    /// Text the application's text field was given, by the event that gave it.
    private func texts(_ events: [WireMessage], opcode: UInt16) -> [String] {
        events.filter { $0.objectId == text && $0.opcode == opcode }.compactMap { $0.string(0) }
    }

    /// Without an input method the accent shows in the field and joins its
    /// letter there, and the application hears neither key.
    @Test func anAccentIsComposedInTheTextField() throws {
        let (preedit, commit): (UInt16, UInt16) = (2, 3)
        let (accent, keyE): (UInt32, UInt32) = (40, 18)
        type(at: 20, 30)
        press(accent, true)
        press(accent, false)
        var events = app.events()
        #expect(texts(events, opcode: preedit) == ["´"])
        #expect(keys(events, of: app.keyboard, opcode: key).isEmpty)
        press(keyE, true)
        press(keyE, false)
        events = app.events()
        #expect(texts(events, opcode: commit) == ["é"])
        #expect(texts(events, opcode: preedit).isEmpty)
        #expect(keys(events, of: app.keyboard, opcode: key).isEmpty)
        press(keyE, true)
        press(keyE, false)
        #expect(appKeys() == [[keyE, 1], [keyE, 0]])

        // An input method composes for itself.
        let grab = grab()
        press(accent, true)
        #expect(keys(method.events(), of: grab, opcode: grabbedKey) == [[accent, 1]])
        #expect(texts(app.events(), opcode: preedit).isEmpty)
    }

    /// An application without a text field composes by itself.
    @Test func anAccentReachesAnApplicationThatTakesNoText() throws {
        press(40, true)
        press(40, false)
        #expect(appKeys() == [[40, 1], [40, 0]])
    }

    @Test func modifiersHandedOnReachTheApplicationAlone() throws {
        type(at: 20, 30)
        let grab = grab()
        let keyboard = try keyboard(for: method)
        press(shift, true)
        #expect(method.events().contains { $0.objectId == grab && $0.opcode == grabbedModifiers })
        var request = WireBuilder()
        request.message(object: keyboard, opcode: 2) {
            for value: UInt32 in [1, 0, 0, 0] { $0.uint(value) }
        }
        method.send(request)
        let told = app.events().filter { $0.objectId == app.keyboard && $0.opcode == modifiers }
        #expect(told.map { $0.u32(4) } == [1])
        #expect(!method.events().contains { $0.objectId == grab })
    }

    @Test func aReleaseGoesWhereItsPressWent() throws {
        type(at: 20, 30)
        press(keyA, true)
        #expect(appKeys() == [[keyA, 1]])
        let grab = grab()
        press(keyA, false)
        #expect(appKeys() == [[keyA, 0]])
        #expect(keys(method.events(), of: grab, opcode: grabbedKey).isEmpty)

        // Taken by the input method, which then lets the keyboard go.
        press(keyA, true)
        #expect(keys(method.events(), of: grab, opcode: grabbedKey) == [[keyA, 1]])
        var request = WireBuilder()
        request.message(object: grab, opcode: 0) { _ in }
        method.send(request)
        press(keyA, false)
        #expect(appKeys().isEmpty)
        press(keyA, true)
        press(keyA, false)
        #expect(appKeys() == [[keyA, 1], [keyA, 0]])
    }

    /// An input method that dies leaves no key held in the application.
    @Test func whatAnInputMethodHeldIsReleasedWithIt() throws {
        type(at: 20, 30)
        _ = grab()
        let keyboard = try keyboard(for: method)
        press(keyA, true)
        forward(keyA, true, from: keyboard)
        #expect(appKeys() == [[keyA, 1]])
        method.wire.destroy()
        #expect(appKeys() == [[keyA, 0]])
        press(keyA, false)
        #expect(appKeys().isEmpty)
    }

    @Test func onlyAnInputMethodMayHaveAVirtualKeyboard() throws {
        _ = try keyboard(for: app)
        let error = try #require(WaylandProtocolConformanceTests.WireError.first(app.events()))
        #expect(error.code == ZwpVirtualKeyboardManagerV1Error.unauthorized.rawValue)
    }

    @Test func onlyTheEnabledTextInputIsHeard() throws {
        type(at: 20, 30)
        #expect(method.events().filter { $0.objectId == inputMethod }.first?.opcode == activate)
        let texts = try Self.bind("zwp_text_input_manager_v3", for: app)
        let other = app.object()
        var request = WireBuilder()
        request.message(object: texts, opcode: 1) {
            $0.newId(other)
            $0.object(app.seat)
        }
        request.message(object: other, opcode: 7) { _ in }
        app.send(request)
        #expect(!method.events().contains { $0.objectId == inputMethod })
        request = WireBuilder()
        request.message(object: text, opcode: 2) { _ in }
        request.message(object: text, opcode: 7) { _ in }
        app.send(request)
        #expect(method.events().contains { $0.objectId == inputMethod && $0.opcode == deactivate })
    }

    /// A password typed on the lock screen is nobody else's.
    @Test func theLockScreenHasNoInputMethod() throws {
        type(at: 20, 30)
        let grab = grab()
        let shown = WlOutput(
            state: testOutput(id: 9, pixelWidth: 1280, pixelHeight: 960, name: "LOCK-1"))
        shown.register(in: runtime.router)
        runtime.compositor.addOutput(shown)
        let global = try #require(
            app.events().filter { $0.objectId == 2 && $0.opcode == 0 }
                .compactMap { $0.registryGlobal() }.first { $0.interface == "wl_output" })
        let locks = try Self.bind("ext_session_lock_manager_v1", for: app)
        let output = app.object()
        var request = WireBuilder()
        request.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
            $0.uint(global.name)
            $0.string(global.interface)
            $0.uint(1)
            $0.newId(output)
        }
        app.send(request)
        let (surface, lock, role) = (app.object(), app.object(), app.object())
        let earlier = Set(runtime.compositor.liveSurfaceIDs)
        request = WireBuilder()
        request.message(object: app.compositor, opcode: 0) { $0.newId(surface) }
        request.message(object: locks, opcode: 1) { $0.newId(lock) }
        request.message(object: lock, opcode: 1) {
            $0.newId(role)
            $0.object(surface)
            $0.object(output)
        }
        app.send(request)
        let made = try #require(
            runtime.compositor.liveSurfaceIDs.first { !earlier.contains($0) })
        let locked = try #require(runtime.compositor.surface(id: made))
        let client = try #require(locked.protocolResource?.clientID)
        runtime.seat.keyboardEnter(locked)
        _ = (app.events(), method.events())

        type(at: 0, 0)
        runtime.seat.keyboardKey(clientKey: client, timeMsec: 0, keycode: keyA, keyState: 1)
        #expect(appKeys() == [[keyA, 1]])
        #expect(!method.events().contains { $0.objectId == inputMethod || $0.objectId == grab })
    }

    // MARK: Candidates

    /// A window of candidates, 120 by 60, drawn.
    private func candidates() throws -> (popup: UInt32, surface: WlSurface) {
        let (wire, popup) = (method.object(), method.object())
        let (pool, buffer) = (method.object(), method.object())
        let earlier = Set(runtime.compositor.liveSurfaceIDs)
        let fd = unsafe memfd_create("bitmeadow-candidates", 0)
        try #require(fd >= 0)
        try #require(ftruncate(fd, 120 * 60 * 4) == 0)
        var request = WireBuilder()
        request.message(object: method.compositor, opcode: 0) { $0.newId(wire) }
        request.message(object: inputMethod, opcode: 4) {
            $0.newId(popup)
            $0.object(wire)
        }
        request.message(object: method.shm, opcode: 0) {
            $0.newId(pool)
            $0.int(120 * 60 * 4)
        }
        request.message(object: pool, opcode: 0) {
            $0.newId(buffer)
            for value: Int32 in [0, 120, 60, 480] { $0.int(value) }
            $0.uint(0)
        }
        request.message(object: wire, opcode: 1) {
            $0.object(buffer)
            $0.int(0)
            $0.int(0)
        }
        request.message(object: wire, opcode: 6) { _ in }
        try method.wire.send(request, fds: OwnedTestFD(fd))
        method.wire.pump()
        let made = try #require(
            runtime.compositor.liveSurfaceIDs.first { !earlier.contains($0) })
        let surface = try #require(runtime.compositor.surface(id: made))
        // What the renderer's upload tells a real session.
        surface.committedLogicalWidth = 120
        surface.committedLogicalHeight = 60
        return (popup, surface)
    }

    /// Puts the window's content at a point of the desktop.
    private func place(x: Double, y: Double) throws {
        let model = try #require(
            graph.server.windows.window(bySurfaceObjectId: window.surface.objectId))
        let insets = model.chromeInsets
        model.setFrame(
            WindowRect(
                x: x - insets.left, y: y - insets.top, width: 300 + insets.left + insets.right,
                height: 200 + insets.top + insets.bottom))
    }

    /// Where the text was last said to be in the candidates.
    private func textRectangle(_ popup: UInt32) -> [Int32]? {
        method.events().last { $0.objectId == popup && $0.opcode == 0 }
            .map { event in [0, 4, 8, 12].map { event.i32($0) } }
    }

    @Test func candidatesShowAtTheTextWhileItIsTypedIn() throws {
        try place(x: 100, y: 100)
        let (popup, surface) = try candidates()
        #expect(surface.parentPopupSurface == nil)

        type(at: 20, 30)
        #expect(surface.parentPopupSurface === window.surface)
        #expect(surface.placeInWindow.origin == GeometryPoint(x: 20, y: 46))
        #expect(textRectangle(popup) == [0, -16, 2, 16])
        #expect(
            runtime.compositor.popups(over: window.surface.objectId).map(\.surfaceID)
                == [surface.objectId])
        let hit = runtime.hitTester.hitTest(sx: 130, sy: 160)
        #expect(UInt32(truncatingIfNeeded: hit.surfaceId) == surface.objectId)

        type(at: 60, 30)
        #expect(surface.placeInWindow.origin == GeometryPoint(x: 60, y: 46))

        runtime.seatDriver.setKeyboardFocus(toSurfaceId: 0)
        #expect(surface.parentPopupSurface == nil)
        #expect(runtime.compositor.popups(over: window.surface.objectId).isEmpty)
    }

    /// The display is 1280 by 960.
    @Test func candidatesStayOnTheDisplay() throws {
        let (popup, surface) = try candidates()
        try place(x: 1000, y: 800)
        type(at: 250, 100)
        // Above the text, and as far right as they fit.
        #expect(surface.placeInWindow.origin == GeometryPoint(x: 160, y: 40))
        #expect(textRectangle(popup) == [90, 60, 2, 16])
    }

    @Test func candidatesForTextInAMenuAreOverIt() throws {
        try place(x: 100, y: 100)
        let (_, surface) = try candidates()
        input.cursorX = 110
        input.cursorY = 110
        input.processCursorMotion(WireEventRecord(kind: .mouseMoved, x: 110, y: 110))
        for kind in [WireEventKind.leftMouseDown, .leftMouseUp] {
            input.handleMouseButton(WireEventRecord(kind: kind, data0: 0x110))
        }
        let release = try #require(
            app.input().last { $0.objectId == app.pointer && $0.opcode == 3 })
        let menu = try app.menu(over: window, x: 50, y: 50, serial: release.u32(0))
        type(at: 20, 30)
        // The menu's content starts 10 in from its surface.
        #expect(surface.parentPopupSurface === menu.surface)
        #expect(surface.placeInWindow.origin == GeometryPoint(x: 60, y: 86))
        #expect(runtime.seat.popupGrabAdmits(surface))
        #expect(
            runtime.compositor.popups(over: window.surface.objectId).map(\.surfaceID)
                == [menu.surface.objectId, surface.objectId])
    }
}

extension WlSurface {
    /// The surface this popup shows over.
    fileprivate var parentPopupSurface: WlSurface? { popup?.parentSurface }
}
