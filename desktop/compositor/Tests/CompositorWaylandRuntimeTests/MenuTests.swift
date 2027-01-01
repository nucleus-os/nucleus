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

/// Menus are part of their window: they take input where they show, and hold
/// the seat until they close.
@MainActor
@Suite struct MenuTests {
    /// A surface a client mapped, and the objects it made for it.
    struct Mapped {
        let wire: UInt32
        let role: UInt32
        let object: UInt32
        let surface: WlSurface
    }

    /// One client with a pointer and a keyboard.
    @MainActor
    final class Client {
        let wire: WaylandTestClient
        let runtime: WaylandRouterRuntime
        let (compositor, seat, shell, shm): (UInt32, UInt32, UInt32, UInt32) = (3, 4, 5, 6)
        let (pointer, keyboard): (UInt32, UInt32) = (7, 8)
        let globals: [(name: UInt32, interface: String, version: UInt32)]
        private var next: UInt32 = 9

        init(_ runtime: WaylandRouterRuntime) throws {
            self.runtime = runtime
            wire = try #require(WaylandTestClient(display: runtime.router.display))
            globals = wire.globals()
            var setup = WireBuilder()
            for (interface, id) in [
                ("wl_compositor", compositor), ("wl_seat", seat), ("xdg_wm_base", shell),
                ("wl_shm", shm),
            ] {
                let global = try #require(globals.first { $0.interface == interface })
                setup.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                    $0.uint(global.name)
                    $0.string(interface)
                    $0.uint(global.version)
                    $0.newId(id)
                }
            }
            setup.request(object: seat, opcode: WlSeatRequestOpcode.getPointer) {
                $0.newId(pointer)
            }
            setup.request(object: seat, opcode: WlSeatRequestOpcode.getKeyboard) {
                $0.newId(keyboard)
            }
            send(setup)
            _ = wire.drainEvents()
        }

        func send(_ request: WireBuilder) {
            wire.send(request)
            wire.pump()
        }

        func object() -> UInt32 {
            defer { next += 1 }
            return next
        }

        /// What the client was told since the last call.
        func events() -> [WireMessage] {
            runtime.router.flushClients()
            wire.pump()
            return wire.drainEvents()
        }

        /// The pointer's and keyboard's events, but frames and modifiers.
        func input() -> [WireMessage] {
            events().filter {
                $0.objectId == pointer && $0.opcode != 5 || $0.objectId == keyboard && $0.opcode < 4
            }
        }

        /// A window of 300 by 200.
        func window() throws -> Mapped {
            try map(width: 300, height: 200) { request, role, object in
                request.message(object: role, opcode: 1) { $0.newId(object) }
            }
        }

        /// A menu of `width` by 100 at a point of its parent's content, with a
        /// margin of 10 all round it for its shadow. The input `serial` grabs
        /// the seat.
        func menu(
            over parent: Mapped, x: Int32, y: Int32, width: Int32 = 100, serial: UInt32? = nil
        ) throws -> Mapped {
            let positioner = object()
            var request = WireBuilder()
            request.message(object: shell, opcode: 1) { $0.newId(positioner) }
            request.message(object: positioner, opcode: 1) {  // set_size
                $0.int(width)
                $0.int(100)
            }
            request.message(object: positioner, opcode: 2) {  // set_anchor_rect
                $0.int(x)
                $0.int(y)
                $0.int(1)
                $0.int(1)
            }
            request.message(object: positioner, opcode: 3) { $0.uint(5) }  // top left
            request.message(object: positioner, opcode: 4) { $0.uint(8) }  // down and right
            send(request)
            let menu = try map(width: width + 20, height: 120) { request, role, object in
                request.message(object: role, opcode: 2) {  // get_popup
                    $0.newId(object)
                    $0.object(parent.role)
                    $0.object(positioner)
                }
                if let serial {
                    request.message(object: object, opcode: 1) {  // grab
                        $0.object(self.seat)
                        $0.uint(serial)
                    }
                }
            }
            var shadow = WireBuilder()
            shadow.message(object: menu.role, opcode: 3) {  // set_window_geometry
                $0.int(10)
                $0.int(10)
                $0.int(width)
                $0.int(100)
            }
            let region = object()
            shadow.message(object: compositor, opcode: 1) { $0.newId(region) }
            shadow.message(object: region, opcode: 1) {
                $0.int(10)
                $0.int(10)
                $0.int(width)
                $0.int(100)
            }
            shadow.message(object: menu.wire, opcode: 5) { $0.object(region) }
            shadow.message(object: menu.wire, opcode: 6) { _ in }
            send(shadow)
            return menu
        }

