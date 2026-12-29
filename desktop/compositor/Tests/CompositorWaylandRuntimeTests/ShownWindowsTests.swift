import CompositorDisplayPlanning
import CompositorServer
import CompositorServerTypes
import CompositorWindowManager
import CompositorWindowScene
import Layers
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import CompositorInput
@testable import CompositorWaylandRuntime

/// Input lands on what the display last showed, not where a window is going.
@MainActor
@Suite struct ShownWindowsTests {
    /// One output, one client with a pointer, and frames that show windows
    /// where the test puts them.
    @MainActor
    final class Stage {
        let graph = WaylandTestGraph()
        let runtime: WaylandRouterRuntime
        let client: WaylandTestClient
        let input: InputDispatch
        let pointer: UInt32 = 5
        private var nextObject: UInt32 = 6
        private var nextSubmission: UInt64 = 1

        init() throws {
            let sink = InMemoryCommitSink()
            runtime = try #require(
                graph.routerRuntime(author: WindowSceneAuthor(commitSinkFactory: { sink })))
            for (id, x) in [(UInt64(1), 0.0), (2, 640)] {
                var mode = WireDisplayMode()
                mode.pixelWidth = 640
                mode.pixelHeight = 480
                mode.refreshMhz = 60_000
                graph.server.applyDisplay(
                    OutputState(id: id, name: "Test \(id)", mode: mode, logicalX: x),
                    primary: id == 1)
            }
            input = InputDispatch(xkb: try #require(XkbKeyboard()), graph: runtime)
            graph.host.attach(input: input)
            runtime.hitTester.apply([1: 1, 2: 1])
            runtime.seat.updateCapabilities(pointer: true, keyboard: false, touch: false)
            client = try #require(WaylandTestClient(display: runtime.router.display))
            let globals = client.globals()
            var setup = WireBuilder()
            for (interface, id) in [("wl_compositor", UInt32(3)), ("wl_seat", 4)] {
                let global = try #require(globals.first { $0.interface == interface })
                setup.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                    $0.uint(global.name)
                    $0.string(interface)
                    $0.uint(global.version)
                    $0.newId(id)
                }
            }
            setup.request(object: 4, opcode: WlSeatRequestOpcode.getPointer) { $0.newId(5) }
            client.send(setup)
            client.pump()
            _ = client.drainEvents()
        }

