import NucleusCompositorServer
import NucleusCompositorWindowScene
import NucleusLayers
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import NucleusCompositorWaylandRuntime

/// A toplevel's title and application ID reach its window whenever the client
/// sets them, including before its first commit, which is when clients do.
@Suite(.serialized)
@MainActor
struct XdgToplevelNamingTests {
    @Test func aToplevelNamedBeforeItsFirstCommitKeepsItsNames() throws {
        let graph = WaylandTestGraph()
        let sink = InMemoryCommitSink()
        let runtime = try #require(
            graph.routerRuntime(author: WindowSceneAuthor(commitSinkFactory: { sink })))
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
        request.message(object: toplevelID, opcode: 2) { $0.string("Notes") }  // set_title
        // set_app_id
        request.message(object: toplevelID, opcode: 3) { $0.string("org.example.Notes") }
        request.message(object: surfaceID, opcode: 6) { _ in }  // commit
        client.send(request)
        client.pump()

        let surface = try #require(
            runtime.compositor.liveSurfaceIDs.lazy
                .compactMap { runtime.compositor.surface(id: $0) }
                .first { $0.protocolResource?.objectID == surfaceID })
        let window = try #require(
            graph.server.windows.windows.first { $0.surfaceObjectId == surface.objectId })
        #expect(window.title == "Notes")
        #expect(window.appId == "org.example.Notes")
    }
}
