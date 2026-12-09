package import NucleusCompositorServer
package import NucleusCompositorWaylandRuntime
import NucleusCompositorWindowManager
import NucleusCompositorWindowScene
import NucleusLayers

/// Owns the complete server-side graph used by cross-package Wayland wire
/// tests. Keeping this fixture alive keeps every unowned production edge valid;
/// the exposed runtime is the same graph production activation constructs.
@MainActor
package final class WaylandRouterTestFixture {
    private let server: NucleusCompositorServer
    private let windowManager: WindowManager
    /// The runtime as the render server drives it, outputs included.
    package let wayland: WaylandRuntime
    package let runtime: WaylandRouterRuntime
    /// The server holds its render service weakly; the fixture keeps it alive.
    private let renderService: (any CompositorRenderService)?

    /// - Parameter renderService: What the server renders through. Without
    ///   one it advertises no dma-buf main device, so only clients that
    ///   present without a GPU can attach.
    package init?(renderService: (any CompositorRenderService)? = nil) {
        let server = NucleusCompositorServer()
        server.renderService = renderService
        let windowManager = WindowManager(server: server)
        let wayland = WaylandRuntime(server: server, windowManager: windowManager)
        let sink = InMemoryCommitSink()
        wayland.activateRouter(author: WindowSceneAuthor(commitSinkFactory: { sink }))
        guard let runtime = wayland.routerRuntime else { return nil }

        self.server = server
        self.windowManager = windowManager
        self.wayland = wayland
        self.runtime = runtime
        self.renderService = renderService
    }
}
