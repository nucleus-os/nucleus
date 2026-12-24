import CompositorServer
import CompositorServerTypes
import CompositorWindowScene
import Layers
import RenderModel
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import CompositorInput
@testable import CompositorWaylandRuntime

/// A window that asks for the pointer has it while it is the window in use,
/// and no longer.
@MainActor
@Suite struct PointerConstraintTests {
    typealias Client = MenuTests.Client
    typealias Mapped = MenuTests.Mapped

    private let graph = WaylandTestGraph()
    private let runtime: WaylandRouterRuntime
    private let input: InputDispatch
    private let client: Client
    private let window: Mapped
    private let constraints: UInt32
    private let relative: UInt32

    private let lock: UInt16 = 1
    private let confine: UInt16 = 2
    private let oneshot: UInt32 = 1
    private let persistent: UInt32 = 2

    /// A window whose content is 300 by 200 at 100, 100, with the keyboard, and
    /// the pointer at 150, 150.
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

        client = try Client(runtime)
        constraints = client.object()
        let relatives = client.object()
        relative = client.object()
        var request = WireBuilder()
        for (interface, id) in [
            ("zwp_pointer_constraints_v1", constraints),
            ("zwp_relative_pointer_manager_v1", relatives),
        ] {
            let global = try #require(client.globals.first { $0.interface == interface })
            request.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                $0.uint(global.name)
                $0.string(interface)
                $0.uint(1)
                $0.newId(id)
            }
        }
        request.message(object: relatives, opcode: 1) { [relative, client] in
            $0.newId(relative)
            $0.object(client.pointer)
        }
        client.send(request)
        window = try client.window()
        try place(window, x: 100, y: 100)
        runtime.seatDriver.setKeyboardFocus(toSurfaceId: window.surface.objectId)
        move(to: 150, 150)
        _ = client.events()
    }

    private func place(_ window: Mapped, x: Double, y: Double) throws {
        let model = try #require(
            graph.server.windows.window(bySurfaceObjectId: window.surface.objectId))
        let insets = model.chromeInsets
        model.setFrame(
            WindowRect(
                x: x - insets.left, y: y - insets.top, width: 300 + insets.left + insets.right,
                height: 200 + insets.top + insets.bottom))
    }

    /// The mouse moves the pointer toward a point of the desktop.
    private func move(to x: Double, _ y: Double) {
        let (dx, dy) = (x - input.cursorX, y - input.cursorY)
        _ = input.dispatch(
            WireEventRecord(
                kind: .mouseMoved, x: x, y: y, data0: dx.bitPattern, data1: dy.bitPattern,
                data2: dx.bitPattern, data3: dy.bitPattern),
            location: .annotatedSession)
    }

    private func constrain(
        _ kind: UInt16, _ window: Mapped, region: UInt32 = 0, lifetime: UInt32
    ) -> UInt32 {
        let made = client.object()
        var request = WireBuilder()
        request.message(object: constraints, opcode: kind) {
            $0.newId(made)
            $0.object(window.wire)
            $0.object(client.pointer)
            $0.object(region)
            $0.uint(lifetime)
        }
        client.send(request)
        return made
    }

    private func region(_ rectangles: [[Int32]]) -> UInt32 {
        let region = client.object()
        var request = WireBuilder()
        request.message(object: client.compositor, opcode: 1) { $0.newId(region) }
        for rectangle in rectangles {
            request.message(object: region, opcode: 1) {
                for value in rectangle { $0.int(value) }
            }
        }
        client.send(request)
        return region
    }

    /// What a constraint said: 0 as it begins and 1 as it ends.
    private func said(_ constraint: UInt32) -> [UInt16] {
        client.events().filter { $0.objectId == constraint }.map(\.opcode)
    }

    private var pointer: [Double] { [input.cursorX, input.cursorY] }

    /// A game asks for the pointer with the pointer in its window already.
    @Test func aLockBeginsAtOnceAndMotionIsRelativeAlone() {
        let held = constrain(lock, window, lifetime: persistent)
        #expect(said(held) == [0])
        for _ in 0..<40 { move(to: input.cursorX + 50, input.cursorY) }
        #expect(pointer == [150, 150])
        let events = client.events()
        #expect(!events.contains { $0.objectId == client.pointer && $0.opcode == 2 })
        let moved = events.filter { $0.objectId == relative && $0.opcode == 0 }
        #expect(moved.count == 40)
        #expect(moved.allSatisfy { $0.i32(8) == 50 * 256 && $0.i32(12) == 0 })
    }

    @Test func changingWindowsFreesThePointerUntilTheWindowIsBack() throws {
        let other = try client.window()
        try place(other, x: 700, y: 100)
        // A window that opens has the keyboard.
        runtime.seatDriver.setKeyboardFocus(toSurfaceId: window.surface.objectId)
        let held = constrain(lock, window, lifetime: persistent)
        #expect(said(held) == [0])
        runtime.seatDriver.setKeyboardFocus(toSurfaceId: other.surface.objectId)
        #expect(said(held) == [1])
        move(to: 160, 160)
        #expect(pointer == [160, 160])
        runtime.seatDriver.setKeyboardFocus(toSurfaceId: window.surface.objectId)
        #expect(said(held) == [0])
        move(to: 170, 170)
        #expect(pointer == [160, 160])
    }

    @Test func aOneshotLockIsNotTakenUpAgain() throws {
        let held = constrain(lock, window, lifetime: oneshot)
        runtime.seatDriver.setKeyboardFocus(toSurfaceId: 0)
        runtime.seatDriver.setKeyboardFocus(toSurfaceId: window.surface.objectId)
        #expect(said(held) == [0, 1])
        move(to: 170, 170)
        #expect(pointer == [170, 170])
    }

    /// The pointer appears where the application drew its own.
    @Test func anEndedLockLeavesThePointerWhereItsClientSays() {
        let held = constrain(lock, window, lifetime: persistent)
        var request = WireBuilder()
        request.message(object: held, opcode: 1) {
            $0.int(200 * 256)
            $0.int(80 * 256)
        }
        request.message(object: held, opcode: 0) { _ in }
        // Said without a commit, it does not count.
        client.send(request)
        #expect(pointer == [150, 150])

        let again = constrain(lock, window, lifetime: persistent)
        request = WireBuilder()
        request.message(object: again, opcode: 1) {
            $0.int(200 * 256)
            $0.int(80 * 256)
        }
        request.message(object: window.wire, opcode: 6) { _ in }
        request.message(object: again, opcode: 0) { _ in }
        client.send(request)
        #expect(pointer == [300, 180])
        #expect(graph.server.events.cursorX == 300)
        move(to: 310, 190)
        #expect(pointer == [310, 190])
    }

    @Test func confinementKeepsThePointerInItsRegion() {
        let area = region([[20, 20, 100, 100]])
        let held = constrain(confine, window, region: area, lifetime: persistent)
        #expect(said(held) == [0])
        move(to: 900, 160)
        #expect(pointer == [220 - 1.0 / 256, 160])
        move(to: 0, 0)
        #expect(pointer == [120, 120])
        #expect(client.events().contains { $0.objectId == client.pointer && $0.opcode == 2 })

        var request = WireBuilder()
        let wider = region([[0, 0, 300, 200]])
        request.message(object: held, opcode: 1) { $0.object(wider) }
        client.send(request)
        move(to: 0, 0)
        #expect(pointer == [120, 120])
        request = WireBuilder()
        request.message(object: window.wire, opcode: 6) { _ in }
        client.send(request)
        move(to: 0, 0)
        #expect(pointer == [100, 100])
    }

    /// A window's resize edges lie over its content. The pointer held there is
    /// still its client's, and once let go is the edge's.
    @Test func aHeldPointerIsItsClientsOverTheWindowsEdges() {
        let held = constrain(confine, window, lifetime: persistent)
        move(to: 900, 160)
        #expect(pointer == [400 - 1.0 / 256, 160])
        for kind in [WireEventKind.leftMouseDown, .leftMouseUp] {
            input.handleMouseButton(WireEventRecord(kind: kind, data0: 0x110))
        }
        move(to: 390, 160)
        move(to: 900, 160)
        var events = client.events()
        #expect(events.filter { $0.objectId == held }.map(\.opcode) == [0])
        #expect(events.filter { $0.objectId == client.pointer && $0.opcode == 3 }.count == 2)
        #expect(!events.contains { $0.objectId == client.pointer && $0.opcode == 1 })

        var request = WireBuilder()
        request.message(object: held, opcode: 0) { _ in }
        client.send(request)
        events = client.events()
        #expect(events.contains { $0.objectId == client.pointer && $0.opcode == 1 })
    }

    @Test func aConstraintBeginsOnceThePointerIsInItsRegion() {
        let area = region([[200, 100, 50, 50]])
        let held = constrain(confine, window, region: area, lifetime: persistent)
        #expect(said(held).isEmpty)
        move(to: 310, 210)
        #expect(said(held) == [0])
        move(to: 150, 150)
        #expect(pointer == [300, 200])
    }

    /// The pointer goes round a corner of its region, and not across a gap.
    @Test func thePointerStaysInThePartOfARegionItIsIn() throws {
        let region = Region(rectangles: [
            RegionRect(x: 0, y: 0, width: 10, height: 100),
            RegionRect(x: 10, y: 90, width: 90, height: 10),
            RegionRect(x: 200, y: 0, width: 100, height: 100),
        ])
        let round = try #require(region.nearest(to: (x: 60, y: 95), from: (x: 5, y: 5)))
        #expect(round == (x: 60, y: 95))
        let gap = try #require(region.nearest(to: (x: 250, y: 95), from: (x: 5, y: 5)))
        #expect(gap == (x: 100 - 1.0 / 256, y: 95))
        let outside = try #require(region.nearest(to: (x: 190, y: 50), from: (x: 150, y: 50)))
        #expect(outside == (x: 200, y: 50))
        #expect(Region().nearest(to: (x: 0, y: 0), from: (x: 0, y: 0)) == nil)
    }
}
