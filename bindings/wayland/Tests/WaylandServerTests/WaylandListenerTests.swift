import Foundation
import Glibc
import Testing
@testable import WaylandServer

@MainActor
extension WaylandResourceOwnershipTests {
    private func temporaryRuntime() throws -> String {
        let path = "/tmp/bitmeadow-server-\(UUID().uuidString)"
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

extension WaylandResourceOwnershipTests {
    @Test func hangupWinsOverNewConnectionsAndPreservesAcceptedPeers() throws {
        let path = try temporaryRuntime()
        defer { try? FileManager.default.removeItem(atPath: path) }
        var limits = WaylandScheduler.Limits()
        limits.turn = .seconds(1)
        let scheduler = try #require(WaylandScheduler(limits: limits))
        let accounts = WaylandAccounts()
        let slots = WaylandObjectBudget(limit: 64)
        var clients: [WaylandServerConnection] = []
        let created = WaylandListener.named("restricted", runtime: path, scheduler: scheduler) {
            [weak scheduler] (socket: consuming WaylandOwnedFileDescriptor) in
            guard let scheduler,
                let client = WaylandServerConnection(
                    socket: socket, scheduler: scheduler, display: accounts, slots: slots)
            else { return }
            clients.append(client)
        }
        let listener = try #require(created)
        var pipe: [Int32] = [-1, -1]
        try #require(unsafe pipe2(&pipe, O_CLOEXEC | O_NONBLOCK) == 0)
        let registered = listener.revokeOnHangup(WaylandOwnedFileDescriptor(pipe[0]))
        try #require(registered)
        let existing = try endpoint(path + "/restricted")
        try scheduler.dispatch()
        try #require(clients.count == 1)
        var byte: UInt8 = 1
        #expect(unsafe Glibc.write(pipe[1], &byte, 1) == 1)
        var poller = pollfd(fd: scheduler.descriptor, events: Int16(POLLIN), revents: 0)
        #expect(unsafe poll(&poller, 1, 0) == 0)
        let pending = try endpoint(path + "/restricted")
        _ = close(pipe[1])
        try scheduler.dispatch()
        #expect(listener.descriptor == -1)
        #expect(clients.count == 1)
        #expect(clients[0].descriptor >= 0)
        #expect(pending.rawValue >= 0)
        #expect(unsafe poll(&poller, 1, 0) == 0)
        #expect(shutdown(existing.rawValue, Int32(SHUT_RDWR)) == 0)
        try scheduler.dispatch()
        #expect(accounts.used[.connections] == 0)
    }

    @MainActor private final class Probe: WaylandScheduler.Source {
        let descriptor: Int32
        var calls = 0
        var wantsWrite: Bool { false }
        init(_ fd: Int32) { descriptor = fd }
        func service(readable: Bool, writable: Bool, turn: inout WaylandScheduler.Turn)
            -> WaylandScheduler.Wait
        {
            calls += 1
            return .input
        }
        func removed() {}
    }

    @Test func delayedWakeCannotReachAReplacementOnTheSameDescriptor() throws {
        let scheduler = try #require(WaylandScheduler())
        var ends: [Int32] = [-1, -1]
        try #require(unsafe pipe2(&ends, O_CLOEXEC | O_NONBLOCK) == 0)
        defer { for fd in ends { _ = close(fd) } }
        let source = Probe(ends[0])
        let old = try #require(scheduler.add(source))
        try scheduler.schedule(old)
        scheduler.remove(old)
        let replacement = Probe(ends[0])
        let next = try #require(scheduler.add(replacement))
        #expect(old != next)
        try scheduler.schedule(old)
        try scheduler.dispatch()
        #expect(source.calls == 0)
        #expect(replacement.calls == 0)
        try scheduler.schedule(next)
        try scheduler.dispatch()
        #expect(replacement.calls == 1)
        scheduler.remove(next)
    }
}
