import Testing
import WaylandServerDispatch
import WaylandWire
@testable import WaylandServer

extension WaylandResourceOwnershipTests {
    @MainActor private func resource<I: WaylandServerInterface>(
        _ peer: Client, _ interface: I.Type, version: Int32
    ) throws -> WaylandObjectIdentity {
        try peer.connection.objects.create(id: 2, interface: interface, version: version) { _ in
            WaylandDispatchBox(
                owner: peer.handler, handler: nil,
                methods: WaylandMethods(
                    signature: { _, _ in nil },
                    invoke: { _, _, _ in Issue.record("Unexpected request") }))
        }
    }

    @Test(arguments: [Int32(1), 2, 3])
    func shmErrorsAddressTheOriginatingResource(version: Int32) throws {
        for (kind, code, message) in [
            (0, UInt32(2), "SHM storage unavailable"),
            (1, version == 3 ? 1 : 2, "Invalid SHM extent or layout"),
            (2, 0, "Unsupported SHM format"), (3, 1, "Invalid SHM extent or layout"),
        ] {
            let scheduler = try #require(WaylandScheduler())
            let peer = try Client(scheduler, display: WaylandAccounts())
            if kind == 0 {
                let key = try resource(peer, WlShmServer.self, version: version)
                ShmRequestOrigin.createPool(key).fail(peer.connection, .backing)
            } else {
                let key = try resource(peer, WlShmPoolServer.self, version: version)
                let origin: ShmRequestOrigin = kind == 1 ? .resize(key) : .createBuffer(key)
                origin.fail(peer.connection, kind == 2 ? .format : .geometry)
            }
            try scheduler.dispatch()
            let expected = try frame(
                1, 0, [.object(nullable: false), .uint, .string(nullable: false)],
                [.object(2), .uint(code), .string(message)])
            #expect(peer.receive() == expected)
        }
    }

    @Test func lateShmFailureNeverAddressesAReusedID() throws {
        let scheduler = try #require(WaylandScheduler())
        let display = WaylandAccounts()
        let peer = try Client(scheduler, display: display)
        let other = try Client(scheduler, display: display)
        let shm = try resource(peer, WlShmServer.self, version: 3)
        let origin = ShmRequestOrigin.createPool(shm)
        try #require(shm.destroy())
        _ = try resource(peer, WlShmServer.self, version: 3)
        _ = try resource(other, WlShmServer.self, version: 3)
        try scheduler.dispatch()
        let deletion = try frame(1, 1, [.uint], [.uint(2)])
        #expect(peer.receive() == deletion)
        origin.fail(other.connection, .backing)
        origin.fail(peer.connection, .backing)
        try scheduler.dispatch()
        #expect(other.connection.end == nil)
        #expect(peer.connection.end == .protocolError)
        #expect(peer.receive().isEmpty)
        #expect(other.receive().isEmpty)
    }
}
