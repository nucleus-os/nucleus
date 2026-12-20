import Dispatch
import Glibc
import Testing
@testable import WaylandServer

/// A supplier that answers when the test says so.
@MainActor
private final class HeldSupplier {
    private var waiting: [(byteCount: Int, answer: @MainActor ((any WaylandShmStorage)?) -> Void)] =
        []
    var sizes: [Int] { waiting.map(\.byteCount) }

    func supply(_ scheduler: WaylandScheduler) {
        scheduler.shmStorage = WaylandShmStorageSupplier { [self] in waiting.append(($0, $1)) }
    }

    /// Answer the oldest request, or the one at `index`.
    func grant(_ index: Int = 0, onRelease: @escaping @Sendable () -> Void = {}) {
        let request = waiting.remove(at: index)
        request.answer(Staging(request.byteCount, onRelease: onRelease))
    }

    func deny() { waiting.removeFirst().answer(nil) }
}

/// One connection's pool, whose first bytes every buffer starts at.
@MainActor
private struct PoolClient {
    let accounts: WaylandAccounts
    let pool: ShmPool

    init(_ display: WaylandAccounts, limits: [WaylandAccounts.Item: Int] = [:]) throws {
        accounts = WaylandAccounts(parent: display, limits: limits)
        let fd = unsafe memfd_create("storage-request", UInt32(MFD_CLOEXEC))
        try #require(fd >= 0)
        pool = try ShmPool(
            accounts: accounts, descriptor: WaylandOwnedFileDescriptor(fd), size: 64)
        try #require(ftruncate(fd, 64) == 0)
    }

    func buffer(_ width: Int32) throws -> ShmBuffer {
        try ShmBuffer(pool: pool, format: 1, offset: 0, width: width, height: 1, stride: width * 4)
    }
}

extension WaylandShmSnapshot {
    fileprivate var bytes: [UInt8] {
        withPixels { pixels in pixels.indices.map { pixels[$0] } }
    }
}

extension WaylandResourceOwnershipTests {
    /// Dispatch, and let the main queue run, until `done` or three seconds.
    private func serve(_ scheduler: WaylandScheduler, until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !done() && ContinuousClock.now < deadline {
            try scheduler.dispatch()
            await Task.yield()
        }
    }

    @Test func aReadWaitingForMemoryIsPassedByReadsAndNotByAWrite() async throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let supplier = HeldSupplier()
        supplier.supply(scheduler)
        let display = WaylandAccounts()
        let client = try PoolClient(display)
        let peer = try PoolClient(display)
        var finished: [String] = []
        var images: [String: [UInt8]] = [:]
        func read(_ name: String, _ width: Int32, of owner: PoolClient) throws {
            let ticket = try owner.buffer(width).snapshot(on: workers) { result in
                finished.append(name)
                images[name] = try? result.get().bytes
            }
            try #require(ticket != nil)
        }
        // The first image leaves a slot that a one-pixel image reuses.
        try read("first", 1, of: client)
        supplier.grant()
        try await serve(scheduler) { finished.count == 1 }
        try #require(finished == ["first"])

        try read("waits", 2, of: client)
        try read("passes", 1, of: client)
        try read("peer", 1, of: peer)
        let pixels = [UInt8](repeating: 7, count: 8)
        let write = try client.buffer(2).capture(on: workers, pixels: pixels) {
            if case .failure(let error) = $0 { Issue.record("write failed: \(error)") }
            finished.append("write")
        }
        try #require(write != nil)
        try read("after the write", 1, of: client)
        #expect(supplier.sizes == [8, 4, 4])
        supplier.grant(2)
        supplier.grant(1)
        try await serve(scheduler) { finished.count == 3 }
        #expect(Set(finished) == ["first", "passes", "peer"])

