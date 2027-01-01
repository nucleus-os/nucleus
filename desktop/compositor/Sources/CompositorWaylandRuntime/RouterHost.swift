internal import CompositorInput
// The compositor model the router graph drives, and the composition root that
// owns the graph and the subsystems built on it.
//
// Ownership runs one way. `RouterHost` owns the model, the router graph
// (`WaylandRouterRuntime`), and the input and Xwayland subsystems, which
// retain the graph they are built on. The graph's drivers retain the model and
// the siblings they are built from; a subsystem that comes up later reaches
// them only through the weak references the root attaches, which read nil once
// it is gone.

import Glibc
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowManager
internal import CompositorWindowScene
import BitmeadowDiagnostics
import WaylandServer

/// The compositor state every part of the router graph reads: the window
/// model, the window manager, and the router's own shared state. It retains
/// nothing that is built on it.
@MainActor
final class RouterModel: SeatInputState {
    let server: BitmeadowCompositorServer
    let windowManager: WindowManager
    let diagnostics: WaylandRuntimeDiagnostics
    /// Window-manager layout changes waiting for their clients, applied at the
    /// next latch once ready.
    let transactions = WindowTransactions()
    let pointerCursorSurface: PointerCursorSurface
    /// Whether the session is locked, and which surfaces it lets through.
    let sessionLockGate: SessionLockGate

    init(
        server: BitmeadowCompositorServer,
        windowManager: WindowManager,
        diagnostics: WaylandRuntimeDiagnostics = WaylandRuntimeDiagnostics()
    ) {
        self.server = server
        self.windowManager = windowManager
        self.diagnostics = diagnostics
        pointerCursorSurface = PointerCursorSurface(server: server)
        sessionLockGate = SessionLockGate(server: server)
    }

    func traceProtocol(_ message: String) {
        guard diagnostics.traceProtocolEffects else { return }
        BitmeadowLogger(subsystem: "wayland-protocol").debug(message)
    }
}

@MainActor
package final class RouterHost {
    private static let xwaylandOnlyGlobal = "xwayland_shell_v1"
    private static let virtualPointerGlobal = "zwlr_virtual_pointer_manager_v1"

    let model: RouterModel
    /// The router graph: every protocol implementation and driver.
    let runtime: WaylandRouterRuntime
    /// Input routing: the keymap, the pointer and keyboard model, and
    /// delivery. Nil until input is configured; every input source feeds it.
    private(set) var input: InputDispatch?
    /// The input devices: the libseat session, libinput, and udev. Nil
    /// before the seat opens.
    private(set) var inputHost: InputHost?
    /// The Xwayland integration: display sockets, the X server, and the
    /// window manager. Nil until it is brought up.
    private(set) var xwaylandHost: XwaylandHost?
    private var trustedSyntheticInputClient: WaylandManagedClient?

    var server: BitmeadowCompositorServer { model.server }

    init?(model: RouterModel, author: WindowSceneAuthor) {
        self.model = model
        var filter: ((WaylandClientID, String) -> Bool)?
        var trust: ((WaylandClientID) -> Bool)?
        guard
            let runtime = WaylandRouterRuntime(
                author: author, model: model,
                allowsGlobal: { client, interface in filter?(client, interface) ?? false },
                actsAsUser: { trust?($0) ?? false })
        else { return nil }
        self.runtime = runtime
        filter = { [weak self] client, interface in
            self?.allowsGlobal(client: client, interfaceName: interface) ?? false
        }
        trust = { [weak self] in self?.isTrustedSyntheticInput($0) ?? false }
    }

    private func isTrustedSyntheticInput(_ client: WaylandClientID) -> Bool {
        trustedSyntheticInputClient?.isAlive == true
            && trustedSyntheticInputClient?.identity == client
    }

    /// Destroys every connected client while the graph their resources'
    /// destroy handlers reach is alive, and returns the renderer's memory while
    /// there is a renderer to free it. Idempotent.
    func disconnectClients() {
        runtime.router.display.destroyClients()
        runtime.router.display.stopSnapshots()
    }

    /// The display's highest charge on each account beside its limit.
    var peakCharges: String { runtime.router.display.peakCharges }

    /// Start routing input through `input`.
    func attach(input: InputDispatch) {
        self.input = input
        runtime.attach(input: input)
        input.attach(inputHost: inputHost)
        input.attach(xwayland: xwaylandHost)
    }

    /// Adopt the input devices.
    func attach(inputHost: InputHost) {
        self.inputHost = inputHost
        input?.attach(inputHost: inputHost)
    }

    /// Adopt the running Xwayland integration, or release it with nil.
    func attach(xwayland: XwaylandHost?) {
        xwaylandHost = xwayland
        runtime.attach(xwayland: xwayland)
        input?.attach(xwayland: xwayland)
    }

    func allowsGlobal(
        client: WaylandClientID,
        interfaceName: String
    ) -> Bool {
        // An input method needs a virtual keyboard too, and is told by what it
        // may do with one, so that global is an ordinary privileged one.
        if interfaceName == Self.virtualPointerGlobal { return isTrustedSyntheticInput(client) }
        // Xwayland's protocol is scoped to one client; everything else is
        // visible unless the client connected through a security context.
        guard interfaceName == Self.xwaylandOnlyGlobal else {
            return runtime.securityContext.allows(client: client, interface: interfaceName)
        }
        return client == xwaylandHost?.clientID
    }

    func installTrustedSyntheticInputClient(fileDescriptor: Int32) -> Bool {
        revokeTrustedSyntheticInputClient()
        guard
            let client = runtime.router.display.createManagedClient(
                fd: WaylandOwnedFileDescriptor(fileDescriptor))
        else {
            return false
        }
        trustedSyntheticInputClient = client
        return true
    }

    func revokeTrustedSyntheticInputClient() {
        let client = trustedSyntheticInputClient
        trustedSyntheticInputClient = nil
        client?.destroy()
    }
}

extension RouterModel {
    func pressedKeys() -> [UInt32] { server.inputControl?.currentPressedEvdevKeys() ?? [] }

    func modifiers() -> SeatModifiers { server.inputControl?.currentModifiers() ?? SeatModifiers() }

    func hideCursor(for client: WaylandClientID?) {
        pointerCursorSurface.choose(.hidden, by: client)
        server.cursor.hide()
        server.updateCursor()
    }

    func showCursor(_ surface: WlSurface, hotspotX: Int32, hotspotY: Int32) {
        pointerCursorSurface.bind(
            surfaceId: surface.objectId, hotspotX: hotspotX, hotspotY: hotspotY,
            client: surface.protocolResource?.clientID)
        if let compositor = surface.compositor {
            pointerCursorSurface.followPointer(in: compositor)
        }
        // A client can commit the buffer before it sets the cursor.
        pointerCursorSurface.applyCommittedImage(surface)
        server.updateCursor()
    }
}
