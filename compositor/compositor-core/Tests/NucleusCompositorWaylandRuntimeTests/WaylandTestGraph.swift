import NucleusCompositorServer
import NucleusCompositorWindowManager
import NucleusCompositorWindowScene
import WaylandServer
import WaylandServerDispatch

@testable import NucleusCompositorWaylandRuntime

/// The server-side graph a Wayland runtime test drives.
///
/// Protocol objects a test builds alone share `model`; `routerRuntime(author:)`
/// builds the whole router graph over it under a composition root this graph
/// owns, as production's Wayland runtime does. The graph destroys every
/// display's clients in its own deinit, while everything their resources'
/// destroy handlers reach is alive.
@MainActor
final class WaylandTestGraph {
    let server: NucleusCompositorServer
    let windowManager: WindowManager
    let model: RouterModel
    let display: WaylandDisplay
    /// The composition root `routerRuntime(author:)` built.
    private(set) var host: RouterHost!

    init() {
        let server = NucleusCompositorServer()
        let windowManager = WindowManager(server: server)
        self.server = server
        self.windowManager = windowManager
        self.model = RouterModel(server: server, windowManager: windowManager)
        self.display = WaylandDisplay()!
    }

    isolated deinit {
        host?.disconnectClients()
        display.destroyClients()
    }

    func compositor() -> WlCompositor {
        WlCompositor(scheduling: SurfaceScheduling(model))
    }

    func seat(display: WaylandDisplay) -> WlSeat {
        WlSeat(inputState: model, display: display)
    }

    func surface(
        compositor: WlCompositor,
        version: Int32 = 7,
        stableObjectId: UInt32 = 1
    ) -> WlSurface {
        WlSurface(
            compositor: compositor,
            pointerCursorSurface: model.pointerCursorSurface,
            version: version,
            stableObjectId: stableObjectId)
    }

    /// Builds the router graph under a composition root, as production's
    /// Wayland runtime does.
    func routerRuntime(author: WindowSceneAuthor) -> WaylandRouterRuntime? {
        host = RouterHost(model: model, author: author)
        return host?.runtime
    }
}
