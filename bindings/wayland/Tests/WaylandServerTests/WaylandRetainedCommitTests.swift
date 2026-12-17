import Dispatch
import Glibc
import Testing
import WaylandServerDispatch
import WaylandWire
@testable import WaylandServer

extension WaylandResourceOwnershipTests {
    /// A synchronized child caches commits until its parent commits. The
    /// fixture presents to an in-memory target, with one callback per use.
    @MainActor private final class Surface: WaylandResourceOwnerLifetime {
        struct Commit {
            let serial: UInt32
            let callback: WaylandObjectIdentity?
            let charges: [WaylandCharge]
            let children: [Commit]
            let read: WaylandShmRead?

            @MainActor var ready: Bool {
                (read?.isReady ?? true) && children.allSatisfy { $0.ready }
            }
        }

        private var pending: WaylandObjectIdentity?
        private var callbackCharge: WaylandCharge?
        var nextRead: WaylandShmRead?
        private var cached: [Commit] = []
        private var waiting: [Commit] = []
        private(set) var firstPixels: [UInt8] = []
        private let child: Surface?
        private let synchronized: Bool
        private(set) var presented: [UInt32] = []

        init(
            _ connection: WaylandServerConnection, id: UInt32, child: Surface? = nil,
            synchronized: Bool = false
        ) throws {
            self.child = child
            self.synchronized = synchronized
            _ = try connection.objects.create(id: id, interface: WlSurfaceServer.self, version: 1) {
                _ in
                WaylandDispatchBox(
                    owner: self, handler: nil,
                    methods: WaylandMethods(
                        signature: { op, _ in
                            switch op {
                            case 0, 6: []
                            case 3: [.newID]
                            default: nil
                            }
                        }, invoke: self.invoke))
            }
        }

        func willDestroyResourceOwner() {
            pending = nil
            callbackCharge = nil
            cached = []
            nextRead = nil
            waiting = []
        }

        private func invoke(
            _ connection: WaylandServerConnection, _ key: WaylandObjectIdentity,
            _ request: consuming WaylandInputQueue.Request
        ) {
            switch request.header.opcode {
            case 0: key.destroy()
            case 3:
                guard case .newID(let id) = request.values.first, pending == nil,
                    let charge = WaylandCharge(connection.accounts, .callbacks)
                else { connection.fail(.capacity); return }
                do {
                    pending = try connection.objects.create(
                        id: id, interface: WlCallbackServer.self, version: 1
                    ) { identity in
                        WaylandDispatchBox(owner: identity, handler: nil)
                    }
                    callbackCharge = charge
                } catch { connection.fail(.protocolError) }
            case 6:
                guard let commit = WaylandCharge(connection.accounts, .commits),
                    let feedback = WaylandCharge(connection.accounts, .feedback),
                    let bytes = WaylandCharge(connection.accounts, .payloadBytes, 4)
                else { connection.fail(.capacity); return }
                let state = Commit(
                    serial: key.id, callback: pending,
                    charges: [commit, feedback, bytes] + [callbackCharge].compactMap { $0 },
                    children: child?.cached ?? [], read: nextRead)
                nextRead = nil
                child?.cached = []
                pending = nil
                callbackCharge = nil
                if synchronized {
                    cached.append(state)
                } else {
                    waiting.append(state)
                    latch(connection)
                }
            default: connection.fail(.protocolError)
            }
        }

        func latch(_ connection: WaylandServerConnection) {
            while waiting.first?.ready == true { present(waiting.removeFirst(), to: connection) }
        }

        private func present(_ commit: Commit, to connection: WaylandServerConnection) {
            for state in commit.children { present(state, to: connection) }
            if let pixel = commit.read?.withPixels({ $0[0] }) { firstPixels.append(pixel) }
            presented.append(commit.serial)
            if let callback = commit.callback {
                connection.send(
                    sender: callback.id, opcode: 0, signature: [.uint],
                    values: [.uint(commit.serial)])
                callback.destroy()
            }
        }
    }

    private func submit(_ surface: UInt32, callback: UInt32) throws -> [UInt8] {
        try frame(surface, 3, [.newID], [.newID(callback)]) + frame(surface, 6, [], [])
    }

    private func answer(_ surface: UInt32, callback: UInt32) throws -> [UInt8] {
        try frame(callback, 0, [.uint], [.uint(surface)]) + frame(1, 1, [.uint], [.uint(callback)])
    }

