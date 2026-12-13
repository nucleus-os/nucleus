import NucleusCompositorServer
import NucleusCompositorServerTypes
import NucleusCompositorWindowScene
import NucleusLayers
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import NucleusCompositorWaylandRuntime

/// A new toplevel is told the size to stay within before it first sizes
/// itself, so a window that sizes itself to its screen opens wholly on it.
@Suite(.serialized)
@MainActor
struct XdgToplevelBoundsTests {
    @Test func aNewToplevelLearnsItsBoundsBeforeItsFirstConfigure() throws {
        let graph = WaylandTestGraph()
        let sink = InMemoryCommitSink()
        let runtime = try #require(
            graph.routerRuntime(author: WindowSceneAuthor(commitSinkFactory: { sink })))
        var mode = WireDisplayMode()
        mode.pixelWidth = 1600
        mode.pixelHeight = 900
        mode.refreshMhz = 60_000
        graph.server.applyDisplay(OutputState(id: 7, name: "Test", mode: mode), primary: true)

        let client = try #require(WaylandTestClient(display: runtime.router.display))
        let globals = client.globals()
        let compositorID: UInt32 = 3
        let wmBaseID: UInt32 = 4
        let surfaceID: UInt32 = 5
        let xdgSurfaceID: UInt32 = 6
        let toplevelID: UInt32 = 7

        var request = WireBuilder()
        for (interface, id) in [("wl_compositor", compositorID), ("xdg_wm_base", wmBaseID)] {
            let global = try #require(globals.first { $0.interface == interface })
            request.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                $0.uint(global.name)
                $0.string(interface)
                $0.uint(global.version)
                $0.newId(id)
            }
        }
        request.message(object: compositorID, opcode: 0) { $0.newId(surfaceID) }
        request.message(object: wmBaseID, opcode: 2) {
            $0.newId(xdgSurfaceID)
            $0.object(surfaceID)
        }  // get_xdg_surface
        request.message(object: xdgSurfaceID, opcode: 1) { $0.newId(toplevelID) }  // get_toplevel
        request.message(object: surfaceID, opcode: 6) { _ in }  // commit
        client.send(request)
        client.pump()

        // xdg_toplevel: configure is event 0, configure_bounds event 2.
        let events = client.drainEvents().filter { $0.objectId == toplevelID }
        #expect(events.map(\.opcode) == [2, 0])
        let bounds = try #require(events.first { $0.opcode == 2 })
        let window = try #require(graph.server.windows.windows.first)
        let insets = window.chromeInsets
        #expect(Double(bounds.i32(0)) == 1600 - insets.left - insets.right)
        #expect(Double(bounds.i32(4)) == 900 - insets.top - insets.bottom)
    }
}
