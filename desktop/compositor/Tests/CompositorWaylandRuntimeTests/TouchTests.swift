import CompositorServer
import CompositorServerTypes
import CompositorWindowScene
import Layers
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import CompositorInput
@testable import CompositorWaylandRuntime

/// What fingers on a touchscreen do to windows.
@MainActor
@Suite struct TouchTests {
    private let graph = WaylandTestGraph()
    private let runtime: WaylandRouterRuntime
    private let input: InputDispatch
    private let client: MenuTests.Client
    private let touch: UInt32

    // Events of wl_touch.
    private let down: UInt16 = 0
    private let up: UInt16 = 1
    private let frame: UInt16 = 3

    init() throws {
        let sink = InMemoryCommitSink()
        runtime = try #require(
            graph.routerRuntime(author: WindowSceneAuthor(commitSinkFactory: { sink })))
        for (id, name, x) in [(UInt64(1), "HDMI-A-1", 0.0), (2, "eDP-1", 1280)] {
            graph.server.applyDisplay(
                testOutput(id: id, x: x, pixelWidth: 1280, pixelHeight: 960, name: name),
                primary: id == 1)
        }
        input = InputDispatch(xkb: try #require(XkbKeyboard()), graph: runtime)
        graph.host.attach(input: input)
        runtime.seat.updateCapabilities(pointer: true, keyboard: true, touch: true)
        client = try MenuTests.Client(runtime)
        touch = client.object()
        var request = WireBuilder()
        request.request(object: client.seat, opcode: WlSeatRequestOpcode.getTouch) { [touch] in
            $0.newId(touch)
        }
        client.send(request)
    }

    private func window(atX x: Double) throws -> (mapped: MenuTests.Mapped, model: Window) {
        let mapped = try client.window()
        let id = runtime.windowDriver.windowId(forSurfaceId: mapped.surface.objectId)
        let model = try #require(graph.server.window(id: id))
        model.setFrame(WindowRect(x: x, y: 100, width: 300, height: 200))
        return (mapped, model)
    }

    private func finger(_ kind: WireEventKind, x: Double = 0, y: Double = 250, id: UInt64 = 0) {
        var event = WireEventRecord(kind: kind, data0: id)
        event.x = x
        event.y = y
        _ = input.dispatch(event, location: .annotatedSession)
    }

    private func mouse(to x: Double, _ y: Double) {
        input.cursorX = x
        input.cursorY = y
        input.processCursorMotion(WireEventRecord(kind: .mouseMoved))
    }

    /// Asks for a drag of `window`, quoting the press `serial`.
    private func requestMove(of window: MenuTests.Mapped, serial: UInt32) {
        var request = WireBuilder()
        request.request(object: window.object, opcode: XdgToplevelRequestOpcode.move) {
            $0.object(client.seat)
            $0.uint(serial)
        }
        client.send(request)
    }

    // MARK: - A pen

    private static let tablet = TabletDeviceID(rawValue: 500)
    private static let pen = TabletToolDescriptor(
        id: TabletToolID(rawValue: 700), kind: .pen, serial: 1, hardwareID: 1,
        capabilities: [.pressure])