    @Test func nestedCommitKeepsItsChargesAndCallbackUntilTheRootPresents() throws {
        var limits = WaylandScheduler.Limits()
        limits.turn = .seconds(1)
        let scheduler = try #require(WaylandScheduler(limits: limits))
        let display = WaylandAccounts()
        let peer = try Client(scheduler, display: display)
        let leaf = try Surface(peer.connection, id: 2, synchronized: true)
        let parent = try Surface(peer.connection, id: 3, child: leaf, synchronized: true)
        let root = try Surface(peer.connection, id: 4, child: parent)
        try peer.send(submit(2, callback: 5) + submit(3, callback: 6))
        try scheduler.dispatch()
        #expect(peer.receive().isEmpty)
        #expect(display.used[.commits] == 2)
        #expect(display.used[.callbacks] == 2)
        #expect(display.used[.payloadBytes] == 8)
        try peer.send(submit(4, callback: 7))
        try scheduler.dispatch()
        #expect(root.presented == [2, 3, 4])
        let expected = try answer(2, callback: 5) + answer(3, callback: 6) + answer(4, callback: 7)
        #expect(peer.receive() == expected)
        for item: WaylandAccounts.Item in [.commits, .feedback, .callbacks, .payloadBytes] {
            #expect(display.used[item] == 0)
        }
    }

    @Test(
        arguments: [WaylandAccounts.Item.callbacks, .commits, .feedback, .payloadBytes],
        [true, false])
    func stalledSubsurfaceCannotPreventIndependentPresentation(
        item: WaylandAccounts.Item, aggregate: Bool
    ) throws {
        var limits = WaylandScheduler.Limits()
        limits.turn = .seconds(1)
        limits.round = .seconds(2)
        let scheduler = try #require(WaylandScheduler(limits: limits))
        let threshold = item == .payloadBytes ? 8 : 2
        let display = WaylandAccounts(limits: aggregate ? [item: threshold] : [:])
        let blocked = try Client(
            scheduler, display: display, limits: aggregate ? [:] : [item: threshold])
        let healthy = try Client(scheduler, display: display)
        _ = try Surface(blocked.connection, id: 2, synchronized: true)
        let other = try Surface(healthy.connection, id: 2)
        try blocked.send(submit(2, callback: 3) + submit(2, callback: 4))
        try scheduler.dispatch()
        #expect(display.used[item] == threshold)
        try blocked.send(submit(2, callback: 5))
        try scheduler.dispatch()
        #expect(blocked.connection.end == .capacity)
        #expect(display.used[item] == 0)
        try healthy.send(submit(2, callback: 3))
        try scheduler.dispatch()
        #expect(other.presented == [2])
        let expected = try answer(2, callback: 3)
        #expect(healthy.receive() == expected)
        #expect(display.used[item] == 0)
    }
}

extension WaylandResourceOwnershipTests {
    @MainActor private final class Offers: WaylandResourceOwnerLifetime {
        @MainActor final class Transfer {
            let charge: WaylandCharge
            let fd: WaylandOwnedFileDescriptor
            init(_ charge: WaylandCharge, _ fd: consuming WaylandOwnedFileDescriptor) {
                self.charge = charge
                self.fd = fd
            }
        }
        var pending: [Transfer] = []
        func willDestroyResourceOwner() { pending = [] }

        func receive(
            _ connection: WaylandServerConnection, _ key: WaylandObjectIdentity,
            _ request: consuming WaylandInputQueue.Request
        ) {
            guard let charge = WaylandCharge(connection.accounts, .transfers),
                let fd = request.rights.take()
            else { connection.fail(.capacity); return }
            pending.append(Transfer(charge, fd))
        }
    }

