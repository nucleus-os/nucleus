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

    private func finger(_ kind: WireEventKind, x: Double = 0, id: UInt64 = 0) {
        var event = WireEventRecord(kind: kind, data0: id)
        event.x = x
        event.y = 250
        _ = input.dispatch(event, location: .annotatedSession)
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
