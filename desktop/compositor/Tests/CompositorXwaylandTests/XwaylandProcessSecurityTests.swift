import Foundation
import Glibc
import Testing

@testable import CompositorXwayland

@Suite(.serialized)
struct XwaylandProcessSecurityTests {
    @MainActor @Test(arguments: [false, true])
    func stalledHandshakeDoesNotHoldTheActorOrSurviveDisconnect(replyToSetup: Bool) async throws {
        var pair: [Int32] = [-1, -1]
        try #require(
            unsafe socketpair(
                AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0, &pair) == 0)
        defer { close(pair[1]) }
        var io: XIO? = XIO(pair[0])
        try #require(io != nil)
        io?.ready = { _ in Issue.record("adopted a stalled connection") }
        var request = [UInt8](repeating: 0, count: 128)
        let end = ContinuousClock.now + .seconds(2)
        var count = -1
        while count < 0 && ContinuousClock.now < end {
            count = unsafe recv(pair[1], &request, request.count, Int32(MSG_DONTWAIT))
            await Task.yield()
        }
        try #require(count > 0)
        if replyToSetup {
            // Minimal little-endian X11 setup success with one 40-byte
            // screen. Never answer the following batch of InternAtom calls.
            var setup = [UInt8](repeating: 0, count: 80)
            setup[0] = 1
            setup[2] = 11
            setup[6] = 18
            setup[14] = 32
            setup[16] = 255
            setup[17] = 255
            setup[18] = 31
            setup[26] = 255
            setup[27] = 255
            setup[28] = 1
            setup[34] = 8
            setup[35] = 255
            setup[40] = 1
            try #require(unsafe send(pair[1], &setup, setup.count, Int32(MSG_NOSIGNAL)) == 80)
            count = -1
            while count < 0 && ContinuousClock.now < end {
                count = unsafe recv(pair[1], &request, request.count, Int32(MSG_DONTWAIT))
                await Task.yield()
            }
            try #require(count > 0)
            #expect(request[0] == 16)
        }
        // Saturating the bounded command queue
        // must interrupt XCB without waiting for a worker to complete.
        for _ in 0..<257 { io?.perform { _ in Issue.record("work before setup") } }
        #expect(io?.dispatch() == false)
        io = nil
        while unsafe recv(pair[1], &request, request.count, Int32(MSG_DONTWAIT)) > 0 {}
        #expect(unsafe recv(pair[1], &request, request.count, Int32(MSG_DONTWAIT)) == 0)
    }

    @MainActor @Test func watchdogInterruptsBlockedSetupWrite() async throws {
        var pair: [Int32] = [-1, -1]
        try #require(
            unsafe socketpair(
                AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0, &pair) == 0)
        defer { close(pair[1]) }
        // Fill the send queue before transferring the endpoint. The peer
        // never consumes a byte, even while XCB attempts the setup write.
        var byte: UInt8 = 0
        while unsafe send(pair[0], &byte, 1, Int32(MSG_DONTWAIT)) == 1 {}
        let blocked = errno
        let io = try #require(XIO(pair[0]))
        #expect(blocked == EAGAIN)
        io.ready = { _ in Issue.record("unexpected connection") }
        let start = ContinuousClock.now
        var alive = io.dispatch()
        #expect(alive)
        while alive && start.duration(to: .now) < .seconds(8) {
            try await Task.sleep(for: .milliseconds(20))
            alive = io.dispatch()
        }
        #expect(!alive)
        #expect(start.duration(to: .now) >= .seconds(4))
        var status = pollfd(fd: pair[1], events: Int16(POLLRDHUP), revents: 0)
        #expect(unsafe poll(&status, 1, 0) == 1)
    }

    @Test func displayReadinessRequiresTheTerminatingNewline() throws {
        var ends: [Int32] = [-1, -1]
        try #require(unsafe pipe2(&ends, O_CLOEXEC | O_NONBLOCK) == 0)
        defer { _ = close(ends[0]) }
        var readiness = XwaylandReadiness(display: 12)
        #expect(readiness.read(from: ends[0]) == .pending)
        for (part, expected) in [("12", XwaylandReadiness.Result.pending), ("\n", .ready)] {
            #expect(unsafe Glibc.write(ends[1], part, part.utf8.count) == part.utf8.count)
            #expect(readiness.read(from: ends[0]) == expected)
        }
        _ = close(ends[1])

        // A concurrent fork can retain a pipe writer until exec. Half-close a
        // socket instead so EOF is independent of other descriptor owners.
        var pair: [Int32] = [-1, -1]
        try #require(
            unsafe socketpair(
                AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0, &pair) == 0)
        defer {
            _ = close(pair[0])
            _ = close(pair[1])
        }
        var truncated = XwaylandReadiness(display: 12)
        try #require(unsafe Glibc.write(pair[1], "12", 2) == 2)
        try #require(shutdown(pair[1], Int32(SHUT_WR)) == 0)
        #expect(truncated.read(from: pair[0]) == .pending)
        #expect(truncated.read(from: pair[0]) == .failed)
    }

    @Test func productionLaunchUsesAbsoluteExecutableAndMinimalContract() {
        let launch = XwaylandLaunchConfiguration(
            executablePath: "/usr/bin/Xwayland",
            displayNumber: 8)

        #expect(launch.arguments.first == "/usr/bin/Xwayland")
        #expect(launch.arguments.contains(":8"))
        #expect(!launch.arguments.contains("-core"))
        #expect(!launch.arguments.contains("-verbose"))
        #expect(!launch.arguments.contains("/usr/bin/env"))
        #expect(launch.environment == ["WAYLAND_SOCKET=3"])
        #expect(
            !launch.environment.contains {
                $0.hasPrefix("DISPLAY=") || $0.hasPrefix("WAYLAND_DEBUG=")
            })
    }

    @Test func runtimeDirectoryRejectsSymlinkOwnerAndUnsafeMode() throws {
        let fixture = try RuntimeDirectoryFixture()
        defer { fixture.remove() }

        let symlink = fixture.parent.appendingPathComponent("runtime-link")
        try FileManager.default.createSymbolicLink(
            at: symlink,
            withDestinationURL: fixture.runtime)
        #expect(throws: XwaylandRuntimeDirectoryError.self) {
            try XwaylandRuntimeDirectory.open(runtimePath: symlink.path)
        }
        #expect(throws: XwaylandRuntimeDirectoryError.wrongOwner) {
            try XwaylandRuntimeDirectory.open(
                runtimePath: fixture.runtime.path,
                expectedUID: geteuid() &+ 1)
        }
        #expect(unsafe chmod(fixture.runtime.path, 0o755) == 0)
        #expect(throws: XwaylandRuntimeDirectoryError.unsafePermissions) {
            try XwaylandRuntimeDirectory.open(
                runtimePath: fixture.runtime.path)
        }
    }

    @Test func precreatedLogNameIsNeverModified() throws {
        let fixture = try RuntimeDirectoryFixture()
        defer { fixture.remove() }
        let runtime = try XwaylandRuntimeDirectory.open(
            runtimePath: fixture.runtime.path)
        let target = fixture.runtime
            .appendingPathComponent("bitmeadow")
            .appendingPathComponent("xwayland-fixed.log")
        try Data("sentinel".utf8).write(to: target)
        let sink = XwaylandTraceSink(
            directoryFD: runtime.fileDescriptor,
            nameGenerator: { "xwayland-fixed.log" })

        sink.consume([1, 2, 3])

        #expect(sink.failed)
        #expect(sink.droppedBytes == 3)
        #expect(try Data(contentsOf: target) == Data("sentinel".utf8))
    }

    @Test func concurrentTraceSinksCreateDistinctPrivateFiles() throws {
        let fixture = try RuntimeDirectoryFixture()
        defer { fixture.remove() }
        let runtime = try XwaylandRuntimeDirectory.open(
            runtimePath: fixture.runtime.path)
        let first = XwaylandTraceSink(
            directoryFD: runtime.fileDescriptor,
            nameGenerator: { "xwayland-first.log" })
        let second = XwaylandTraceSink(
            directoryFD: runtime.fileDescriptor,
            nameGenerator: { "xwayland-second.log" })

        first.consume([1])
        second.consume([2])

        let logDirectory = fixture.runtime.appendingPathComponent("bitmeadow")
        let names = try FileManager.default.contentsOfDirectory(
            atPath: logDirectory.path
        ).sorted()
        #expect(names == ["xwayland-first.log", "xwayland-second.log"])
        for name in names {
            let attributes = try FileManager.default.attributesOfItem(
                atPath: logDirectory.appendingPathComponent(name).path)
            let permissions = attributes[.posixPermissions] as? NSNumber
            #expect(permissions?.uint16Value == 0o600)
        }
    }

    @Test func traceFloodRotatesAtThreeExactEightMiBFiles() throws {
        let fixture = try RuntimeDirectoryFixture()
        defer { fixture.remove() }
        let runtime = try XwaylandRuntimeDirectory.open(
            runtimePath: fixture.runtime.path)
        var sequence = 0
        let sink = XwaylandTraceSink(
            directoryFD: runtime.fileDescriptor,
            nameGenerator: {
                defer { sequence += 1 }
                return "xwayland-\(sequence).log"
            })
        let flood = [UInt8](
            repeating: 0x58,
            count: XwaylandTraceSink.byteLimit
                * XwaylandTraceSink.fileLimit + 17)

        sink.consume(flood)

        let logDirectory = fixture.runtime.appendingPathComponent("bitmeadow")
        let sizes = try FileManager.default.contentsOfDirectory(
            at: logDirectory,
            includingPropertiesForKeys: [.fileSizeKey]
        )
        .map {
            try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
        }
        .sorted()
        #expect(
            sizes == [
                17,
                XwaylandTraceSink.byteLimit,
                XwaylandTraceSink.byteLimit,
            ])
        #expect(!sink.failed)
        #expect(sink.droppedBytes == 0)
    }

    @Test func failedLaunchScopeClosesEveryOwnedDescriptor() throws {
        var firstPair: [Int32] = [-1, -1]
        var secondPair: [Int32] = [-1, -1]
        #expect(unsafe pipe2(&firstPair, O_CLOEXEC) == 0)
        #expect(unsafe pipe2(&secondPair, O_CLOEXEC) == 0)
        let closedDescriptors = firstPair + secondPair
        var retainedDescriptor: Int32 = -1

        do {
            let owned = XwaylandOwnedFileDescriptors()
            owned.insert(contentsOf: closedDescriptors)
            retainedDescriptor = fcntl(
                firstPair[0],
                F_DUPFD_CLOEXEC,
                64)
            #expect(retainedDescriptor >= 0)
            owned.insert(retainedDescriptor)
            owned.relinquish(retainedDescriptor)
        }

        for descriptor in closedDescriptors {
            errno = 0
            #expect(fcntl(descriptor, F_GETFD) == -1)
            #expect(errno == EBADF)
        }
        #expect(fcntl(retainedDescriptor, F_GETFD) >= 0)
        _ = close(retainedDescriptor)
    }

    @Test func childReapingNeverBlocksTheCallingExecutor() async throws {
        let child = fork()
        if child == 0 {
            // A forked child holds a copy of every descriptor the test
            // process has open until it is reaped. Give them up, so a test
            // running alongside sees its peers close when their owners do.
            _ = close_range(3, UInt32.max, 0)
            while true {
                _ = pause()
            }
        }
        try #require(child > 0)

        let reaping = XwaylandChildReaper.terminate(
            child,
            gracefully: false)
        await reaping.value

        errno = 0
        #expect(waitpid(child, nil, WNOHANG) == -1)
        #expect(errno == ECHILD)
    }
}

private struct RuntimeDirectoryFixture {
    let parent: URL
    let runtime: URL

    init() throws {
        parent = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        runtime = parent.appendingPathComponent("runtime", isDirectory: true)
        try FileManager.default.createDirectory(
            at: runtime,
            withIntermediateDirectories: true)
        guard unsafe chmod(runtime.path, 0o700) == 0 else {
            throw XwaylandRuntimeDirectoryError.openFailed(errno)
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: parent)
    }
}
