// Runtime-owned holder for the live Wayland router and its services. Every object
// that needs graph access receives this context explicitly from `WaylandRuntime`.

import Glibc
package import NucleusCompositorServer
package import NucleusCompositorWindowManager
import NucleusDiagnostics
import WaylandServer

@MainActor
package final class RouterHost {
    private static let xwaylandOnlyGlobal = "xwayland_shell_v1"
    private static let syntheticInputGlobals: Set<String> = [
        "zwlr_virtual_pointer_manager_v1",
        "zwp_virtual_keyboard_manager_v1",
    ]
    /// The model the router graph drives. The graph owns its dependencies,
    /// so clients' destroy handlers reach them however the owner is released.
    let server: NucleusCompositorServer
    let windowManager: WindowManager
    let diagnostics: WaylandRuntimeDiagnostics

    /// The live router, nil before compositor bring-up constructs it.
    var router: NucleusWaylandRouter?

    /// The scene feeder (drives `WindowSceneAuthor` from the Swift window
    /// model). nil before router activation constructs it; the latch publishes
    /// through it.
    var feeder: SceneFeeder?

    /// The constructed router graph (every protocol impl + driver), held here for
    /// the compositor's lifetime. nil before compositor bring-up.
    var runtime: WaylandRouterRuntime?

    /// The Xwayland integration manager (display sockets + subprocess + in-process
    /// XWM). nil until the reactor loop brings it up; reached by the router's reverse
    /// xwayland crossings (configure, set_serial) to drive the live XWM.
    var xwaylandHost: XwaylandHost?

    /// Input routing: the keymap, the pointer and keyboard model, and
    /// delivery. Nil until input is configured; every input source feeds it.
    var input: InputDispatch?
    /// The input devices: the libseat session, libinput, and udev. Nil
    /// before the seat opens; the loop's seat and libinput handlers drive it
    /// and the DRM bring-up borrows its seat for device opens.
    var inputHost: InputHost?
    var xwaylandClientID: WaylandClientID?
    private var trustedSyntheticInputClient: WaylandManagedClient?

    lazy var sessionLockGate = SessionLockGate(host: self)
    /// Window-manager layout changes waiting for their clients, applied at the
    /// next latch once ready.
    let transactions = WindowTransactions()
    lazy var pointerCursorSurface = PointerCursorSurface(server: server)

    private var presentationSequence: UInt64 = 0

    package init(
        server: NucleusCompositorServer,
        windowManager: WindowManager,
        diagnostics: WaylandRuntimeDiagnostics = WaylandRuntimeDiagnostics()
    ) {
        self.server = server
        self.windowManager = windowManager
        self.diagnostics = diagnostics
    }

    /// Destroys every connected client while the graph their resources'
    /// destroy handlers reach is alive. Idempotent.
    func disconnectClients() {
        router?.display.destroyClients()
    }

    func traceProtocol(_ message: String) {
        guard diagnostics.traceProtocolEffects else { return }
        NucleusLogger(subsystem: "wayland-protocol").debug(message)
    }

    package func install(_ runtime: WaylandRouterRuntime) {
        self.runtime = runtime
        router = runtime.router
        feeder = runtime.feeder
    }

    func nextPresentationSequence() -> UInt64 {
        presentationSequence &+= 1
        return presentationSequence
    }

    func allowsGlobal(
        client: WaylandClientID,
        interfaceName: String
    ) -> Bool {
        if Self.syntheticInputGlobals.contains(interfaceName) {
            return trustedSyntheticInputClient?.isAlive == true
                && trustedSyntheticInputClient?.identity == client
        }
        // Xwayland's protocol is scoped to one client; everything else is
        // visible unless the client connected through a security context.
        guard interfaceName == Self.xwaylandOnlyGlobal else {
            return runtime?.securityContext.allows(
                client: client, interface: interfaceName) ?? true
        }
        return client == xwaylandClientID
    }

    func installTrustedSyntheticInputClient(fileDescriptor: Int32) -> Bool {
        revokeTrustedSyntheticInputClient()
        guard
            let client = runtime?.router.display.createManagedClient(
                fd: fileDescriptor)
        else {
            _ = close(fileDescriptor)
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

// The public verbs the composition root drives against this holder — activation, per-frame authoring,
// event-loop dispatch, presentation, and the session-lock gate — live on the `WaylandRuntime` facade
// (WaylandRuntime.swift), the module's only public entry point.
