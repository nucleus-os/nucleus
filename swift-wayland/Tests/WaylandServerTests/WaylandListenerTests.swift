import Foundation
import Glibc
import Testing
@testable import WaylandServer

@MainActor
extension WaylandResourceOwnershipTests {
    private func temporaryRuntime() throws -> String {
        let path = "/tmp/nucleus-server-\(UUID().uuidString)"
        try #require(unsafe mkdir(path, 0o700) == 0)
        return path
    }

    private func endpoint(_ path: String, bindOnly: Bool = false) throws
        -> WaylandOwnedFileDescriptor
    {
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0)
        try #require(fd >= 0)
        let owned = WaylandOwnedFileDescriptor(fd)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        try #require(path.utf8.count < MemoryLayout.size(ofValue: address.sun_path))
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, byte) in path.utf8.enumerated() { unsafe raw[i] = byte }
        }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { pointer in
            unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                if bindOnly { return unsafe Glibc.bind(fd, $0, length) }
                return unsafe Glibc.connect(fd, $0, length)
            }
        }
        try #require(result == 0)
        return owned
    }

    @Test func exclusiveDisplayLocksRecoverStalePathsAndLeaveReplacements() throws {
        let path = try temporaryRuntime()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let first = try #require(WaylandScheduler())
        let second = try #require(WaylandScheduler())
        let create: (String?, WaylandScheduler) -> WaylandListener? = { name, scheduler in
            WaylandListener.named(name, runtime: path, scheduler: scheduler) { _ in }
        }
        #expect(create("../other", first) == nil)
        #expect(create(String(repeating: "a", count: 110), first) == nil)
        let a = try #require(create(nil, first))
        #expect(a.name == "wayland-0")
        #expect(create("wayland-0", second) == nil)
        let b = try #require(create(nil, second))
        #expect(b.name == "wayland-1")
        a.stop()
        let socket = path + "/wayland-0"
        #expect(unsafe access(socket, F_OK) != 0)
        #expect(unsafe access(socket + ".lock", F_OK) != 0)
        do { _ = try endpoint(socket, bindOnly: true) }
        let restarted = try #require(create("wayland-0", second))
        try #require(unsafe unlink(socket) == 0)
        let replacement = try endpoint(socket, bindOnly: true)
        restarted.stop()
        #expect(unsafe access(socket, F_OK) == 0)
        #expect(replacement.rawValue >= 0)
        b.stop()
    }

    @Test func failedSetupPreservesForeignFiles() throws {
        let path = try temporaryRuntime()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let scheduler = try #require(WaylandScheduler())
        let foreign = path + "/foreign"
        try Data([7]).write(to: URL(fileURLWithPath: foreign))
        let listener = WaylandListener.named("foreign", runtime: path, scheduler: scheduler) { _ in
        }
        #expect(listener == nil)
        #expect(try Data(contentsOf: URL(fileURLWithPath: foreign)) == Data([7]))
        #expect(unsafe access(foreign + ".lock", F_OK) != 0)
        try #require(unsafe chmod(path, 0o755) == 0)
        let insecure = WaylandListener.named("other", runtime: path, scheduler: scheduler) { _ in }
        #expect(insecure == nil)
    }

    @Test func acceptedClientsSurviveListenerClosureAndShareAcceptBudget() throws {
        let path = try temporaryRuntime()
        defer { try? FileManager.default.removeItem(atPath: path) }
        var limits = WaylandScheduler.Limits()
        limits.accepts = 1
        limits.turn = .seconds(1)
        limits.round = .seconds(2)
        let scheduler = try #require(WaylandScheduler(limits: limits))
        let display = WaylandAccounts()
        let slots = WaylandObjectBudget(limit: 16)
        var accepted: [String: WaylandServerConnection] = [:]
        func listen(_ name: String) throws -> WaylandListener {
            let listener = WaylandListener.named(name, runtime: path, scheduler: scheduler) {
                [weak scheduler] (fd: consuming WaylandOwnedFileDescriptor) in
                guard let scheduler else { return }
                accepted[name] = WaylandServerConnection(
                    socket: fd, scheduler: scheduler, display: display, slots: slots)
            }
            return try #require(listener)
        }
        let a = try listen("a")
        let b = try listen("b")
        let peerA = try endpoint(path + "/a")
        let extraA = try endpoint(path + "/a")
        let peerB = try endpoint(path + "/b")
        try scheduler.dispatch()
        #expect(accepted.count == 1)
        try scheduler.dispatch()
        #expect(accepted.count == 2)
        a.stop()
        b.stop()
        #expect(extraA.rawValue >= 0)
        for connection in accepted.values {
            #expect(connection.credentials.pid == getpid())
            #expect(connection.credentials.uid == geteuid())
            #expect(connection.credentials.gid == getegid())
            #expect(connection.descriptor >= 0)
        }
        #expect(shutdown(peerA.rawValue, Int32(SHUT_RDWR)) == 0)
        #expect(shutdown(peerB.rawValue, Int32(SHUT_RDWR)) == 0)
        try scheduler.dispatch()
        #expect(display.used[.connections] == 0)
    }
}