    @Test(arguments: [true, false])
    func queuedTransfersReleaseDescriptorsAndCreditAtFinalUse(aggregate: Bool) throws {
        var limits = WaylandScheduler.Limits()
        limits.turn = .seconds(1)
        limits.round = .seconds(2)
        let scheduler = try #require(WaylandScheduler(limits: limits))
        let display = WaylandAccounts(limits: aggregate ? [.transfers: 2] : [:])
        let peer = try Client(
            scheduler, display: display, limits: aggregate ? [:] : [.transfers: 2])
        let healthy = try Client(scheduler, display: display)
        let other = try Surface(healthy.connection, id: 2)
        let offers = Offers()
        _ = try peer.connection.objects.create(id: 2, interface: WlDataOfferServer.self, version: 1)
        { _ in
            WaylandDispatchBox(
                owner: offers, handler: nil,
                methods: WaylandMethods(
                    signature: { op, _ in op == 1 ? [.string(nullable: false), .descriptor] : nil },
                    invoke: offers.receive))
        }
        let request = try WireCodec.encode(
            sender: 2, opcode: 1, signature: [.string(nullable: false), .descriptor],
            values: [.string("text/plain"), .descriptor(0)], byteCredit: 4096, descriptorCredit: 1)
        var witnesses: [Int32] = []
        defer { for fd in witnesses { _ = close(fd) } }
        var inFlight: Offers.Transfer?
        for index in 0..<3 {
            var pair: [Int32] = [-1, -1]
            try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &pair) == 0)
            witnesses.append(pair[0])
            var rights = WaylandRights()
            rights.append(WaylandOwnedFileDescriptor(pair[1]))
            let result = WaylandSocket.send(
                peer.peer.rawValue, bytes: request.bytes[...], rights: rights)
            try #require(result == .progress(request.bytes.count))
            try scheduler.dispatch()
            if index == 1 {
                try #require(offers.pending.count == 2)
                inFlight = offers.pending.removeFirst()
            }
        }
        #expect(peer.connection.end == .capacity)
        #expect(display.used[.transfers] == 1)
        #expect(inFlight != nil)
        var byte: UInt8 = 0
        #expect(unsafe recv(witnesses[0], &byte, 1, Int32(MSG_DONTWAIT)) == -1)
        try healthy.send(submit(2, callback: 3))
        try scheduler.dispatch()
        #expect(other.presented == [2])
        inFlight = nil
        for fd in witnesses { #expect(unsafe recv(fd, &byte, 1, Int32(MSG_DONTWAIT)) == 0) }
        #expect(display.used[.transfers] == 0)
    }
}

extension WaylandResourceOwnershipTests {
    @Test func aDelayedCopyCannotMonopolizeTheLastWorkerOrServiceRound() async throws {
        var limits = WaylandScheduler.Limits()
        limits.requests = 1
        let scheduler = try #require(WaylandScheduler(limits: limits))
        scheduler.configureCopyWorkers(2)
        let workers = try #require(scheduler.shmWorkers())
        let display = WaylandAccounts()
        let slow = try Client(scheduler, display: display)
        let fast = try Client(scheduler, display: display)
        let foreground = try Surface(fast.connection, id: 2)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        var completed: [Int] = []
        for id in 0..<3 {
            let ticket = workers.submit(
                accounts: id < 2 ? slow.connection.accounts : fast.connection.accounts,
                bytes: 4,
                work: { _ in
                    if id == 0 { gate.wait() }
                    return .success([0, 1, 2, 3])
                }, finish: { _ in completed.append(id) })
            try #require(ticket != nil)
        }
        try fast.send(submit(2, callback: 3))
        let deadline = ContinuousClock.now + .seconds(3)
        while (completed.isEmpty || foreground.presented.isEmpty) && ContinuousClock.now < deadline
        {
            try scheduler.dispatch(until: .now)
            await Task.yield()
        }
        #expect(completed == [2])
        #expect(foreground.presented == [2])
        gate.signal()
        while display.used[.operations] > 0 && ContinuousClock.now < deadline {
            try scheduler.dispatch(until: .now)
            await Task.yield()
        }
        #expect(completed == [2, 0, 1])
        #expect(display.used[.operations] == 0)
        #expect(display.used[.snapshots] == 0)
    }