        /// A window of 200 by 100 whose client takes input all over it.
        func map(at x: Double) throws -> Window {
            let wire = nextObject
            nextObject += 2
            var request = WireBuilder()
            request.message(object: 3, opcode: 0) { $0.newId(wire) }
            request.message(object: 3, opcode: 1) { $0.newId(wire + 1) }
            request.message(object: wire + 1, opcode: 1) {
                $0.int(0)
                $0.int(0)
                $0.int(1_000)
                $0.int(1_000)
            }
            request.message(object: wire, opcode: 5) { $0.object(wire + 1) }
            request.message(object: wire, opcode: 6) { _ in }
            client.send(request)
            client.pump()
            let surface: WlSurface = try #require(
                runtime.compositor.liveSurfaceIDs.lazy
                    .compactMap { self.runtime.compositor.surface(id: $0) }
                    .first { $0.protocolResource?.objectID == wire })
            let id = graph.windowManager.xdgCreated(
                xdgToplevelID: XdgToplevelID(UInt64(surface.objectId)))
            let window = try #require(graph.server.window(id: id))
            window.surfaceObjectId = surface.objectId
            window.setFrame(WindowRect(x: x, y: 0, width: 200, height: 100))
            window.mapped = true
            return window
        }

        /// A frame that shows `windows`, front to back, each from its left edge
        /// at a scale.
        func submit(_ windows: [(Window, x: Double, scale: Double)], on output: UInt64 = 1)
            -> DisplaySubmissionID
        {
            let key = DisplaySubmissionID(
                outputID: output, outputGeneration: 1, serial: nextSubmission)
            nextSubmission += 1
            runtime.hitTester.shown.submit(
                windows.map { window, x, scale in
                    var shown = ShownWindow(
                        modelOf: window,
                        popups: runtime.compositor.popups(over: window.surfaceObjectId))
                    shown.place.frame.x = x
                    shown.place.scale = GeometryPoint(x: scale, y: scale)
                    return shown
                }, as: key)
            return key
        }

        func present(_ key: DisplaySubmissionID) {
            if runtime.hitTester.shown.present(key) { input.shownWindowsChanged() }
        }

        func hit(_ x: Double) -> HitResult { runtime.hitTester.hitTest(sx: x, sy: 50) }

        func move(to x: Double, _ y: Double = 50) {
            input.cursorX = x
            input.cursorY = y
            input.processCursorMotion(WireEventRecord(kind: .mouseMoved, x: x, y: y))
        }

        /// The left button goes down or up.
        func press(_ down: Bool) {
            input.handleMouseButton(
                WireEventRecord(kind: down ? .leftMouseDown : .leftMouseUp, data0: 0x110))
        }

        /// What the client's pointer has had since the last call, but frames.
        func pointerMessages() -> [WireMessage] {
            runtime.router.flushClients()
            client.pump()
            return client.drainEvents().filter { $0.objectId == pointer && $0.opcode != 5 }
        }

        func pointerEvents() -> [UInt16] { pointerMessages().map(\.opcode) }
    }

    @Test func aMovingWindowTakesInputWhereItIsSeen() throws {
        let stage = try Stage()
        let window = try stage.map(at: 0)
        #expect(stage.hit(50).windowId == window.id, "the model stands before the first frame")
        stage.present(stage.submit([(window, 0, 1)]))

        // It is going to 400. The next frame is composed at 100 but not shown.
        window.setFrame(WindowRect(x: 400, y: 0, width: 200, height: 100))
        let next = stage.submit([(window, 100, 1)])
        #expect(stage.hit(50).windowId == window.id)
        #expect(stage.hit(250).windowId == 0)
        stage.present(next)
        #expect(stage.hit(50).windowId == 0)
        #expect(stage.hit(250).localX == 150)
        #expect(stage.hit(450).windowId == 0, "where it is going")

        // It turns back, and a frame that never reached the screen moves nothing.
        window.setFrame(WindowRect(x: 0, y: 0, width: 200, height: 100))
        let lost = stage.submit([(window, 60, 1)])
        #expect(stage.hit(250).windowId == window.id)
        stage.runtime.hitTester.shown.discard(lost)
        stage.present(lost)
        #expect(stage.hit(250).windowId == window.id)
        stage.present(stage.submit([(window, 0, 1)]))
        #expect(stage.hit(250).windowId == 0)
        #expect(stage.hit(50).localX == 50)
    }

    @Test func aStretchedWindowMapsPointsToItsContent() throws {
        let stage = try Stage()
        let window = try stage.map(at: 0)
        stage.present(stage.submit([(window, 100, 0.5)]))
        #expect(stage.hit(150).localX == 100)
        #expect(stage.hit(250).windowId == 0)

        // Drawn 100 wide on the way to 200, with the content of 200 in it.
        let key = DisplaySubmissionID(outputID: 1, outputGeneration: 1, serial: 90)
        var shown = ShownWindow(modelOf: window, popups: [])
        let insets = window.chromeInsets
        shown.place.frame.width = 100
        stage.runtime.hitTester.shown.submit([shown], as: key)
        stage.present(key)
        let share = (50 - insets.left) / (100 - insets.left - insets.right)
        #expect(stage.hit(50).localX == share * (200 - insets.left - insets.right))
    }

    /// A client that draws its own shadow has its window start past the
    /// shadow's margins in its surface.
    @Test func aSurfaceWithMarginsHasThePointWhereItShows() throws {
        let stage = try Stage()
        let window = try stage.map(at: 100)
        window.contentOffsetInSlot = WindowContentOffset(x: -10, y: -12)
        stage.present(stage.submit([(window, 100, 1)]))
        let insets = window.chromeInsets
        let hit = stage.hit(150)
        #expect(hit.localX == 50 - insets.left + 10)
        #expect(hit.localY == 50 - insets.top + 12)

        // Halfway to its place, twice as small.
        stage.present(stage.submit([(window, 100, 0.5)]))
        #expect(stage.hit(150).localX == 100 - insets.left + 10)

        // Off the window, for a press held on it.
        let surface = UInt64(window.surfaceObjectId)
        let outside = try #require(stage.runtime.hitTester.position(sx: 90, sy: 50, in: surface))
        #expect(outside.x == -20 - insets.left + 10)
    }

    @Test func aWindowThatMayNotTakeInputGetsNoneWhereItStillShows() throws {
        let stage = try Stage()
        let front = try stage.map(at: 0)
        let back = try stage.map(at: 0)
        stage.present(stage.submit([(front, 0, 1), (back, 0, 1)]))
        #expect(stage.hit(50).windowId == front.id, "the frame's order, not the model's")
        front.minimized = true
        #expect(stage.hit(50).windowId == back.id)
        back.mapped = false
        #expect(stage.hit(50).windowId == 0)
    }

    @Test func eachDisplayAnswersForItself() throws {
        let stage = try Stage()
        let window = try stage.map(at: 540)
        stage.present(stage.submit([(window, 540, 1)], on: 1))
        stage.present(stage.submit([(window, 500, 1)], on: 2))
        #expect(stage.hit(600).localX == 60)
        #expect(stage.hit(660).localX == 160)
        // The second display was bound again and has shown nothing since.
        stage.runtime.hitTester.apply([1: 1, 2: 2])
        #expect(stage.hit(600).localX == 60)
        #expect(stage.hit(660).localX == 120)
    }

    @Test func aRestingPointerFollowsWhatMovesUnderIt() throws {
        let stage = try Stage()
        let window = try stage.map(at: 300)
        stage.present(stage.submit([(window, 300, 1)]))
        stage.input.cursorX = 100
        stage.input.cursorY = 50
        stage.input.retargetPointer()
        #expect(stage.pointerEvents().isEmpty)
        let (enter, leave, motion): (UInt16, UInt16, UInt16) = (0, 1, 2)
        stage.present(stage.submit([(window, 50, 1)]))
        #expect(stage.pointerEvents().first == enter)
        stage.present(stage.submit([(window, 40, 1)]))
        #expect(stage.pointerEvents() == [motion])
        stage.present(stage.submit([(window, 40, 1)]))
        #expect(stage.pointerEvents().isEmpty)
        stage.present(stage.submit([(window, 300, 1)]))
        #expect(stage.pointerEvents() == [leave])
    }

    /// A window dragged across, as a selection is, has the pointer to the end
    /// of the press. What the pointer is over has it afterwards.
    @Test func aPressHoldsThePointerUntilItsRelease() throws {
        let stage = try Stage()
        let left = try stage.map(at: 0)
        let right = try stage.map(at: 200)
        stage.present(stage.submit([(right, 200, 1), (left, 0, 1)]))
        let (enter, leave, motion, button): (UInt16, UInt16, UInt16, UInt16) = (0, 1, 2, 3)
        stage.move(to: 50)
        _ = stage.pointerEvents()

        stage.press(true)
        #expect(stage.pointerEvents() == [button])
        stage.move(to: 300)
        let moved = stage.pointerMessages()
        #expect(moved.map(\.opcode) == [motion])
        #expect(moved.first?.i32(4) == Int32((300 - left.chromeInsets.left) * 256))
        stage.press(false)
        #expect(stage.pointerEvents() == [button, leave, enter])

        // A press on nothing gives the pointer to nothing it crosses.
        stage.move(to: 500)
        #expect(stage.pointerEvents() == [leave])
        stage.press(true)
        stage.move(to: 300)
        #expect(stage.pointerEvents().isEmpty)
        stage.press(false)
        #expect(stage.pointerEvents() == [enter])
    }

    /// The cursors asked for by name, in order.
    @MainActor
    private final class CursorPolicy: CompositorPolicy {
        var names: [String] = []

        func cursorApplyDefault() { names.append("default") }
        func cursorApplyNamed(_ name: String) { names.append(name) }
        func cursorDisplaysChanged() {}
        func gestureOutputWillRemove(_: DisplayID) {}
        func dispatchKeybind(keycode _: UInt32, modifiers _: UInt64, pressed _: Bool)
            -> KeybindOutcome
        { KeybindOutcome(kind: .pass, action: 0, value: 0) }
        func dispatchGesture(_: NormalizedGestureEvent, target _: GesturePolicyTarget?)
            -> GesturePolicyOutcome
        { .client }
        func cancelActiveGesture() {}
        func acceptedShellAction(action _: UInt8, configurationIndex _: UInt32, value _: UInt32) {}
        func showWindowMenu(
            windowID _: UInt64, x _: Double, y _: Double, capabilities _: UInt32
        ) {}
    }

    /// A client's cursor holds while the pointer is over it, and goes with
    /// the window it was chosen over.
    @Test func aClientsCursorGoesWithItsWindow() throws {
        let stage = try Stage()
        let policy = CursorPolicy()
        stage.graph.server.policy = policy
        let window = try stage.map(at: 0)
        stage.present(stage.submit([(window, 0, 1)]))
        stage.input.cursorX = 50
        stage.input.cursorY = 50
        stage.input.retargetPointer()
        let client = try #require(
            stage.runtime.compositor.surface(id: window.surfaceObjectId)?.protocolResource?
                .clientID)
        #expect(stage.runtime.windowDriver.applyCursorShape(.grabbing, for: client))
        stage.input.retargetPointer()
        #expect(policy.names.last == "grabbing", "the pointer is still over its client")
        window.mapped = false
        stage.input.retargetPointer()
        #expect(policy.names.last == "default")
    }

    /// A press on a titlebar takes hold of the window; the hand goes with it.
    @Test func theHandGoesWhenAMoveEnds() throws {
        let stage = try Stage()
        let policy = CursorPolicy()
        stage.graph.server.policy = policy
        let window = try stage.map(at: 0)
        stage.present(stage.submit([(window, 0, 1)]))
        stage.input.cursorX = 300
        stage.input.cursorY = 50
        stage.input.retargetPointer()
        stage.input.applyNamedCursor("grabbing")
        stage.input.finishInteractiveGrab(timeMsec: 1)
        #expect(policy.names.last == "default")
    }
}