    /// Tells the client of pens, and returns its tablet seat.
    private func offerPens() throws -> UInt32 {
        let (manager, tabletSeat) = (client.object(), client.object())
        let global = try #require(
            client.globals.first { $0.interface == "zwp_tablet_manager_v2" })
        var request = WireBuilder()
        request.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
            $0.uint(global.name)
            $0.string(global.interface)
            $0.uint(global.version)
            $0.newId(manager)
        }
        request.request(object: manager, opcode: ZwpTabletManagerV2RequestOpcode.getTabletSeat) {
            $0.newId(tabletSeat)
            $0.object(client.seat)
        }
        client.send(request)
        input.addTablet(
            TabletDeviceDescriptor(
                id: Self.tablet, groupID: 900, name: "Test tablet", vendorID: 1, productID: 1,
                path: "/dev/input/event-test"))
        return tabletSeat
    }

    private func penNears(_ x: Double, _ y: Double) {
        input.handle(
            .proximityIn(
                deviceID: Self.tablet, tool: Self.pen, timestampNs: 0,
                axes: TabletAxes(x: x, y: y)))
    }

    private func penMoves(_ x: Double, _ y: Double) {
        input.handle(
            .axes(
                deviceID: Self.tablet, toolID: Self.pen.id, timestampNs: 0,
                axes: TabletAxes(x: x, y: y)))
    }

    private func penTip(down: Bool, _ x: Double, _ y: Double) {
        input.handle(
            .tip(
                deviceID: Self.tablet, toolID: Self.pen.id, timestampNs: 0, down: down,
                axes: TabletAxes(x: x, y: y)))
    }

    /// The pen's events by their meaning, without the frames that end them.
    private func penHeard(_ events: [WireMessage], tool: UInt32) -> [ZwpTabletToolV2EventOpcode] {
        events.filter { $0.objectId == tool }.compactMap {
            ZwpTabletToolV2EventOpcode(rawValue: $0.opcode)
        }.filter { $0 != .frame }
    }

    private func heard() -> [UInt16] {
        client.events().filter { $0.objectId == touch }.map(\.opcode)
    }

    /// A client acts on touches at their frame, so the last finger's lift needs
    /// one as much as its touch does.
    @Test func everyTouchEndsInAFrame() throws {
        _ = try window(atX: 100)
        _ = heard()
        finger(.touchDown, x: 200)
        finger(.touchFrame)
        #expect(heard() == [down, frame])
        finger(.touchUp)
        finger(.touchFrame)
        #expect(heard() == [up, frame])
        finger(.touchFrame)
        #expect(heard().isEmpty)
    }

    @Test func aTouchedWindowComesForwardWithTheKeyboard() throws {
        let back = try window(atX: 100)
        let front = try window(atX: 500)
        runtime.seatDriver.setKeyboardFocus(toSurfaceId: front.mapped.surface.objectId)
        #expect(graph.server.windows.focusedWindow?.id == front.model.id)
        finger(.touchDown, x: 200)
        #expect(graph.server.windows.focusedWindow?.id == back.model.id)
        #expect(graph.server.seatFocus.keyboardSurfaceID == UInt64(back.mapped.surface.objectId))
    }

    /// A finger holds a titlebar as the mouse does. The mouse meanwhile moves
    /// nothing, and the client hears of no touch.
    @Test func aFingerDragsATitlebar() throws {
        let window = try window(atX: 100)
        _ = heard()
        mouse(to: 900, 700)
        finger(.touchDown, x: 250, y: 114)
        mouse(to: 950, 750)
        finger(.touchMotion, x: 290, y: 174)
        #expect(window.model.frame.x == 140 && window.model.frame.y == 160)
        mouse(to: 900, 700)
        #expect(window.model.frame.x == 140 && window.model.frame.y == 160)
        finger(.touchUp)
        finger(.touchMotion, x: 500, y: 500)
        #expect(window.model.frame.x == 140 && window.model.frame.y == 160)
        #expect(input.contact == nil && !input.windowManager.interactiveGrabActive())
        #expect(heard().isEmpty)
    }

    /// A click on the titlebar of a maximized or tiled window leaves it where it
    /// is. A drag gives it back the size it had, held as far along its titlebar,
    /// and it goes where the drag is by the time its client drew that size.
    @Test(arguments: [false, true])
    func aDragTakesAWindowOffItsLayout(tiled: Bool) throws {
        let window = try window(atX: 100)
        let model = window.model
        if tiled {
            model.tileEdges.left = true
            model.untiledRect = model.frame
        } else {
            model.requestedMaximized = true
            model.restoreRect = model.frame
        }
        let layout = WindowRect(x: 0, y: 0, width: 1200, height: 900)
        model.setFrame(layout)
        let transactions = runtime.model.transactions
        _ = client.events()

        finger(.touchDown, x: 900, y: 14)
        finger(.touchMotion, x: 902, y: 14)
        finger(.touchUp)
        #expect(model.frame == layout && transactions.target(of: model.id) == nil)
        #expect(model.requestedMaximized == !tiled)

        // Too far from the first press to be one double click.
        input.lastTitlebarPress = nil
        finger(.touchDown, x: 900, y: 14)
        finger(.touchMotion, x: 920, y: 54)
        #expect(!model.requestedMaximized && model.tileEdges == TileEdges())
        // Three quarters along the titlebar, 14 below its top, at the size it
        // still has and at the one it gets.
        #expect(model.frame == WindowRect(x: 20, y: 40, width: 1200, height: 900))
        #expect(
            transactions.target(of: model.id)
                == WindowRect(x: 695, y: 40, width: 300, height: 200))
        let configure = try #require(
            client.events().last { $0.objectId == window.mapped.object && $0.opcode == 0 })
        #expect(configure.i32(0) == 300)
        finger(.touchMotion, x: 930, y: 64)
        #expect(model.frame == WindowRect(x: 30, y: 50, width: 1200, height: 900))
        #expect(
            transactions.target(of: model.id)
                == WindowRect(x: 705, y: 50, width: 300, height: 200))
        finger(.touchUp)
        #expect(!input.windowManager.interactiveGrabActive())
    }

    /// The window's client is asked for the size the finger drags its edge to.
    @Test func aFingerDragsAnEdge() throws {
        let window = try window(atX: 100)
        _ = client.events()
        finger(.touchDown, x: 397, y: 200)
        finger(.touchMotion, x: 447, y: 200)
        let configures = client.events().filter {
            $0.objectId == window.mapped.object && $0.opcode == 0
        }
        #expect(configures.last?.i32(0) == 350)
        finger(.touchUp)
        #expect(input.contact == nil)
    }

    /// A button acts when the finger that pressed it lifts off it, and not
    /// when it slid away or the touch was cancelled.
    @Test func aFingerPressesATitlebarButton() throws {
        let window = try window(atX: 100)
        let minimize = 140.0
        finger(.touchDown, x: minimize, y: 114)
        #expect(!window.model.minimized && input.chromeButtonVisual?.pressed == 2)
        finger(.touchMotion, x: 300, y: 250)
        #expect(input.chromeButtonVisual == nil)
        finger(.touchUp)
        #expect(!window.model.minimized)

        finger(.touchDown, x: minimize, y: 114)
        finger(.touchCancel)
        #expect(!window.model.minimized && input.contact == nil)

        finger(.touchDown, x: minimize, y: 114)
        finger(.touchUp)
        #expect(window.model.minimized)
        #expect(input.chromeButtonVisual == nil)
    }

    /// A client that draws its own titlebar asks for the drag, and hears no
    /// more of the finger that makes it.
    @Test func aClientHandsItsFingerOver() throws {
        let window = try window(atX: 100)
        _ = client.events()
        finger(.touchDown, x: 200)
        finger(.touchFrame)
        let press = try #require(
            client.events().first { $0.objectId == touch && $0.opcode == down })
        requestMove(of: window.mapped, serial: press.u32(0))
        #expect(input.contact?.holder == .finger(0))
        finger(.touchMotion, x: 230)
        #expect(window.model.frame.x == 130 && window.model.frame.y == 100)
        finger(.touchUp)
        finger(.touchFrame)
        #expect(!input.windowManager.interactiveGrabActive())
        let cancel: UInt16 = 4
        #expect(heard() == [cancel])
    }

    @Test func aPenDragsATitlebar() throws {
        let window = try window(atX: 100)
        _ = try offerPens()
        penNears(250, 114)
        penTip(down: true, 250, 114)
        penMoves(290, 174)
        #expect(window.model.frame.x == 140 && window.model.frame.y == 160)
        penTip(down: false, 290, 174)
        penMoves(500, 500)
        #expect(window.model.frame.x == 140 && window.model.frame.y == 160)
        #expect(input.contact == nil)
    }

    /// A client's request quotes the tip's press, as it does a button's.
    @Test func aClientHandsItsPenOver() throws {
        let window = try window(atX: 100)
        let tabletSeat = try offerPens()
        penNears(200, 250)
        penTip(down: true, 200, 250)
        var events = client.events()
        let tool = try #require(WireMessage.first(events, object: tabletSeat, opcode: 1)).u32(0)
        let press = try #require(
            WireMessage.first(
                events, object: tool, opcode: ZwpTabletToolV2EventOpcode.down.rawValue))
        requestMove(of: window.mapped, serial: press.u32(0))
        #expect(input.contact?.holder == .pen(Self.pen.id))
        penMoves(230, 250)
        #expect(window.model.frame.x == 130)
        penTip(down: false, 230, 250)
        #expect(input.contact == nil)
        events = client.events()
        #expect(penHeard(events, tool: tool) == [.up, .proximityOut])
    }

    /// A client learns of a pen that comes near over the desktop, so it knows
    /// it once it moves over the client's window.
    @Test func aPenComesToAWindowFromTheDesktop() throws {
        _ = try window(atX: 100)
        let tabletSeat = try offerPens()
        penNears(900, 700)
        penMoves(200, 250)
        let events = client.events()
        let tool = try #require(WireMessage.first(events, object: tabletSeat, opcode: 1)).u32(0)
        #expect(penHeard(events, tool: tool).contains(.proximityIn))
    }

    /// The surface a stroke begins on has all of it, wherever it goes.
    @Test func aStrokeBelongsToTheSurfaceItBeganOn() throws {
        _ = try window(atX: 100)
        _ = try window(atX: 500)
        let tabletSeat = try offerPens()
        penNears(200, 250)
        penTip(down: true, 200, 250)
        var events = client.events()
        let tool = try #require(WireMessage.first(events, object: tabletSeat, opcode: 1)).u32(0)
        for x in [450.0, 600] {
            penMoves(x, 250)
            events = client.events()
            #expect(penHeard(events, tool: tool) == [.motion])
            let motion = try #require(
                WireMessage.first(
                    events, object: tool, opcode: ZwpTabletToolV2EventOpcode.motion.rawValue))
            #expect(motion.i32(0) == Int32((x - 100) * 256))
        }
        penTip(down: false, 600, 250)
        penMoves(601, 250)
        events = client.events()
        #expect(
            penHeard(events, tool: tool)
                == [.motion, .up, .proximityOut, .proximityIn, .motion])
    }

    /// The configuration places touches, then the device, then the first
    /// display. A display that is not there places none.
    @Test func touchesLandOnTheDisplayTheirScreenCovers() {
        #expect(input.touchSpace(output: nil)?.x == 0)
        #expect(input.touchSpace(output: "eDP-1")?.x == 1280)
        input.touchOutput = "HDMI-A-1"
        #expect(input.touchSpace(output: "eDP-1")?.x == 0)
        input.touchOutput = "DP-9"
        #expect(input.touchSpace(output: "eDP-1")?.x == 1280)
        #expect(input.touchSpace(output: nil)?.x == 0)
    }
}