    @Test(arguments: [false, true])
    func disconnectDuringShmCaptureRetiresAfterWriteWhilePeerPresents(splitReply: Bool) throws {
        var limits = WaylandScheduler.Limits()
        // Force the callback and delete_id into separate scheduler turns.
        if splitReply { limits.writeBytes = 12 }
        let scheduler = try #require(WaylandScheduler(limits: limits))
        let workers = try #require(scheduler.shmWorkers())
        let display = WaylandAccounts()
        let slow = try Client(scheduler, display: display)
        let healthy = try Client(scheduler, display: display)
        let other = try Surface(healthy.connection, id: 2)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        var delivered = false
        var retired = 0
        let fd = unsafe memfd_create("shm-disconnect", UInt32(MFD_CLOEXEC))
        try #require(fd >= 0)
        let witness = dup(fd)
        try #require(witness >= 0)
        defer { _ = close(witness) }
        do {
            let accounts = slow.connection.accounts
            let pool = try ShmPool(
                accounts: accounts, descriptor: WaylandOwnedFileDescriptor(fd), size: 4)
            try #require(ftruncate(fd, 4) == 0)
            let layout = try ShmLayout(
                format: 1, offset: 0, width: 1, height: 1, stride: 4, extent: 4)
            let active = workers.submit(
                accounts: accounts, bytes: 4, pool: pool, retire: { retired += 1 },
                work: { [file = pool.file] _ in
                    _ = gate.wait(timeout: .now() + 5)
                    do throws(ShmFailure) {
                        try file.capture(layout, pixels: [1, 2, 3, 4])
                        return .success([])
                    } catch { return .failure(error) }
                }, finish: { _ in delivered = true })
            try #require(active != nil)
            let buffer = try ShmBuffer(
                pool: pool, format: 1, offset: 0, width: 1, height: 1, stride: 4)
            let queued = buffer.capture(
                on: workers, pixels: [5, 6, 7, 8], retire: { retired += 1 }
            ) { _ in delivered = true }
            try #require(queued != nil)
        }
        try #require(shutdown(slow.peer.rawValue, Int32(SHUT_RDWR)) == 0)
        try healthy.send(submit(2, callback: 3))
        let expected = try answer(2, callback: 3)
        var received: [UInt8] = []
        let deadline = ContinuousClock.now + .seconds(3)
        while (slow.connection.end == nil || received.count < expected.count)
            && ContinuousClock.now < deadline
        {
            try scheduler.dispatch()
            received += healthy.receive()
        }
        #expect(other.presented == [2])
        #expect(received == expected)
        #expect(retired == 1)
        #expect(display.used[.operations] == 1)
        #expect(display.used[.snapshots] == 4)
        #expect(display.used[.pools] == 4)
        #expect(display.used[.rights] == 1)
        gate.signal()
        while retired < 2 && ContinuousClock.now < deadline {
            try scheduler.dispatch()
            usleep(100)
        }
        #expect(retired == 2)
        #expect(!delivered)
        var pixels = [UInt8](repeating: 0, count: 4)
        let count = unsafe pread(witness, &pixels, 4, 0)
        #expect(count == 4)
        #expect(pixels == [1, 2, 3, 4])
        for item: WaylandAccounts.Item in [.operations, .snapshots, .pools, .rights] {
            #expect(display.used[item] == 0)
        }
    }
}

extension WaylandResourceOwnershipTests {
    @Test func synchronizedSnapshotHoldsTheRootAndLaterStateUntilDelivery() throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let client = try Client(scheduler, display: WaylandAccounts())
        let connection = client.connection
        let accounts = connection.accounts
        let child = try Surface(connection, id: 2, synchronized: true)
        let root = try Surface(connection, id: 3, child: child)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let preceding = workers.submit(
            accounts: accounts, bytes: 0,
            work: { _ in
                _ = gate.wait(timeout: .now() + 5)
                return .success([])
            }, finish: { _ in })
        try #require(preceding != nil)
        var releases = 0
        do {
            let fd = unsafe memfd_create("shm-synchronized", UInt32(MFD_CLOEXEC))
            try #require(fd >= 0)
            let pool = try ShmPool(
                accounts: accounts, descriptor: WaylandOwnedFileDescriptor(fd), size: 4)
            var pixel: UInt32 = 42
            let written = unsafe write(fd, &pixel, 4)
            try #require(written == 4)
            let buffer = try ShmBuffer(
                pool: pool, format: 1, offset: 0, width: 1, height: 1, stride: 4)
            child.nextRead = WaylandShmRead(
                buffer: buffer, on: workers, retire: { releases += 1 },
                failed: { _ in Issue.record("Snapshot failed") })
            try #require(child.nextRead != nil)
        }
        try client.send(submit(2, callback: 4) + submit(3, callback: 5) + submit(3, callback: 6))
        let deadline = ContinuousClock.now + .seconds(3)
        while accounts.used[.commits] != 3 && ContinuousClock.now < deadline {
            try scheduler.dispatch()
        }
        #expect(accounts.used[.commits] == 3)
        #expect(root.presented.isEmpty)
        #expect(client.receive().isEmpty)
        #expect(releases == 0)
        gate.signal()
        while releases == 0 && ContinuousClock.now < deadline {
            try scheduler.dispatch()
            usleep(100)
        }
        #expect(releases == 1)
        #expect(accounts.used[.snapshots] == 4)
        #expect(accounts.used[.pools] == 0)
        root.latch(connection)
        try scheduler.dispatch()
        #expect(root.firstPixels == [42])
        #expect(root.presented == [2, 3, 3])
        let expected = try answer(2, callback: 4) + answer(3, callback: 5) + answer(3, callback: 6)
        #expect(client.receive() == expected)
        #expect(workers.snapshots.idleBytes(for: accounts) == 4)
        workers.cancelAll(accounts)
        #expect(accounts.used[.snapshots] == 0)
    }
}
