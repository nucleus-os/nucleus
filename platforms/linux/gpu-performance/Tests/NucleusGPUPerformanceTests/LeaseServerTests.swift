import Foundation
import Glibc
import NucleusGPUPerformance
import Testing

/// A machine with one GPU, `renderD128`, on `seat0`, where the test's user
/// is active unless told otherwise.
private final class FakeSystem: LeaseSystem {
    var userActive = true
    var floorTakes = true
    private(set) var floorsSet: [String] = []
    private(set) var floorsCleared: [String] = []
    let gpu = LeaseDevice(
        renderNode: "renderD128", busID: "00000000:03:00.0", seat: "seat0",
        floor: ClockFloor(graphicsMHz: 900, memoryMHz: 5001))

    func device(renderNode: String) -> LeaseDevice? { renderNode == gpu.renderNode ? gpu : nil }
    func userIsActive(uid: UInt32, onSeat seat: String) -> Bool {
        userActive && uid == getuid() && seat == "seat0"
    }
    func setFloor(on device: LeaseDevice) -> Bool {
        floorsSet.append(device.busID)
        return floorTakes
    }
    func clearFloor(busID: String) { floorsCleared.append(busID) }
    func log(_ message: String) {}
}

/// A lease server on a socket in a fresh directory.
private final class Harness {
    let system = FakeSystem()
    let path: String
    let listener: Int32
    let server: LeaseServer

    init() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nucleus-gpu-performance-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true)
        path = directory + "/gpu-performance.sock"
        let descriptor = socket(
            AF_UNIX,
            // Blocking, as systemd passes it.
            Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0)
        listener = descriptor
        server = LeaseServer(listener: descriptor, system: system)
        try #require(descriptor >= 0)
        var address = Self.address(path)
        let bound = withUnsafePointer(to: &address) {
            unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                unsafe bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0)
        try #require(listen(descriptor, 8) == 0)
    }

    deinit { close(listener) }

    static func address(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            for (index, byte) in path.utf8.enumerated() { unsafe bytes[index] = byte }
        }
        return address
    }

    /// Connect and ask for `request`, returning the connection.
    func connect(asking request: String) throws -> Int32 {
        let client = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0)
        try #require(client >= 0)
        var address = Self.address(path)
        let connected = withUnsafePointer(to: &address) {
            unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                unsafe Glibc.connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(connected == 0)
        var bytes = Array(request.utf8)
        _ = bytes.withUnsafeMutableBytes { unsafe write(client, $0.baseAddress, $0.count) }
        return client
    }

    /// Serve until nothing is left to do.
    func serve() {
        for _ in 0..<4 { _ = server.step(timeoutMilliseconds: 50) }
    }

    /// The answer on `client`: true granted, false refused, nil nothing.
    func answer(_ client: Int32) -> Bool? {
        var buffer = [UInt8](repeating: 0, count: 8)
        let count = buffer.withUnsafeMutableBytes {
            unsafe recv(client, $0.baseAddress, $0.count, Int32(MSG_DONTWAIT))
        }
        guard count > 0 else { return nil }
        return buffer[0] == UInt8(ascii: "1")
    }
}

@Suite struct LeaseServerTests {
    @Test func aKilledHolderReleasesTheFloor() throws {
        let harness = try Harness()
        let client = try harness.connect(asking: "renderD128\n")
        harness.serve()
        #expect(harness.answer(client) == true)
        #expect(harness.server.flooredBusIDs == ["00000000:03:00.0"])

        // A process that holds the lease and is killed, as a crashed
        // compositor would be.
        var actions = unsafe posix_spawn_file_actions_t()
        unsafe posix_spawn_file_actions_init(&actions)
        defer { unsafe posix_spawn_file_actions_destroy(&actions) }
        unsafe posix_spawn_file_actions_adddup2(&actions, client, 3)
        var holder: pid_t = 0
        let arguments: [UnsafeMutablePointer<CChar>?] = unsafe [strdup("sleep"), strdup("60"), nil]
        defer { unsafe arguments.forEach { unsafe free($0) } }
        try #require(
            unsafe posix_spawnp(&holder, "sleep", &actions, nil, arguments, environ) == 0)
        close(client)
        harness.serve()
        #expect(harness.system.floorsCleared.isEmpty, "the holder still holds it")

        kill(holder, SIGKILL)
        var status: Int32 = 0
        unsafe waitpid(holder, &status, 0)
        harness.serve()
        #expect(harness.system.floorsCleared == ["00000000:03:00.0"])
        #expect(harness.server.flooredBusIDs.isEmpty)
        #expect(harness.server.isIdle)
    }

    @Test func theFloorHoldsUntilItsLastHolderLeaves() throws {
        let harness = try Harness()
        let first = try harness.connect(asking: "renderD128\n")
        let second = try harness.connect(asking: "renderD128\n")
        harness.serve()
        #expect(harness.answer(first) == true)
        #expect(harness.answer(second) == true)
        #expect(harness.system.floorsSet == ["00000000:03:00.0"])

        close(first)
        harness.serve()
        #expect(harness.system.floorsCleared.isEmpty)
        close(second)
        harness.serve()
        #expect(harness.system.floorsCleared == ["00000000:03:00.0"])
    }

    @Test func aLeaseIsRefusedWithoutAFloorOrAnActiveUser() throws {
        let harness = try Harness()
        for request in ["renderD129\n", "card0\n", "renderD128 renderD129\n", "renderD128"] {
            let client = try harness.connect(asking: request)
            if !request.hasSuffix("\n") { shutdown(client, Int32(SHUT_WR)) }
            harness.serve()
            #expect(harness.answer(client) != true, "\(request)")
            close(client)
        }
        harness.system.userActive = false
        let inactive = try harness.connect(asking: "renderD128\n")
        harness.serve()
        #expect(harness.answer(inactive) == false)
        close(inactive)

        harness.system.userActive = true
        harness.system.floorTakes = false
        let failing = try harness.connect(asking: "renderD128\n")
        harness.serve()
        #expect(harness.answer(failing) == false)
        close(failing)
        #expect(harness.server.flooredBusIDs.isEmpty)
        harness.serve()
        #expect(harness.server.isIdle)
    }
}
