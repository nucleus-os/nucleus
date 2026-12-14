import Testing
import WaylandServer
import WaylandServerDispatch

/// The Swift server advertises its implemented protocol independently of the client library.
@MainActor
@Suite
struct CoreProtocolVersionTests {
    private func check<Interface: WaylandServerInterface>(
        _ interface: Interface.Type,
        protocolVersion: Int32,
        on display: WaylandDisplay
    ) {
        #expect(Interface.maximumVersion == protocolVersion, "\(Interface.self)")
        let specification = WaylandGlobalSpecification<Interface>(
            implementation: display, advertisedVersion: protocolVersion,
            owner: { owner, _ in owner }, handler: { _ in nil }, installed: { _, _, _ in })
        let global = WaylandGlobalRegistration(display: display, specification: specification)
        #expect(global != nil, "Registration refused \(Interface.self) at its maximum version")
    }

    @Test
    func everyCoreGlobalRegistersAtItsProtocolVersion() throws {
        let display = try #require(WaylandDisplay())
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
