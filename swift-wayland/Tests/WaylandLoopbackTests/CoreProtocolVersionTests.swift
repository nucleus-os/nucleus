import Testing
import WaylandServer
import WaylandServerDispatch

/// The core protocol is generated from the newest vendored wayland.xml and
/// runs against whatever libwayland the system ships. Each interface offers
/// the lower of the two versions, and libwayland accepts a global there, so a
/// newer libwayland unlocks newer requests and events and an older one simply
/// never binds them.
@MainActor
@Suite
struct CoreProtocolVersionTests {
    private func check<Interface: WaylandServerInterface>(
        _ interface: Interface.Type,
        protocolVersion: Int32,
        on display: WaylandDisplay
    ) {
        let loaded = Interface.descriptor.loadedVersion
        #expect(Interface.maximumVersion == min(protocolVersion, loaded), "\(Interface.self)")
        let specification = WaylandGlobalSpecification<Interface>(
            implementation: display, advertisedVersion: protocolVersion,
            owner: { owner, _ in owner }, handler: { _ in nil }, installed: { _, _, _ in })
        let global = WaylandGlobalRegistration(display: display, specification: specification)
        #expect(global != nil, "libwayland refused \(Interface.self) at its maximum version")
    }

    @Test
    func everyCoreGlobalBindsAtTheLoadedLibwaylandVersion() throws {
        let display = try #require(WaylandDisplay(), "wl_display_create")
        check(
            WlCompositorServer.self, protocolVersion: WlCompositorServer.protocolVersion,
            on: display)
        check(
            WlSubcompositorServer.self, protocolVersion: WlSubcompositorServer.protocolVersion,
            on: display)
        check(WlShmServer.self, protocolVersion: WlShmServer.protocolVersion, on: display)
        check(WlSeatServer.self, protocolVersion: WlSeatServer.protocolVersion, on: display)
        check(WlOutputServer.self, protocolVersion: WlOutputServer.protocolVersion, on: display)
        check(
            WlDataDeviceManagerServer.self,
            protocolVersion: WlDataDeviceManagerServer.protocolVersion, on: display)
        check(WlFixesServer.self, protocolVersion: WlFixesServer.protocolVersion, on: display)
    }
}
