import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

@testable import CompositorWaylandRuntime

// Tests advertise deliberately small protocol subsets. These adapters keep that
// test-only catalog explicit without putting registration policy back on the
// production protocol implementation types.
@MainActor
extension XdgShell {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            XdgWmBaseServer.global(
                implementation: self,
                advertisedVersion: 3,
                owner: { shell, resource in
                    XdgWmBaseBinding(shell, resource: resource)
                }))
    }
}

@MainActor
extension XdgDecorationManager {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            ZxdgDecorationManagerV1Server.global(
                implementation: self, advertisedVersion: 2))
    }
}

@MainActor
extension WlDataDeviceManager {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            WlDataDeviceManagerServer.global(
                implementation: self, advertisedVersion: 3))
    }
}

@MainActor
extension ZwlrLayerShell {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            ZwlrLayerShellV1Server.global(
                implementation: self, advertisedVersion: 4))
    }
}

@MainActor
extension ZwlrForeignToplevelManager {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            ZwlrForeignToplevelManagerV1Server.global(
                implementation: self,
                advertisedVersion: 3,
                owner: { manager, handle in
                    ForeignToplevelClient(resource: handle, manager: manager)
                },
                installed: { _, projection, _ in projection.start() }))
    }
}

@MainActor
extension ExtForeignToplevelList {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            ExtForeignToplevelListV1Server.global(
                implementation: self,
                owner: { list, handle in
                    ExtForeignToplevelListClient(resource: handle, list: list)
                },
                installed: { _, projection, _ in projection.start() }))
    }
}

@MainActor
extension ZwlrGammaControlManager {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            ZwlrGammaControlManagerV1Server.global(
                implementation: self))
    }
}

@MainActor
extension WpLinuxDrmSyncobjManager {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            WpLinuxDrmSyncobjManagerV1Server.global(
                implementation: self))
    }
}

@MainActor
extension XdgOutputManager {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            ZxdgOutputManagerV1Server.global(
                implementation: self, advertisedVersion: 3))
    }
}

@MainActor
extension SessionLockManager {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            ExtSessionLockManagerV1Server.global(
                implementation: self))
    }
}

@MainActor
extension WpPresentation {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            WpPresentationServer.global(
                implementation: self,
                advertisedVersion: 3,
                installed: { _, handle in
                    handle.sendClockId(clk_id: WpPresentation.clockID)
                }))
    }
}

@MainActor
extension XdgActivationManager {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            XdgActivationV1Server.global(
                implementation: self))
    }
}