        supplier.grant()
        try await serve(scheduler) { finished.count == 6 }
        #expect(finished.suffix(3) == ["waits", "write", "after the write"])
        // The write changed the pool only once the older read had its bytes.
        #expect(images["waits"] == [UInt8](repeating: 0, count: 8))
        #expect(images["after the write"] == [7, 7, 7, 7])
        #expect(supplier.sizes.isEmpty)
        #expect(display.used[.operations] == 0)
    }

    @Test(arguments: [false, true])
    func memoryForACancelledReadStaysChargedUntilItIsReusedOrFreed(
        disconnects: Bool
    ) async throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let supplier = HeldSupplier()
        supplier.supply(scheduler)
        let display = WaylandAccounts()
        let client = try PoolClient(display)
        var retired = 0
        let ticket = try client.buffer(1).snapshot(on: workers, retire: { retired += 1 }) { _ in
            Issue.record("delivered a cancelled snapshot")
        }
        try #require(ticket != nil)
        if disconnects { workers.cancelAll(client.accounts) } else { ticket?.cancel() }
        // The connection no longer waits, but the memory is on its way.
        #expect(retired == 1)
        #expect(client.accounts.used[.operations] == 0)
        #expect(display.used[.snapshots] == 4)
        #expect(display.used[.snapshotSlots] == 1)

        supplier.grant()
        #expect(display.used[.snapshots] == 4)
        if disconnects {
            #expect(workers.snapshots.hasPendingRetirements)
            scheduler.releaseRetiredStorage(nextFrameIn: nil)
            try await serve(scheduler) { display.used[.snapshots] == 0 }
            #expect(display.used[.snapshots] == 0)
            #expect(display.used[.snapshotSlots] == 0)
        } else {
            #expect(workers.snapshots.idleBytes(for: client.accounts) == 4)
            var image: WaylandShmSnapshot?
            let next = try client.buffer(1).snapshot(on: workers) { image = try? $0.get() }
            try #require(next != nil)
            try await serve(scheduler) { image != nil }
            #expect(image?.bytes == [0, 0, 0, 0])
            #expect(supplier.sizes.isEmpty)
        }
    }

    /// A departed client's request holds the display's last slot until its
    /// answer, here that there is no memory, gives the slot to the next read.
    @Test func anAnswerWithoutMemoryReturnsADepartedClientsCredit() async throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let supplier = HeldSupplier()
        supplier.supply(scheduler)
        let display = WaylandAccounts(limits: [.snapshotSlots: 1])
        let departing = try PoolClient(display)
        let next = try PoolClient(display)
        let abandoned = try departing.buffer(2).snapshot(on: workers) { _ in
            Issue.record("delivered to a departed client")
        }
        try #require(abandoned != nil)
        workers.cancelAll(departing.accounts)
        var image: WaylandShmSnapshot?
        let waiting = try next.buffer(1).snapshot(on: workers) { image = try? $0.get() }
        try #require(waiting != nil)
        #expect(supplier.sizes == [8])
        supplier.deny()
        try #require(supplier.sizes == [4])
        supplier.grant()
        try await serve(scheduler) { image != nil }
        #expect(image?.bytes == [0, 0, 0, 0])
    }

    /// The display's credit is in storage another thread is still freeing. The
    /// actor carries on, the oldest read gets that credit and a read that
    /// nothing can serve any more fails.
    @Test func readsWaitInOrderForStorageBeingFreed() async throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let supplier = HeldSupplier()
        supplier.supply(scheduler)
        let display = WaylandAccounts(limits: [.snapshotSlots: 2])
        let departing = try PoolClient(display)
        let settled = try PoolClient(display)
        let freed = DispatchSemaphore(value: 0)
        defer { freed.signal() }
        var copied = 0
        for client in [departing, settled] {
            let ticket = try client.buffer(1).snapshot(on: workers) { _ in copied += 1 }
            try #require(ticket != nil)
        }
        supplier.grant {
            if freed.wait(timeout: .now() + 5) == .timedOut {
                Issue.record("the actor waited for storage to be freed")
            }
        }
        supplier.grant()
        try await serve(scheduler) { copied == 2 }
        try #require(copied == 2)
        workers.cancelAll(departing.accounts)

        var results: [String: Result<WaylandShmSnapshot, ShmFailure>] = [:]
        func read(_ name: String, of client: PoolClient) throws -> Bool {
            try client.buffer(1).snapshot(on: workers) { results[name] = $0 } != nil
        }
        let oldest = try PoolClient(display)
        let youngest = try PoolClient(display)
        try #require(try read("oldest", of: oldest))
        try #require(try read("youngest", of: youngest))
        // Both wait. A client that has a slot of its own needs no credit.
        try #require(try read("settled", of: settled))
        try await serve(scheduler) { results["settled"] != nil }
        #expect(results.keys.sorted() == ["settled"])
        #expect(supplier.sizes.isEmpty)

        freed.signal()
        try await serve(scheduler) { results["youngest"] != nil }
        try #require(supplier.sizes == [4])
        guard case .failure(.exhausted) = results["youngest"] else {
            Issue.record("a read that nothing can serve was left waiting")
            return
        }
        supplier.grant()
        try await serve(scheduler) { results["oldest"] != nil }
        #expect(try results["oldest"]?.get().bytes == [0, 0, 0, 0])
        // Both slots hold images now, so the next read is refused at once.
        #expect(try !read("refused", of: youngest))
        #expect(supplier.sizes.isEmpty)
    }

    @Test func anImageWithoutSuppliedMemoryIsCopiedIntoASealedFile() async throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let supplier = HeldSupplier()
        supplier.supply(scheduler)
        let client = try PoolClient(WaylandAccounts())
        var image: WaylandShmSnapshot?
        let ticket = try client.buffer(2).snapshot(on: workers) { image = try? $0.get() }
        try #require(ticket != nil)
        supplier.deny()
        try await serve(scheduler) { image != nil }
        let copied = try #require(image)
        #expect(copied.storage == nil)
        #expect(copied.bytes == [UInt8](repeating: 0, count: 8))
    }
}
