import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

@testable import NucleusCompositorWaylandRuntime

// Tests advertise deliberately small protocol subsets. These adapters keep that
// test-only catalog explicit without putting registration policy back on the
// production protocol implementation types.
@MainActor
extension XdgShell {
    func register(in router: NucleusWaylandRouter) {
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
    func register(in router: NucleusWaylandRouter) {
        router.addGlobal(
            ZxdgDecorationManagerV1Server.global(
                implementation: self, advertisedVersion: 2))
    }
}

@MainActor
extension WlDataDeviceManager {
    func register(in router: NucleusWaylandRouter) {
        router.addGlobal(
            WlDataDeviceManagerServer.global(
                implementation: self, advertisedVersion: 3))
    }
}

@MainActor
extension ZwlrLayerShell {
    func register(in router: NucleusWaylandRouter) {
        router.addGlobal(
            ZwlrLayerShellV1Server.global(
                implementation: self, advertisedVersion: 4))
    }
}

@MainActor
extension ZwlrForeignToplevelManager {
    func register(in router: NucleusWaylandRouter) {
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
    func register(in router: NucleusWaylandRouter) {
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
    func register(in router: NucleusWaylandRouter) {
        router.addGlobal(
            ZwlrGammaControlManagerV1Server.global(
                implementation: self))
    }
}

@MainActor
extension WpLinuxDrmSyncobjManager {
    func register(in router: NucleusWaylandRouter) {
        router.addGlobal(
            WpLinuxDrmSyncobjManagerV1Server.global(
                implementation: self))
    }
}

@MainActor
extension XdgOutputManager {
    func register(in router: NucleusWaylandRouter) {
        router.addGlobal(
            ZxdgOutputManagerV1Server.global(
                implementation: self, advertisedVersion: 3))
    }
}

@MainActor
extension SessionLockManager {
    func register(in router: NucleusWaylandRouter) {
        router.addGlobal(
            ExtSessionLockManagerV1Server.global(
                implementation: self))
    }
}

@MainActor
extension WpPresentation {
    func register(in router: NucleusWaylandRouter) {
        router.addGlobal(
            WpPresentationServer.global(
                implementation: self,
                advertisedVersion: 3,
                installed: { presentation, handle in
                    handle.sendClockId(clk_id: presentation.clockId)
                }))
    }
}

@MainActor
extension XdgActivationManager {
    func register(in router: NucleusWaylandRouter) {
        router.addGlobal(
            XdgActivationV1Server.global(
                implementation: self))
    }
}
