import Glibc
import Testing
import WaylandServer
import WaylandServerDispatch

// An idle display exposes a scheduler descriptor before accepting any clients.
@MainActor
@Suite struct WaylandServerTests {
    @Test func displayLifecycle() {
        guard let display = WaylandDisplay() else {
            Issue.record("Wayland display initialization failed")
            return
        }
        #expect(display.eventLoopFd >= 0)
        // No clients connected: dispatch + flush must be safe no-ops.
        display.dispatch()
        display.flushClients()
        let firstSerial = display.nextSerial()
        let secondSerial = display.nextSerial()
        #expect(firstSerial != 0)
        #expect(secondSerial == firstSerial &+ 1)
    }
}

extension WaylandServerTests {
    @Test func managedClientOutlivesDisplay() throws {
        var sockets: [Int32] = [-1, -1]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { close(sockets[1]) }
        let managed: WaylandManagedClient
        do {
            let display = try #require(WaylandDisplay())
            let createdManagedClient = display.createManagedClient(
                fd: WaylandOwnedFileDescriptor(sockets[0]))
            managed = try #require(createdManagedClient)
            #expect(managed.isAlive)
            withExtendedLifetime(display) {}
        }
        #expect(!managed.isAlive)
        managed.destroy()
        var byte: UInt8 = 0
        let remaining = unsafe recv(sockets[1], &byte, 1, Int32(MSG_DONTWAIT))
        #expect(remaining == 0)
    }

    @Test func rejectedEndpointIsClosed() throws {
        let display = try #require(WaylandDisplay())
        for managed in [true, false] {
            var pipes: [Int32] = [-1, -1]
            try #require(unsafe pipe(&pipes) == 0)
            defer { close(pipes[1]) }
            if managed {
                let client = display.createManagedClient(fd: WaylandOwnedFileDescriptor(pipes[0]))
                #expect(client == nil)
            } else {
                let client = display.adoptClient(fd: WaylandOwnedFileDescriptor(pipes[0]))
                #expect(client == nil)
            }
            let result = fcntl(pipes[0], F_GETFD)
            let reason = errno
            #expect(result == -1 && reason == EBADF)
        }
    }
}