        func close(_ menu: Mapped) {
            var request = WireBuilder()
            request.message(object: menu.object, opcode: 0) { _ in }
            request.message(object: menu.role, opcode: 0) { _ in }
            request.message(object: menu.wire, opcode: 0) { _ in }
            send(request)
        }

        private func map(
            width: Int32, height: Int32,
            role makeRole: (inout WireBuilder, _ role: UInt32, _ object: UInt32) -> Void
        ) throws -> Mapped {
            let (surfaceID, role, object) = (object(), object(), object())
            let earlier = Set(runtime.compositor.liveSurfaceIDs)
            var request = WireBuilder()
            request.message(object: compositor, opcode: 0) { $0.newId(surfaceID) }
            request.message(object: shell, opcode: 2) {
                $0.newId(role)
                $0.object(surfaceID)
            }
            makeRole(&request, role, object)
            request.message(object: surfaceID, opcode: 6) { _ in }
            send(request)
            let told = wire.drainEvents()
            let configure = try #require(WireMessage.first(told, object: role, opcode: 0))

            let (pool, buffer) = (self.object(), self.object())
            let fd = unsafe memfd_create("bitmeadow-menu", 0)
            try #require(fd >= 0)
            let memory = OwnedTestFD(fd)
            try #require(ftruncate(fd, off_t(width * height * 4)) == 0)
            var draw = WireBuilder()
            draw.message(object: shm, opcode: 0) {
                $0.newId(pool)
                $0.int(width * height * 4)
            }
            draw.message(object: pool, opcode: 0) {
                $0.newId(buffer)
                for value in [0, width, height, width * 4] { $0.int(value) }
                $0.uint(0)
            }
            draw.message(object: role, opcode: 4) { $0.uint(configure.u32(0)) }
            draw.message(object: surfaceID, opcode: 1) {
                $0.object(buffer)
                $0.int(0)
                $0.int(0)
            }
            draw.message(object: surfaceID, opcode: 6) { _ in }
            try wire.send(draw, fds: memory)
            wire.pump()
            let made = runtime.compositor.liveSurfaceIDs.first { !earlier.contains($0) }
            let surface = try #require(made.flatMap { runtime.compositor.surface(id: $0) })
            // What the renderer's upload tells a real session.
            surface.committedLogicalWidth = Double(width)
            surface.committedLogicalHeight = Double(height)
            return Mapped(wire: surfaceID, role: role, object: object, surface: surface)
        }
    }

    let graph = WaylandTestGraph()
    let runtime: WaylandRouterRuntime
    let input: InputDispatch

    init() throws {
        let sink = InMemoryCommitSink()
        runtime = try #require(
            graph.routerRuntime(author: WindowSceneAuthor(commitSinkFactory: { sink })))
        var mode = WireDisplayMode()
        mode.pixelWidth = 1280
        mode.pixelHeight = 960
        mode.refreshMhz = 60_000
        graph.server.applyDisplay(OutputState(id: 1, name: "Test", mode: mode), primary: true)
        input = InputDispatch(xkb: try #require(XkbKeyboard()), graph: runtime)
        graph.host.attach(input: input)
        runtime.seat.updateCapabilities(pointer: true, keyboard: true, touch: false)
    }

    /// Where the window's content starts on the desktop, once it is put at a
    /// point of it.
    private func place(_ window: Mapped, x: Double, y: Double) throws -> GeometryPoint {
        let model = try #require(
            graph.server.windows.window(bySurfaceObjectId: window.surface.objectId))
        let insets = model.chromeInsets
        model.setFrame(
            WindowRect(
                x: x, y: y, width: 300 + insets.left + insets.right,
                height: 200 + insets.top + insets.bottom))
        return GeometryPoint(x: x + insets.left, y: y + insets.top)
    }

    private func move(to x: Double, _ y: Double) {
        input.cursorX = x
        input.cursorY = y
        input.processCursorMotion(WireEventRecord(kind: .mouseMoved, x: x, y: y))
    }

    private func press(_ down: Bool) {
        input.handleMouseButton(
            WireEventRecord(kind: down ? .leftMouseDown : .leftMouseUp, data0: 0x110))
    }

    /// Clicks a point of the desktop. Returns the release's serial, which is
    /// what an application opens a menu with.
    private func click(_ client: Client, _ x: Double, _ y: Double) throws -> UInt32 {
        move(to: x, y)
        press(true)
        press(false)
        return try #require(
            client.input().last { $0.objectId == client.pointer && $0.opcode == 3 }
        ).u32(0)
    }

    // wl_pointer's events.
    private let enter: UInt16 = 0
    private let leave: UInt16 = 1
    private let motion: UInt16 = 2
    private let button: UInt16 = 3

    @Test func aMenuOfAMenuTakesInputWhereItShows() throws {
        let client = try Client(runtime)
        let window = try client.window()
        let content = try place(window, x: 100, y: 100)
        // It reaches past the window's right edge, and its own menu past it.
        let first = try client.menu(over: window, x: 250, y: 20)
        let second = try client.menu(over: first, x: 90, y: 30)

        func hit(_ x: Double, _ y: Double) -> HitResult {
            runtime.hitTester.hitTest(sx: content.x + x, sy: content.y + y)
        }
        // A menu's content starts past its own shadow.
        #expect(hit(255, 25).surfaceId == UInt64(first.surface.objectId))
        #expect(hit(255, 25).localX == 15 && hit(255, 25).localY == 15)
        // The second starts 340 across and 50 down, over the first.
        #expect(hit(345, 55).surfaceId == UInt64(second.surface.objectId))
        #expect(hit(345, 55).localX == 15 && hit(345, 55).localY == 15)
        #expect(hit(345, 45).surfaceId == UInt64(first.surface.objectId))
        // The shadow lets input through to what is below.
        #expect(hit(245, 25).surfaceId == UInt64(window.surface.objectId))
        #expect(hit(245, 25).localX == 245)

        client.close(second)
        #expect(hit(345, 55).surfaceId == UInt64(first.surface.objectId))
    }

    /// A menu's subsurface, and one inside that, are placed from the menu's
    /// content, where input finds them too.
    @Test func aMenusSubsurfacesAreWhereTheMenuIs() throws {
        let client = try Client(runtime)
        let window = try client.window()
        let content = try place(window, x: 100, y: 100)
        let menu = try client.menu(over: window, x: 250, y: 20)
        let subcompositor = try #require(
            client.globals.first { $0.interface == "wl_subcompositor" })
        var request = WireBuilder()
        let base = client.object()
        request.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
            $0.uint(subcompositor.name)
            $0.string("wl_subcompositor")
            $0.uint(subcompositor.version)
            $0.newId(base)
        }
        var parent = menu.wire
        for (x, y) in [(Int32(30), Int32(40)), (5, 6)] {
            let (surface, role) = (client.object(), client.object())
            request.message(object: client.compositor, opcode: 0) { $0.newId(surface) }
            request.message(object: base, opcode: 1) {
                $0.newId(role)
                $0.object(surface)
                $0.object(parent)
            }
            request.message(object: role, opcode: 1) {
                $0.int(x)
                $0.int(y)
            }
            request.message(object: parent, opcode: 6) { _ in }
            parent = surface
        }
        // The menu's commit applies what its subsurfaces committed before it.
        request.message(object: menu.wire, opcode: 6) { _ in }
        client.send(request)

        let outer = try #require(menu.surface.subsurfaceChildren.first)
        // The menu's surface starts 10 before its content.
        #expect(outer.placeInWindow.origin == GeometryPoint(x: 250 - 10 + 30, y: 20 - 10 + 40))
        #expect(outer.placeInWindow.popup === menu.surface.popup)
        outer.committedLogicalWidth = 20
        outer.committedLogicalHeight = 20
        let hit = runtime.hitTester.hitTest(sx: content.x + 271, sy: content.y + 52)
        #expect(hit.surfaceId == UInt64(outer.objectId))
        #expect(hit.localX == 1 && hit.localY == 2)
        let inner = try #require(outer.subsurfaceChildren.first)
        #expect(inner.placeInWindow.origin == GeometryPoint(x: 275, y: 56))
    }

    @Test func aMenuHoldsTheSeatUntilAPressElsewhere() throws {
        let client = try Client(runtime)
        let other = try Client(runtime)
        let window = try client.window()
        let content = try place(window, x: 100, y: 100)
        let behind = try other.window()
        let away = try place(behind, x: 700, y: 100)
        input.setKeyboardFocusSurface(UInt64(window.surface.objectId))

        let serial = try click(client, content.x + 20, content.y + 20)
        let menu = try client.menu(over: window, x: 250, y: 20, serial: serial)
        // The keyboard goes from the window to the menu.
        let keys = client.input().filter { $0.objectId == client.keyboard }
        #expect(keys.map(\.opcode) == [2, 1])
        #expect(keys.last?.u32(4) == menu.wire)
        _ = other.input()

        move(to: content.x + 260, content.y + 40)
        press(true)
        press(false)
        #expect(client.input().map(\.opcode) == [leave, enter, motion, button, button])

        // Another application gets nothing until the press that closes the
        // menu is over.
        move(to: away.x + 50, away.y + 50)
        #expect(other.input().isEmpty)
        press(true)
        let told = client.events()
        #expect(WireMessage.first(told, object: menu.object, opcode: 1) != nil, "popup_done")
        #expect(
            told.filter { $0.objectId == client.keyboard && $0.opcode < 3 }.map(\.opcode) == [2, 1])
        #expect(other.input().isEmpty)
        press(false)
        #expect(other.input().map(\.opcode) == [enter])
        #expect(input.keyboardFocusID() == UInt64(window.surface.objectId))
    }

    /// A press opens the menu, and its release picks an entry.
    @Test func aPressCanEndInTheMenuItOpened() throws {
        let client = try Client(runtime)
        let window = try client.window()
        let content = try place(window, x: 100, y: 100)
        move(to: content.x + 20, content.y + 20)
        press(true)
        let serial = try #require(
            client.input().last { $0.objectId == client.pointer && $0.opcode == button }
        ).u32(0)
        let menu = try client.menu(over: window, x: 20, y: 40, serial: serial)
        _ = client.events()
        move(to: content.x + 40, content.y + 60)
        press(false)
        let told = client.input().filter { $0.objectId == client.pointer }
        #expect(told.map(\.opcode) == [leave, enter, motion, button])
        #expect(told.dropFirst().first?.u32(4) == menu.wire)
        #expect(told.last?.u32(12) == 0)
    }

    /// Input that never happened opens nothing, and costs the client its menu
    /// alone.
    @Test func aMenuWithoutInputBehindItCloses() throws {
        let client = try Client(runtime)
        let window = try client.window()
        _ = try place(window, x: 100, y: 100)
        let positioner = client.object()
        var request = WireBuilder()
        request.message(object: client.shell, opcode: 1) { $0.newId(positioner) }
        request.message(object: positioner, opcode: 1) {
            $0.int(100)
            $0.int(100)
        }
        request.message(object: positioner, opcode: 2) { for _ in 0..<4 { $0.int(1) } }
        let (surface, role, popup) = (client.object(), client.object(), client.object())
        request.message(object: client.compositor, opcode: 0) { $0.newId(surface) }
        request.message(object: client.shell, opcode: 2) {
            $0.newId(role)
            $0.object(surface)
        }
        request.message(object: role, opcode: 2) {
            $0.newId(popup)
            $0.object(window.role)
            $0.object(positioner)
        }
        request.message(object: popup, opcode: 1) {
            $0.object(client.seat)
            $0.uint(987_654)
        }
        client.send(request)
        #expect(WireMessage.first(client.events(), object: popup, opcode: 1) != nil, "popup_done")
        #expect(client.wire.serverClosedConnection() == false)
        #expect(runtime.seat.popupGrab == nil)
    }
}
