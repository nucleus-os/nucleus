import Glibc
import Testing
import WaylandServerDispatch
import WaylandWire
@testable import WaylandServer

@MainActor
extension WaylandResourceOwnershipTests {
    @MainActor private final class Handler {
        var received: [UInt32] = []
        var reply = false
        var stop = false

        func invoke(
            _ connection: WaylandConnection, _ key: WaylandObjectIdentity,
            _ request: consuming WaylandInputQueue.Request
        ) {
            guard case .uint(let sequence) = request.values.first else {
                Issue.record("Unexpected request")
                return
            }
            received.append(sequence)
            if reply {
                connection.send(
                    sender: key.id, opcode: 1, signature: [.uint], values: [.uint(sequence)])
            }
            if stop {
                connection.fail(.protocolError, code: 1, message: "Stopped")
                connection.fail(.protocolError, code: 1, message: "Repeated")
                connection.send(sender: key.id, opcode: 1, signature: [.uint], values: [.uint(99)])
            }
        }
    }

    @MainActor private final class Client {
        let connection: WaylandConnection
        let peer: WaylandOwnedFileDescriptor
        let handler: Handler

        init(
            _ scheduler: WaylandScheduler, display: WaylandAccounts,
            limits: [WaylandAccounts.Item: Int] = [:]
        ) throws {
            var pair: [Int32] = [-1, -1]
            try #require(
                unsafe socketpair(
                    AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0, &pair) == 0)
            peer = WaylandOwnedFileDescriptor(pair[0])
            let adopted = WaylandConnection(
                socket: WaylandOwnedFileDescriptor(pair[1]),
                scheduler: scheduler, display: display, slots: WaylandObjectBudget(limit: 32),
                limits: limits)
            connection = try #require(adopted)
            let owner = Handler()
            handler = owner
            _ = try connection.objects.create(id: 1, interface: WlDisplayServer.self, version: 1) {
                _ in
                WaylandDispatchBox(
                    owner: owner, handler: owner,
                    methods: WaylandMethods(
                        signature: { opcode, version in
                            opcode == 0 && version == 1
                                ? [.uint] : (opcode == 1 ? [.descriptor] : nil)
                        },
                        invoke: owner.invoke))
            }
        }

        func send(_ bytes: [UInt8]) throws {
            let sent = WaylandSocket.send(peer.rawValue, bytes: bytes[...], rights: WaylandRights())
            try #require(sent == .progress(bytes.count))
        }

        func receive() -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = unsafe recv(peer.rawValue, &bytes, bytes.count, Int32(MSG_DONTWAIT))
            return Array(bytes.prefix(max(0, count)))
        }
    }

    private func messages(_ count: Int, opcode: UInt16 = 0) throws -> [UInt8] {
        try (0..<count).flatMap { sequence in
            try WireCodec.encode(
                sender: 1, opcode: opcode, signature: [.uint],
                values: [.uint(UInt32(sequence))], byteCredit: 12, descriptorCredit: 0
            ).bytes
        }
    }

    private func ready(_ descriptor: Int32) -> Bool {
        var p = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        return unsafe poll(&p, 1, 0) == 1
    }

    private func scheduler() throws -> WaylandScheduler {
        var limits = WaylandScheduler.Limits()
        limits.requests = 2
        limits.turn = .seconds(1)
        limits.round = .seconds(2)
        return try #require(WaylandScheduler(limits: limits))
    }

    @Test func bufferedPeersRotateWithoutFurtherKernelInput() throws {
        let scheduler = try scheduler()
        let accounts = WaylandAccounts()
        let a = try Client(scheduler, display: accounts)
        let b = try Client(scheduler, display: accounts)
        var samples: [WaylandScheduler.Observation] = []
        scheduler.observe = { samples.append($0) }
        for client in [a, b] {
            client.handler.reply = true
            try client.send(messages(5))
        }
        for count in [2, 4, 5] {
            try #require(ready(scheduler.descriptor))
            try scheduler.dispatch()
            for client in [a, b] {
                #expect(client.handler.received.count == count)
                #expect(!ready(client.connection.descriptor))
            }
        }
        #expect(samples.count == 6)
        #expect(
            samples.map(\.wait) == [.runnable, .runnable, .runnable, .runnable, .input, .input])
        #expect(!ready(scheduler.descriptor))
        let replies = try messages(5, opcode: 1)
        for client in [a, b] { #expect(client.receive() == replies) }
        #expect(accounts.used[.output] == 0)
    }

    @Test func incompleteFrameSleepsUntilTheLastByteAndExternalEventsWake() throws {
        let scheduler = try scheduler()
        let client = try Client(scheduler, display: WaylandAccounts())
        let request = try messages(1)
        try client.send(Array(request.dropLast()))
        try scheduler.dispatch()
        #expect(!ready(scheduler.descriptor))
        #expect(client.handler.received.isEmpty)
        client.connection.send(sender: 1, opcode: 0, signature: [.uint], values: [.uint(0)])
        try #require(ready(scheduler.descriptor))
        try scheduler.dispatch()
        #expect(client.receive() == request)
        #expect(!ready(scheduler.descriptor))
        try client.send(Array(request.suffix(1)))
        try scheduler.dispatch()
        #expect(client.handler.received == [0])
        #expect(!ready(scheduler.descriptor))
    }

    @Test func firstFailureEndsDispatchAndPreservesOnlyEarlierEvents() throws {
        let scheduler = try scheduler()
        let accounts = WaylandAccounts()
        let client = try Client(scheduler, display: accounts)
        client.handler.reply = true
        client.handler.stop = true
        try client.send(messages(3))
        try scheduler.dispatch()
        let error = try WireCodec.encode(
            sender: 1, opcode: 0,
            signature: [.object(nullable: false), .uint, .string(nullable: false)],
            values: [.object(1), .uint(1), .string("Stopped")], byteCredit: 4096,
            descriptorCredit: 0)
        let expected = try messages(1, opcode: 1) + error.bytes
        #expect(client.receive() == expected)
        #expect(client.handler.received == [0])
        #expect(client.connection.end == .protocolError)
        #expect(client.connection.descriptor == -1)
        #expect(accounts.used.values.allSatisfy { $0 == 0 })
        #expect(!ready(scheduler.descriptor))
    }
}

