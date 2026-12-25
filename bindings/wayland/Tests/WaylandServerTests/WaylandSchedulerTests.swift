import Glibc
import Testing
import WaylandServerDispatch
import WaylandWire
@testable import WaylandServer

extension WaylandAccounts {
    /// A file job's charges return to the main actor one by one after its
    /// worker lets go, so waiting for one says nothing of the others.
    fileprivate func holds(anyOf items: Item...) -> Bool {
        items.contains { used[$0] > 0 }
    }
}

@MainActor
extension WaylandResourceOwnershipTests {
    @MainActor final class Handler: WaylandResourceOwnerLifetime {
        var configures: WaylandConfigures<UInt32>?
        func willDestroyResourceOwner() { configures?.reset() }
        var received: [UInt32] = []
        var reply = false
        var stop = false
        var file: ((WaylandInbound<WlDisplayServer>) -> Void)?

        func invoke(
            _ connection: WaylandServerConnection, _ key: WaylandObjectIdentity,
            _ request: consuming WaylandInputQueue.Request
        ) {
            guard case .uint(let sequence) = request.values.first else {
                Issue.record("Unexpected request")
                return
            }
            received.append(sequence)
            if let file {
                self.file = nil
                file(WaylandInbound(connection, key, request))
                return
            }
            if let configures {
                let issued = configures.issue(serial: sequence, make: { sequence }) { value in
                    connection.send(
                        sender: key.id, opcode: 1, signature: [.uint], values: [.uint(value)])
                }
                if !issued { connection.fail(.capacity) }
            }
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

    @MainActor final class Client {
        let connection: WaylandServerConnection
        let peer: WaylandOwnedFileDescriptor
        let handler: Handler

        init(
            _ scheduler: WaylandScheduler, display: WaylandAccounts,
            limits: [WaylandAccounts.Item: Int] = [:], core: Core? = nil
        ) throws {
            var pair: [Int32] = [-1, -1]
            try #require(
                unsafe socketpair(
                    AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0, &pair) == 0)
            peer = WaylandOwnedFileDescriptor(pair[0])
            let adopted = WaylandServerConnection(
                socket: WaylandOwnedFileDescriptor(pair[1]),
                scheduler: scheduler, display: display, slots: WaylandObjectBudget(limit: 32),
                limits: limits)
            connection = try #require(adopted)
            let owner = Handler()
            handler = owner
            if let core { try core.install(connection); return }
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

    @Test func stalledFilePausesOnlyItsOwnerAndRetainsCreditThroughDelivery() async throws {
        let scheduler = try scheduler()
        let display = WaylandAccounts(limits: [.fileJobs: 1, .fileBytes: 8])
        let slow = try Client(scheduler, display: display)
        let fast = try Client(scheduler, display: display)
        var pipeFDs: [Int32] = [-1, -1]
        try #require(unsafe pipe(&pipeFDs) == 0)
        defer { _ = close(pipeFDs[1]) }
        var retained: WaylandCharge?
        slow.handler.file = { frame in
            let accepted = frame.request().readFile(
                WaylandOwnedFileDescriptor(pipeFDs[0]), reserving: 8,
                work: { fd in
                    var byte: UInt8 = 0
                    return unsafe read(fd, &byte, 1) == 1 ? byte : 0
                },
                finish: { _, byte, charge in
                    #expect(byte == 42)
                    #expect(display.used[.fileJobs] == 1)
                    retained = charge
                })
            #expect(accepted)
        }
        try slow.send(messages(2))
        try scheduler.dispatch()
        #expect(slow.handler.received == [0])
        #expect(display.used[.fileJobs] == 1)
        #expect(display.used[.rights] == 1)
        #expect(display.used[.fileBytes] == 8)
        fast.handler.file = { frame in
            let accepted = frame.request().readFile(
                WaylandOwnedFileDescriptor(dup(pipeFDs[0])), reserving: 1,
                work: { _ in true }, finish: { _, _, _ in Issue.record("over capacity") })
            #expect(!accepted)
        }
        try slow.send(messages(1))
        try fast.send(messages(2))
        try scheduler.dispatch()
        #expect(fast.handler.received == [0, 1])
        #expect(slow.handler.received == [0])
        #expect(!ready(scheduler.descriptor))
        var byte: UInt8 = 42
        try #require(unsafe write(pipeFDs[1], &byte, 1) == 1)
        let deadline = ContinuousClock.now + .seconds(3)
        while (slow.handler.received.count < 3 || display.holds(anyOf: .fileJobs, .rights))
            && ContinuousClock.now < deadline
        {
            try scheduler.dispatch()
            await Task.yield()
        }
        #expect(slow.handler.received == [0, 1, 0])
        #expect(display.used[.fileJobs] == 0)
        #expect(display.used[.rights] == 0)
        #expect(retained != nil)
        #expect(display.used[.fileBytes] == 8)
        retained = nil
        #expect(display.used[.fileBytes] == 0)
    }

    enum Cancellation: CaseIterable { case disconnect, expiry, shutdown }

    @Test(arguments: Cancellation.allCases)
    func cancellationDoesNotRecycleWorkerCredit(_ reason: Cancellation) async throws {
        var reactor: WaylandScheduler? = try scheduler()
        let display = WaylandAccounts()
        let client = try Client(#require(reactor), display: display)
        var pipeFDs: [Int32] = [-1, -1]
        try #require(unsafe pipe(&pipeFDs) == 0)
        defer { _ = close(pipeFDs[1]) }
        client.handler.file = { frame in
            let accepted = frame.request().readFile(
                WaylandOwnedFileDescriptor(pipeFDs[0]), reserving: 4,
                work: { fd in
                    var byte: UInt8 = 0
                    return unsafe read(fd, &byte, 1)
                }, finish: { _, _, _ in Issue.record("disconnected delivery") })
            #expect(accepted)
        }
        try client.send(messages(2))
        try reactor?.dispatch()
        switch reason {
        case .disconnect:
            try #require(shutdown(client.peer.rawValue, Int32(SHUT_RDWR)) == 0)
            try reactor?.dispatch()
            #expect(client.connection.end == .peer)
        case .expiry:
            // Exercise the actual timerfd with the read still blocked.
            let limit = ContinuousClock.now + .seconds(8)
            while client.connection.end == nil && ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(20))
                try reactor?.dispatch()
            }
            #expect(client.connection.end == .capacity)
        case .shutdown:
            weak let released = reactor
            reactor = nil
            #expect(released == nil)
        }
        #expect(display.used[.fileJobs] == 1)
        #expect(display.used[.fileBytes] == 4)
        var byte: UInt8 = 1
        try #require(unsafe write(pipeFDs[1], &byte, 1) == 1)
        let deadline = ContinuousClock.now + .seconds(3)
        while display.holds(anyOf: .fileJobs, .fileBytes, .rights)
            && ContinuousClock.now < deadline
        {
            try reactor?.dispatch()
            await Task.yield()
        }
        #expect(client.handler.received == [0])
        #expect(display.used[.fileJobs] == 0)
        #expect(display.used[.fileBytes] == 0)
        #expect(display.used[.rights] == 0)
    }

    @Test func queuedFileResultsStayChargedAndCannotReachReusedIDs() async throws {
        let scheduler = try scheduler()
        let display = WaylandAccounts()
        let clients = try (0..<3).map { _ in try Client(scheduler, display: display) }
        var accepted: [Bool] = []
        var completed: [UInt32] = []
        var gates: [Int32] = []
        defer { for gate in gates where gate >= 0 { close(gate) } }
        for (index, client) in clients.enumerated() {
            let methods = WaylandMethods(WlCallbackServer.self, signature: { _, _ in [] }) {
                frame in
                var pair: [Int32] = [-1, -1]
                try #require(unsafe pipe(&pair) == 0)
                gates.append(pair[1])
                let result = frame.request().readFile(
                    WaylandOwnedFileDescriptor(pair[0]), reserving: 32 << 20, ordered: false,
                    work: { fd in
                        var byte: UInt8 = 0
                        return unsafe read(fd, &byte, 1) == 1
                    },
                    finish: { _, success, _ in
                        #expect(success)
                        completed.append(UInt32(index))
                    })
                accepted.append(result)
            }
            _ = try client.connection.objects.create(
                id: 2, interface: WlCallbackServer.self, version: 1
            ) {
                WaylandDispatchBox(owner: $0, handler: nil, methods: methods)
            }
        }
        let message = try frame(2, 0, [], [])
        try clients[0].send(message + message)
        try scheduler.dispatch()
        try clients[0].send(message)
        try scheduler.dispatch()
        #expect(accepted == [true, true, false])
        try clients[1].send(message + message)
        try scheduler.dispatch()
        try clients[2].send(message)
        try scheduler.dispatch()
        try #require(accepted == [true, true, false, true, true, false])
        #expect(display.used[.fileJobs] == 4)
        #expect(display.used[.fileBytes] == 128 << 20)
        let table = clients[0].connection.objects
        let original = try #require(table.identity(2))
        try #require(original.destroy())
        let replacement = try table.create(id: 2, interface: WlCallbackServer.self, version: 1) {
            WaylandDispatchBox(owner: $0, handler: nil)
        }
        for i in [4, 3, 1, 0] {
            var value: UInt8 = 1
            try #require(unsafe write(gates[i], &value, 1) == 1)
            close(gates[i])
            gates[i] = -1
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while !ready(scheduler.descriptor) && ContinuousClock.now < deadline { await Task.yield() }
        #expect(display.used[.fileJobs] == 4)
        #expect(completed.isEmpty)
        while display.holds(anyOf: .fileJobs, .fileBytes, .rights)
            && ContinuousClock.now < deadline
        {
            try scheduler.dispatch()
            await Task.yield()
        }
        #expect(replacement.isLive)
        #expect(completed == [1, 1])
        #expect(display.used[.fileJobs] == 0)
        #expect(display.used[.fileBytes] == 0)
        #expect(display.used[.rights] == 0)
    }

    @Test func publishingDuringServiceArmsOneLaterTurnAndRemovalRevokesTheToken() throws {
        @MainActor final class Source: WaylandScheduler.Source {
            let descriptor: Int32
            var wantsWrite: Bool { false }
            var turns = 0
            var removals = 0
            var duringService: () -> Void = {}

            init(_ descriptor: Int32) { self.descriptor = descriptor }

            func service(readable: Bool, writable: Bool, turn: inout WaylandScheduler.Turn)
                -> WaylandScheduler.Wait
            {
                turns += 1
                duringService()
                return .input
            }

            func removed() { removals += 1 }
        }

        let scheduler = try scheduler()
        var pair: [Int32] = [-1, -1]
        try #require(
            unsafe socketpair(
                AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0, &pair) == 0)
        let fd = pair[0]
        defer {
            close(fd)
            close(pair[1])
        }
        let first = Source(fd)
        let token = try #require(scheduler.add(first))
        first.duringService = { [weak scheduler] in
            do {
                try scheduler?.schedule(token)
                try scheduler?.schedule(token)
                try scheduler?.dispatch()
            } catch { Issue.record("could not reschedule: \(error)") }
        }
        try scheduler.schedule(token)
        try scheduler.dispatch()
        #expect(first.turns == 1)
        try #require(ready(scheduler.descriptor))
        first.duringService = { [weak scheduler] in
            scheduler?.remove(token)
        }
        try scheduler.dispatch()
        #expect(first.turns == 2 && first.removals == 1)
        let next = Source(fd)
        let replacement = try #require(scheduler.add(next))
        try scheduler.schedule(token)
        #expect(!ready(scheduler.descriptor))
        try scheduler.schedule(replacement)
        try scheduler.dispatch()
        #expect(next.turns == 1)
        #expect(!ready(scheduler.descriptor))
        scheduler.remove(replacement)
    }

    @Test func aDeadlineResumesTheSameRoundBeforeNewArrivals() throws {
        let scheduler = try scheduler()
        let display = WaylandAccounts()
        let clients = try (0..<3).map { _ in try Client(scheduler, display: display) }
        var turns: [WaylandScheduler.Observation] = []
        scheduler.observe = { turns.append($0) }
        for client in clients.prefix(2) { try client.send(messages(6)) }

        // Even an overdue output permits one turn, then regains control.
        try scheduler.dispatch(until: .now)
        try #require(turns.count == 1)
        try clients[2].send(messages(6))
        try scheduler.dispatch()
        try #require(turns.count == 2)
        #expect(turns[0].round == turns[1].round)
        #expect(turns[0].token != turns[1].token)
        #expect(clients.map { $0.handler.received.count } == [2, 2, 0])

        for _ in 0..<3 {
            try #require(ready(scheduler.descriptor))
            try scheduler.dispatch(until: .now)
        }
        #expect(Set(turns.dropFirst(2).map(\.token)).count == 3)
        #expect(Set(turns.dropFirst(2).map(\.round)) == [turns[0].round + 1])
        #expect(clients.map { $0.handler.received.count } == [4, 4, 2])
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

extension WaylandResourceOwnershipTests {
    typealias Core = WaylandCore<
        WlDisplayServer, WlRegistryServer, WlFixesServer
    >

    func frame(
        _ sender: UInt32, _ opcode: UInt16, _ kinds: [WireKind], _ values: [WireValue]
    ) throws -> [UInt8] {
        try WireCodec.encode(
            sender: sender, opcode: opcode, signature: kinds, values: values,
            byteCredit: 4096, descriptorCredit: 0
        ).bytes
    }

    private func bind(
        _ registry: UInt32, _ name: UInt32, _ interface: String, _ version: UInt32, _ id: UInt32
    ) throws -> [UInt8] {
        try frame(
            registry, 0, [.uint, .string(nullable: false), .uint, .newID],
            [.uint(name), .string(interface), .uint(version), .newID(id)])
    }

    private func registry(_ connection: WaylandServerConnection, _ id: UInt32) throws
        -> WaylandServerRegistry
    {
        let key = try #require(connection.objects.identity(id))
        return try #require(
            connection.objects.owner(
                key, interface: WlRegistryServer.self, since: 1, as: WaylandServerRegistry.self))
    }

    @Test func twoRegistriesRetireIndependentlyAcrossRacingBinds() throws {
        let scheduler = try scheduler()
        let core = Core(serial: UInt32.max)
        #expect(core.nextSerial() == 0)
        let accounts = WaylandAccounts()
        let peer = try Client(scheduler, display: accounts, core: core)
        let directory = core.directory
        var liveBinds = 0
        var inertBinds = 0
        let inert = WaylandGlobalBinding(WlOutputServer.self, version: 4) {
            connection, id, version in
            inertBinds += 1
            _ = try connection.objects.create(
                id: id, interface: WlOutputServer.self, version: version
            ) { key in
                WaylandDispatchBox(owner: key, handler: nil)
            }
        }
        let live = WaylandGlobalBinding(WlOutputServer.self, version: 4) { _, _, _ in liveBinds += 1
        }
        for name: UInt32 in 2...4 { #expect(directory.publish(live, retired: inert) == name) }
        try peer.send(frame(1, 1, [.newID], [.newID(2)]) + frame(1, 1, [.newID], [.newID(3)]))
        try scheduler.dispatch()
        let first = try registry(peer.connection, 2)
        let second = try registry(peer.connection, 3)
        #expect(accounts.used[.advertisements] == 8)
        _ = peer.receive()
        for name: UInt32 in [2, 4, 3, 3] { directory.withdraw(name) }
        try scheduler.dispatch()
        var expected: [UInt32: [UInt32]] = [:]
        var removals = peer.receive()[...]
        while !removals.isEmpty {
            let header = try #require(try WireHeader.parse(removals.span))
            let payload = Array(removals.prefix(header.size))
            let values = try WireCodec.decode(
                payload.span, signature: [.uint], availableRights: 0)
            if case .uint(let name) = values.first {
                expected[header.sender, default: []].append(name)
            }
            removals = removals.dropFirst(header.size)
        }
        #expect(expected == [2: [2, 4, 3], 3: [2, 4, 3]])
        #expect(first.rangeCount == 1)
        #expect(second.rangeCount == 1)
        let ack = try frame(4, 2, [.object(nullable: false), .uint], [.object(2), .uint(3)])
        try peer.send(bind(2, 1, "wl_fixes", 2, 4) + ack)
        try scheduler.dispatch()
        #expect(first.rangeCount == 2)
        #expect(second.rangeCount == 1)
        #expect(accounts.used[.advertisements] == 7)
        try peer.send(
            bind(3, 3, "wl_output", 3, 5) + frame(4, 1, [.object(nullable: false)], [.object(3)]))
        try scheduler.dispatch()
        #expect(inertBinds == 1)
        #expect(liveBinds == 0)
        #expect(accounts.used[.advertisements] == 3)
        #expect(accounts.used[.registries] == 1)
        let deleted = try frame(1, 1, [.uint], [.uint(3)])
        #expect(peer.receive() == deleted)
        try peer.send(ack)
        try scheduler.dispatch()
        #expect(peer.connection.end == .protocolError)
        let error = try frame(
            1, 0, [.object(nullable: false), .uint, .string(nullable: false)],
            [.object(4), .uint(0), .string("Invalid removal acknowledgement")])
        #expect(peer.receive() == error)
        #expect(accounts.used.values.allSatisfy { $0 == 0 })
    }

    @Test(arguments: [UInt32(0), 3, .max])
    func invalidGlobalVersionsFailBeforeConstruction(version: UInt32) throws {
        let scheduler = try scheduler()
        let peer = try Client(scheduler, display: WaylandAccounts(), core: Core())
        try peer.send(frame(1, 1, [.newID], [.newID(2)]) + bind(2, 1, "wl_fixes", version, 3))
        try scheduler.dispatch()
        #expect(peer.connection.end == .protocolError)
    }
}

extension WaylandResourceOwnershipTests {
    @Test func hiddenAndRevokedGlobalsCannotBindEvenWithGuessedNames() throws {
        let scheduler = try scheduler()
        let core = Core()
        let accounts = WaylandAccounts()
        let hidden = try Client(scheduler, display: accounts, core: core)
        let revoked = try Client(scheduler, display: accounts, core: core)
        let id = hidden.connection.client
        core.directory.visible = { client, _ in client != id }
        let request = try frame(1, 1, [.newID], [.newID(2)])
        try hidden.send(request)
        try revoked.send(request)
        try scheduler.dispatch()
        #expect(hidden.receive().isEmpty)
        #expect(!revoked.receive().isEmpty)
        core.directory.visible = { client, _ in client == id }
        let binding = try bind(2, 1, "wl_fixes", 2, 3)
        try hidden.send(binding)
        try revoked.send(binding)
        try scheduler.dispatch()
        #expect(hidden.connection.end == .protocolError)
        #expect(revoked.connection.end == .protocolError)
        #expect(accounts.used.values.allSatisfy { $0 == 0 })
    }

    @Test func legacyRegistryCannotRetainUnboundedHistory() throws {
        let scheduler = try scheduler()
        let core = Core()
        let accounts = WaylandAccounts()
        let legacy = try Client(
            scheduler, display: accounts, limits: [.advertisements: 4], core: core)
        let healthy = try Client(scheduler, display: accounts, core: core)
        try legacy.send(frame(1, 1, [.newID], [.newID(2)]))
        try scheduler.dispatch()
        _ = legacy.receive()
        let inert = WaylandGlobalBinding(WlOutputServer.self, version: 4) { _, _, _ in }
        for _ in 0..<3 {
            let name = try #require(core.directory.publish(inert, retired: inert))
            core.directory.withdraw(name)
            try scheduler.dispatch()
            _ = legacy.receive()
        }
        #expect(legacy.connection.end == nil)
        #expect(accounts.used[.advertisements] == 4)
        let retained = try registry(legacy.connection, 2)
        #expect(retained.rangeCount == 1)
        _ = core.directory.publish(inert, retired: inert)
        try healthy.send(frame(1, 0, [.newID], [.newID(2)]))
        try scheduler.dispatch()
        #expect(legacy.connection.end == .capacity)
        #expect(accounts.used[.advertisements] == 0)
        #expect(retained.rangeCount == 0)
        let reply = try frame(2, 0, [.uint], [.uint(0)]) + frame(1, 1, [.uint], [.uint(2)])
        #expect(healthy.receive() == reply)
    }
}

extension WaylandResourceOwnershipTests {
    @Test func filteredAnnouncementsPreserveOrderAcrossBatchBoundaries() throws {
        let scheduler = try scheduler()
        let core = Core()
        let accounts = WaylandAccounts()
        let peer = try Client(scheduler, display: accounts, core: core)
        let shown = WaylandGlobalBinding(WlOutputServer.self, version: 4) { _, _, _ in }
        let hidden = WaylandGlobalBinding(WlSeatServer.self, version: 1) { _, _, _ in }
        core.directory.visible = { _, interface in interface == "wl_output" }
        var expected: [UInt8] = []
        for name: UInt32 in 2...34 {
            let binding = name.isMultiple(of: 2) ? shown : hidden
            let published = core.directory.publish(binding, retired: binding)
            try #require(published == name)
            if binding === shown {
                expected += try frame(
                    2, 0, [.uint, .string(nullable: false), .uint],
                    [.uint(name), .string("wl_output"), .uint(4)])
            }
        }
        try peer.send(frame(1, 1, [.newID], [.newID(2)]) + frame(1, 0, [.newID], [.newID(3)]))
        try scheduler.dispatch()
        expected += try frame(3, 0, [.uint], [.uint(0)]) + frame(1, 1, [.uint], [.uint(3)])
        #expect(peer.receive() == expected)
        #expect(accounts.used[.advertisements] == 17)
        core.directory.withdraw(15)
        core.directory.withdraw(16)
        try scheduler.dispatch()
        let removed = try frame(2, 1, [.uint], [.uint(16)])
        #expect(peer.receive() == removed)
    }

    @Test func initialAnnouncementsYieldBeforeSyncAndSkipWithdrawnDevices() throws {
        var limits = WaylandScheduler.Limits()
        limits.operations = 3
        limits.turn = .seconds(1)
        let scheduler = try #require(WaylandScheduler(limits: limits))
        let core = Core()
        let accounts = WaylandAccounts()
        let peer = try Client(scheduler, display: accounts, core: core)
        let inert = WaylandGlobalBinding(WlOutputServer.self, version: 4) { _, _, _ in }
        for _ in 0..<40 { _ = core.directory.publish(inert, retired: inert) }
        try peer.send(frame(1, 1, [.newID], [.newID(2)]) + frame(1, 0, [.newID], [.newID(3)]))
        try scheduler.dispatch()
        #expect(accounts.used[.advertisements] == 16)
        core.directory.withdraw(32)
        var expected = try frame(
            2, 0, [.uint, .string(nullable: false), .uint],
            [.uint(1), .string("wl_fixes"), .uint(2)])
        for name: UInt32 in 2...41 where name != 32 {
            expected += try frame(
                2, 0, [.uint, .string(nullable: false), .uint],
                [.uint(name), .string("wl_output"), .uint(4)])
        }
        expected += try frame(3, 0, [.uint], [.uint(0)]) + frame(1, 1, [.uint], [.uint(3)])
        var output = peer.receive()
        for _ in 0..<8 where ready(scheduler.descriptor) {
            try scheduler.dispatch()
            output += peer.receive()
        }
        #expect(output == expected)
        #expect(accounts.used[.advertisements] == 40)
        #expect(!ready(scheduler.descriptor))
    }
}

extension WaylandResourceOwnershipTests {
    @Test(arguments: [true, false])
    func readingEveryConfigureWithoutAcknowledgingReachesFiniteCredit(aggregate: Bool) throws {
        let scheduler = try scheduler()
        let display = WaylandAccounts(limits: [.configures: aggregate ? 3 : 12])
        let peer = try Client(
            scheduler, display: display, limits: [.configures: aggregate ? 10 : 3])
        let healthy = try Client(scheduler, display: display)
        peer.handler.configures = WaylandConfigures(accounts: peer.connection.accounts)
        for serial: UInt32 in [.max, 0, 1] {
            try peer.send(frame(1, 0, [.uint], [.uint(serial)]))
            try scheduler.dispatch()
            let reply = try frame(1, 1, [.uint], [.uint(serial)])
            #expect(peer.receive() == reply)
            #expect(display.used[.output] == 0)
        }
        #expect(display.used[.configures] == 3)
        try peer.send(frame(1, 0, [.uint], [.uint(2)]))
        try healthy.send(messages(1))
        try scheduler.dispatch()
        #expect(peer.connection.end == .capacity)
        let terminal = try frame(
            1, 0, [.object(nullable: false), .uint, .string(nullable: false)],
            [.object(1), .uint(2), .string("Resource limit reached")])
        #expect(peer.receive() == terminal)
        #expect(display.used[.configures] == 0)
        #expect(healthy.handler.received == [0])
        #expect(display.peak[.configures] == 3)
    }

    @Test func acknowledgedStateStaysChargedUntilItsCommitIsReleased() throws {
        let display = WaylandAccounts(limits: [.configures: 4])
        let accounts = WaylandAccounts(parent: display)
        let queue = WaylandConfigures<UInt32>(accounts: accounts)
        var emitted: [UInt32] = []
        for serial: UInt32 in [.max - 1, .max, 0, 1] {
            let sent = queue.issue(serial: serial, make: { serial }) { emitted.append($0) }
            #expect(sent)
        }
        #expect(emitted == [.max - 1, .max, 0, 1])
        let rejected = queue.issue(
            serial: 2,
            make: {
                Issue.record("Allocated before admission"); return 2
            }
        ) { _ in Issue.record("Sent beyond limit") }
        #expect(!rejected)
        var held = queue.acknowledge(.max - 1)
        let oldest: UInt32 = try #require(held?.state)
        #expect(oldest == UInt32.max - 1)
        #expect(queue.acknowledge(.max - 1) == nil)
        #expect(display.used[.configures] == 4)
        do {
            let newest = queue.acknowledge(0)
            #expect(newest?.state == 0)
            #expect(queue.acknowledge(.max) == nil)
        }
        #expect(display.used[.configures] == 2)
        queue.reset()
        #expect(display.used[.configures] == 1)
        held = nil
        #expect(display.used[.configures] == 0)
    }

    @Test(arguments: WaylandAccounts.Item.allCases)
    func sharedChargesSurviveOwnershipTransferAndRestoreBothLimits(item: WaylandAccounts.Item)
        throws
    {
        let aggregate = WaylandAccounts(limits: [item: 5])
        let a = WaylandAccounts(parent: aggregate, limits: [item: 3])
        let b = WaylandAccounts(parent: aggregate, limits: [item: 4])
        var first = WaylandCharge(a, item, 3)
        var shared = first
        first = nil
        #expect(shared != nil)
        #expect(WaylandCharge(a, item) == nil)
        var second = WaylandCharge(b, item, 2)
        #expect(second != nil)
        #expect(WaylandCharge(b, item) == nil)
        #expect(aggregate.credit(item) == 0)
        shared = nil
        #expect(aggregate.credit(item) == 3)
        #expect(b.credit(item) == 2)
        second = nil
        #expect(aggregate.credit(item) == 5)
        #expect(aggregate.peak[item] == 5)
    }
}

extension WaylandResourceOwnershipTests {
    @Test func processPressureRefusesRightsButPreservesPlainRequests() throws {
        let descriptors = WaylandDescriptorBudget(reserve: 256) {
            WaylandDescriptorBudget.Sample(soft: 512, open: 256)
        }
        var limits = WaylandScheduler.Limits()
        limits.turn = .seconds(1)
        limits.round = .seconds(2)
        let scheduler = try #require(WaylandScheduler(limits: limits, descriptors: descriptors))
        let accounts = WaylandAccounts()
        let sender = try Client(scheduler, display: accounts)
        let healthy = try Client(scheduler, display: accounts)
        let request = try WireCodec.encode(
            sender: 1, opcode: 1, signature: [.descriptor],
            values: [.descriptor(0)], byteCredit: 8, descriptorCredit: 1)
        var witness: [Int32] = [-1, -1]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &witness) == 0)
        defer { _ = close(witness[0]) }
        do {
            var rights = WaylandRights()
            rights.append(WaylandOwnedFileDescriptor(witness[1]))
            let sent = WaylandSocket.send(
                sender.peer.rawValue, bytes: request.bytes[...], rights: rights)
            try #require(sent == .progress(8))
        }
        try healthy.send(messages(1))
        try scheduler.dispatch()
        #expect(sender.connection.end == .transport(EMSGSIZE))
        #expect(healthy.handler.received == [0])
        var byte: UInt8 = 0
        #expect(unsafe recv(witness[0], &byte, 1, Int32(MSG_DONTWAIT)) == 0)
        #expect(accounts.used[.rights] == 0)
    }

    @Test func descriptorCreditFollowsProcessUseIncludingNonWaylandOwners() {
        let actual = WaylandDescriptorBudget()
        actual.refresh()
        #expect(actual.peak > 0)
        var usage = 253
        let budget = WaylandDescriptorBudget(reserve: 256) {
            WaylandDescriptorBudget.Sample(soft: 512, open: usage)
        }
        budget.refresh()
        #expect(budget.credit(upTo: 64) == 3)
        usage = 257
        budget.refresh()
        #expect(budget.credit(upTo: 64) == 0)
        usage = 220
        #expect(budget.credit(upTo: 64) == 36)
        #expect(budget.peak == 257)
    }
}

extension WaylandResourceOwnershipTests {
    @Test func liveFanoutPreservesExternalEventAndSyncOrderAcrossTurns() throws {
        var limits = WaylandScheduler.Limits()
        limits.operations = 1
        limits.turn = .seconds(1)
        limits.round = .seconds(2)
        let scheduler = try #require(WaylandScheduler(limits: limits))
        let core = Core()
        let accounts = WaylandAccounts()
        let peer = try Client(scheduler, display: accounts, core: core)
        var requests: [UInt8] = []
        for id: UInt32 in 2...21 {
            requests += try frame(1, 1, [.newID], [.newID(id)])
        }
        try peer.send(requests)
        for _ in 0..<96 where ready(scheduler.descriptor) {
            try scheduler.dispatch()
            _ = peer.receive()
        }
        try #require(accounts.used[.registries] == 20)
        let output = WaylandGlobalBinding(WlOutputServer.self, version: 4) { _, _, _ in }
        let name = try #require(core.directory.publish(output, retired: output))
        peer.connection.send(sender: 1, opcode: 1, signature: [.uint], values: [.uint(99)])
        core.directory.withdraw(name)
        try peer.send(frame(1, 0, [.newID], [.newID(22)]))
        try scheduler.dispatch()
        #expect(accounts.used[.advertisements] == 36)
        var observed = peer.receive()
        for _ in 0..<32 where ready(scheduler.descriptor) {
            try scheduler.dispatch()
            observed += peer.receive()
        }
        var expected: [UInt8] = []
        for id: UInt32 in 2...21 {
            expected += try frame(
                id, 0, [.uint, .string(nullable: false), .uint],
                [.uint(name), .string("wl_output"), .uint(4)])
        }
        expected += try frame(1, 1, [.uint], [.uint(99)])
        for id: UInt32 in 2...21 {
            expected += try frame(id, 1, [.uint], [.uint(name)])
        }
        expected += try frame(22, 0, [.uint], [.uint(0)]) + frame(1, 1, [.uint], [.uint(22)])
        #expect(observed == expected)
        #expect(accounts.used[.batches] == 0)
        #expect(accounts.used[.output] == 0)
        #expect(!ready(scheduler.descriptor))
    }
}
