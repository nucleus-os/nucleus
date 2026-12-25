import CompositorServer
import CompositorServerTypes
import CompositorWindowScene
import Layers
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import CompositorWaylandRuntime

/// A new toplevel is told the size to stay within before it first sizes
/// itself, so a window that sizes itself to its screen opens wholly on it.
@Suite(.serialized)
@MainActor
struct XdgToplevelBoundsTests {
    private let graph = WaylandTestGraph()

    @Test func aNewToplevelLearnsItsBoundsBeforeItsFirstConfigure() throws {
        // xdg_toplevel: configure is event 0, configure_bounds event 2.
        let events = try toldAtFirst()
        #expect(events.map(\.opcode) == [2, 0])
        let bounds = try #require(events.first { $0.opcode == 2 })
        let window = try #require(graph.server.windows.windows.first)
        let insets = window.chromeInsets
        #expect(Double(bounds.i32(0)) == 1600 - insets.left - insets.right)
        #expect(Double(bounds.i32(4)) == 900 - insets.top - insets.bottom)
    }

    /// A toplevel that asks to open maximized or fullscreen is told so once,
    /// in the answer to its first commit, and never opens at another size.
    @Test(arguments: [false, true])
    func aToplevelOpensInTheModeItAsksFor(fullscreen: Bool) throws {
        let state: UInt32 = fullscreen ? 2 : 1
        let configures = try toldAtFirst(asking: fullscreen ? .setFullscreen : .setMaximized)
            .filter { $0.opcode == 0 }
        #expect(configures.count == 1)
        let configure = try #require(configures.last)
        let window = try #require(graph.server.windows.windows.first)
        let top = fullscreen ? 0 : window.chromeInsets.top
        #expect(configure.i32(0) == 1600 && Double(configure.i32(4)) == 900 - top)
        let states = (0..<Int(configure.u32(8) / 4)).map { configure.u32(12 + $0 * 4) }
        #expect(states.contains(state))
    }

    /// What a new toplevel is told by its first commit, having made `request`
    /// before it.
    private func toldAtFirst(
        asking asked: XdgToplevelRequestOpcode? = nil
    ) throws -> [WireMessage] {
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
        if let asked {
            request.request(object: toplevelID, opcode: asked) {
                if asked == .setFullscreen { $0.object(0) }
            }
        }
        request.message(object: surfaceID, opcode: 6) { _ in }  // commit
        client.send(request)
        client.pump()
        return client.drainEvents().filter { $0.objectId == toplevelID }
    }
}