extension WaylandResourceOwnershipTests {
    @Test func stalledReaderSleepsAndResumesWithTheSameBytes() throws {
        let scheduler = try scheduler()
        let accounts = WaylandAccounts()
        let stalled = try Client(scheduler, display: accounts)
        let healthy = try Client(scheduler, display: accounts)
        var size: Int32 = 1024
        try #require(
            unsafe setsockopt(
                stalled.connection.descriptor, SOL_SOCKET, SO_SNDBUF,
                &size, socklen_t(MemoryLayout<Int32>.size)) == 0)
        var expected: [UInt8] = []
        for i in 0..<8 {
            let payload = [UInt8](repeating: UInt8(i), count: 4000)
            let values: [WireValue] = [.array(payload)]
            let batch = try WireCodec.encode(
                sender: 1, opcode: 2, signature: [.array],
                values: values, byteCredit: 4096, descriptorCredit: 0)
            expected += batch.bytes
            stalled.connection.send(sender: 1, opcode: 2, signature: [.array], values: values)
        }
        try scheduler.dispatch()
        try #require(stalled.connection.wantsWrite)
        #expect(!ready(scheduler.descriptor))
        try healthy.send(messages(1))
        try scheduler.dispatch()
        #expect(healthy.handler.received == [0])
        var observed: [UInt8] = []
        for _ in 0..<32 {
            observed += stalled.receive()
            if observed.count == expected.count { break }
            if ready(scheduler.descriptor) { try scheduler.dispatch() }
        }
        #expect(observed == expected)
        #expect(!stalled.connection.wantsWrite)
        #expect(accounts.used[.output] == 0)
        #expect(accounts.peak[.output] == 32768)
        #expect(!ready(scheduler.descriptor))
    }

    @Test func aggregateExhaustionRejectsOnlyTheOriginAndReleasesCapacity() throws {
        let scheduler = try scheduler()
        let accounts = WaylandAccounts(limits: [.output: 4096])
        let first = try Client(scheduler, display: accounts)
        let second = try Client(scheduler, display: accounts)
        first.connection.send(sender: 1, opcode: 0, signature: [.uint], values: [.uint(0)])
        second.connection.send(sender: 1, opcode: 0, signature: [.uint], values: [.uint(0)])
        #expect(second.connection.end == .capacity)
        try scheduler.dispatch()
        #expect(first.connection.end == nil)
        #expect(second.connection.descriptor == -1)
        let expected = try messages(1)
        #expect(first.receive() == expected)
        #expect(accounts.used[.output] == 0)
        let replacement = try Client(scheduler, display: accounts)
        replacement.connection.send(sender: 1, opcode: 0, signature: [.uint], values: [.uint(0)])
        try scheduler.dispatch()
        #expect(replacement.receive() == expected)
        #expect(accounts.peak[.output] == 4096)
    }

    @Test func partialEOFAndMissingRightsDoNotLeakIntoAnotherClient() throws {
        let scheduler = try scheduler()
        let accounts = WaylandAccounts()
        let partial = try Client(scheduler, display: accounts)
        let missing = try Client(scheduler, display: accounts)
        let healthy = try Client(scheduler, display: accounts)
        try partial.send(Array(try messages(1).prefix(7)))
        try #require(shutdown(partial.peer.rawValue, Int32(SHUT_WR)) == 0)
        let request = try WireCodec.encode(
            sender: 1, opcode: 1, signature: [.descriptor],
            values: [.descriptor(0)], byteCredit: 8, descriptorCredit: 1)
        try missing.send(request.bytes)
        try healthy.send(messages(1))
        try scheduler.dispatch()
        #expect(partial.connection.end == .wire(.truncated))
        #expect(missing.connection.end == .wire(.missingDescriptor))
        #expect(healthy.handler.received == [0])
        #expect(accounts.used[.connections] == 1)
        #expect(!ready(scheduler.descriptor))
    }
}
