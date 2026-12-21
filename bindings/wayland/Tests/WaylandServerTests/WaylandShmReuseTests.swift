import Dispatch
import Glibc
import Testing
@testable import WaylandServer

/// Memory a supplier hands the cache.
final class Staging: WaylandShmStorage {
    let descriptor: Int32
    var isRetired = false
    private let onRelease: @Sendable () -> Void

    init?(_ size: Int, onRelease: @escaping @Sendable () -> Void = {}) {
        let fd = unsafe memfd_create("staging", UInt32(MFD_CLOEXEC))
        guard fd >= 0 else { return nil }
        guard ftruncate(fd, size) == 0 else {
            _ = close(fd)
            return nil
        }
        descriptor = fd
        self.onRelease = onRelease
    }

    deinit {
        onRelease()
        _ = close(descriptor)
    }
}

extension WaylandShmStorageSupplier {
    /// Frees what `request` supplied on a thread of its own.
    init(freeingElsewhere request: @escaping Request) {
        let queue = DispatchQueue(label: "storage-supplier")
        self.init(
            request: request,
            release: { free, freed in
                queue.async {
                    free()
                    Task { @MainActor in freed() }
                }
            })
    }
}

extension ShmSnapshotCache {
    /// The slot a job gets without waiting, or nil.
    func acquire(_ accounts: WaylandAccounts, layout: ShmLayout) -> WaylandShmSnapshot? {
        guard case .held(let holding) = admit(.image(layout), for: accounts) else { return nil }
        return holding.image
    }
}

extension WaylandResourceOwnershipTests {
    @Test func stagingEvictionReturnsBeforeDestructionAndKeepsCredit() async throws {
        let cache = ShmSnapshotCache()
        let client = WaylandAccounts()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        cache.supplier = WaylandShmStorageSupplier { size, answer in
            answer(
                Staging(size) {
                    if size == 4 {
                        entered.signal()
                        if release.wait(timeout: .now() + 5) == .timedOut {
                            Issue.record("eviction blocked the actor")
                        }
                    }
                })
        }
        for width: Int32 in 1...3 {
            let layout = try ShmLayout(
                format: 0, offset: 0, width: width, height: 1, stride: width * 4, extent: 12)
            try #require(cache.acquire(client, layout: layout) != nil)
        }
        #expect(entered.wait(timeout: .now()) == .timedOut)
        cache.releaseRetiredStorage(nextFrameIn: nil)
        try #require(entered.wait(timeout: .now() + 5) == .success)
        #expect(cache.idleBytes(for: client) == 20)
        #expect(client.used[.snapshots] == 24)
        #expect(client.used[.snapshotSlots] == 3)
        release.signal()
        let deadline = ContinuousClock.now + .seconds(5)
        while client.used[.snapshotSlots] == 3 && ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(client.used[.snapshots] == 20)
        #expect(client.used[.snapshotSlots] == 2)
        cache.stop()
        #expect(client.used[.snapshots] == 0)
    }

    @Test func disconnectedStagingIsFreedUnderPressureAndAtShutdown() async throws {
        let display = WaylandAccounts(limits: [.snapshotSlots: 1])
        let first = WaylandAccounts(parent: display)
        let second = WaylandAccounts(parent: display)
        let cache = ShmSnapshotCache()
        let destroyed = DispatchSemaphore(value: 0)
        cache.supplier = WaylandShmStorageSupplier { size, answer in
            answer(Staging(size) { destroyed.signal() })
        }
        let layout = try ShmLayout(format: 0, offset: 0, width: 1, height: 1, stride: 4, extent: 4)
        try #require(cache.acquire(first, layout: layout) != nil)
        cache.disconnect(first)
        #expect(cache.idleBytes(for: first) == 0)
        #expect(display.used[.snapshotSlots] == 1)
        // The pressure starts the release, and the credit follows it.
        var returned = false
        cache.creditReturned = { returned = true }
        guard case .short(.display) = cache.admit(.image(layout), for: second) else {
            Issue.record("the display's one slot was not on its way back")
            return
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while !returned && ContinuousClock.now < deadline { await Task.yield() }
        #expect(destroyed.wait(timeout: .now()) == .success)
        #expect(first.used[.snapshots] == 0)
        try #require(cache.acquire(second, layout: layout) != nil)
        #expect(display.used[.snapshots] == 4)
        cache.stop()
        #expect(display.used[.snapshots] == 0)
        #expect(display.used[.snapshotSlots] == 0)
        #expect(destroyed.wait(timeout: .now() + 5) == .success)
    }

    /// What else a supplier does waits for one slot's memory at most, however
    /// much it gets back: a turn frees one slot, and none while another is
    /// being freed. Stopping waits for none of it.
    @Test(arguments: [false, true])
    func storageGoesBackToItsSupplierOneSlotAtATime(stops: Bool) throws {
        let cache = ShmSnapshotCache()
        let client = WaylandAccounts()
        var handedBack:
            [(
                supplier: String, free: @Sendable () -> Void, freed: @MainActor () -> Void
            )] = []
        struct Weak { weak var storage: Staging? }
        var memory: [Weak] = []
        func supply(as name: String) {
            cache.supplier = WaylandShmStorageSupplier(
                request: { size, answer in
                    let storage = Staging(size)
                    memory.append(Weak(storage: storage))
                    answer(storage)
                },
                release: { free, freed in handedBack.append((name, free, freed)) })
        }
        func acquire(_ width: Int32) throws -> WaylandShmSnapshot? {
            let layout = try ShmLayout(
                format: 0, offset: 0, width: width, height: 1, stride: width * 4, extent: 16)
            return cache.acquire(client, layout: layout)
        }
        var returned = 0
        cache.creditReturned = { returned += 1 }
        supply(as: "first")
        do {
            let both = try (acquire(1), acquire(2))
            try #require(both.0 != nil && both.1 != nil)
        }
        supply(as: "second")
        var held = try acquire(4)
        try #require(held != nil)
        cache.releaseRetiredStorage(nextFrameIn: nil)
        cache.disconnect(client)
        #expect(handedBack.map(\.supplier) == ["first"])
        #expect(client.used[.snapshotSlots] == 3)

        if stops {
            cache.stop()
            #expect(handedBack.map(\.supplier) == ["first", "first"])
            #expect(client.used[.snapshotSlots] == 1)
            held = nil
        } else {
            held = nil
            for slots in [2, 1] {
                cache.releaseRetiredStorage(nextFrameIn: nil)
                #expect(handedBack.count == 3 - slots)
                handedBack[2 - slots].free()
                #expect(client.used[.snapshotSlots] == slots + 1)
                handedBack[2 - slots].freed()
                #expect(client.used[.snapshotSlots] == slots)
            }
            #expect(returned == 2)
            cache.releaseRetiredStorage(nextFrameIn: nil)
            handedBack[2].free()
            handedBack[2].freed()
        }
        #expect(handedBack.map(\.supplier) == ["first", "first", "second"])
        #expect(client.used[.snapshotSlots] == 0)
        // Only the call that frees a slot's memory still holds it.
        for next in handedBack { next.free() }
        #expect(memory.allSatisfy { $0.storage == nil })
    }

    /// A free holds up its supplier's next frame, so a turn frees a slot only
    /// when the longest of the recent frees ends before that frame starts.
    /// Until a free was timed, only a turn with no frame due frees one.
    /// Memory its supplier retired, as when the renderer that reads it was
    /// replaced, takes no new image: neither the slot a reader still holds
    /// nor an idle one is handed out again, and each is freed in its turn
    /// with its credit.
    @Test func retiredStorageTakesNoNewImageAndIsFreed() throws {
        let cache = ShmSnapshotCache()
        let client = WaylandAccounts()
        var supplied: [Staging] = []
        var handedBack: [(free: @Sendable () -> Void, freed: @MainActor () -> Void)] = []
        cache.supplier = WaylandShmStorageSupplier(
            request: { size, answer in
                let staging = Staging(size)
                if let staging { supplied.append(staging) }
                answer(staging)
            },
            release: { free, freed in handedBack.append((free, freed)) })
        let layout = try ShmLayout(format: 0, offset: 0, width: 2, height: 1, stride: 8, extent: 8)
        var held = try #require(cache.acquire(client, layout: layout))
        // A second image while the first is held, then let it go: it is idle.
        try #require(cache.acquire(client, layout: layout) != nil)
        try #require(supplied.count == 2 && cache.idleBytes(for: client) == 8)

        for staging in supplied { staging.isRetired = true }
        let next = try #require(cache.acquire(client, layout: layout))
        #expect(supplied.count == 3, "an image went into retired memory")
        #expect(next.storage === supplied[2])
        #expect(cache.idleBytes(for: client) == 0)
        held = next
        // The first image's reader let go of it with that.
        #expect(cache.idleBytes(for: client) == 0)
        for _ in 0..<2 {
            #expect(cache.hasPendingRetirements)
            cache.releaseRetiredStorage(nextFrameIn: nil)
            try #require(handedBack.count == 1)
            let next = handedBack.removeFirst()
            next.free()
            next.freed()
        }
        #expect(!cache.hasPendingRetirements)
        #expect(client.used[.snapshotSlots] == 1)
        #expect(client.used[.snapshots] == 8)
        withExtendedLifetime(held) {}
    }

    @Test func setAsideStorageIsFreedWhenItFitsBeforeTheNextFrame() throws {
        let cache = ShmSnapshotCache()
        let client = WaylandAccounts()
        var handedBack: [(free: @Sendable () -> Void, freed: @MainActor () -> Void)] = []
        cache.supplier = WaylandShmStorageSupplier(
            request: { size, answer in answer(Staging(size) { usleep(20_000) }) },
            release: { free, freed in handedBack.append((free, freed)) })
        // A client keeps two slots idle, so each wider image sets the oldest
        // aside.
        for width: Int32 in 1...5 {
            let layout = try ShmLayout(
                format: 0, offset: 0, width: width, height: 1, stride: width * 4, extent: 20)
            try #require(cache.acquire(client, layout: layout) != nil)
        }
        try #require(client.used[.snapshotSlots] == 5)
        func freeHandedBack() {
            let next = handedBack.removeFirst()
            next.free()
            next.freed()
        }

        cache.releaseRetiredStorage(nextFrameIn: .seconds(1))
        #expect(handedBack.isEmpty)
        cache.releaseRetiredStorage(nextFrameIn: nil)
        try #require(handedBack.count == 1)
        freeHandedBack()
        #expect(client.used[.snapshotSlots] == 4)

        // That free took 20 ms or more.
        cache.releaseRetiredStorage(nextFrameIn: .milliseconds(10))
        #expect(handedBack.isEmpty)
        cache.releaseRetiredStorage(nextFrameIn: .seconds(1))
        try #require(handedBack.count == 1)
        freeHandedBack()
        #expect(client.used[.snapshotSlots] == 3)
        #expect(cache.hasPendingRetirements)
        cache.stop()
        #expect(client.used[.snapshotSlots] == 0)
    }

    @Test(arguments: [false, true])
    func freeingWaitsForSnapshotReads(queued: Bool) throws {
        let scheduler = try #require(WaylandScheduler())
        scheduler.shmStorage = WaylandShmStorageSupplier { size, answer in answer(Staging(size)) }
        let workers = try #require(scheduler.shmWorkers())
        let client = WaylandAccounts()
        let fd = unsafe memfd_create("retirement", UInt32(MFD_CLOEXEC))
        try #require(fd >= 0)
        let pool = try ShmPool(
            accounts: client, descriptor: WaylandOwnedFileDescriptor(fd), size: 4)
        try #require(ftruncate(fd, 4) == 0)
        let buffer = try ShmBuffer(pool: pool, format: 1, offset: 0, width: 1, height: 1, stride: 4)

        // Retire another client's idle slot. An upload on this device can
        // contend with destruction regardless of the slot's owner.
        let other = WaylandAccounts()
        try #require(workers.snapshots.acquire(other, layout: buffer.layout) != nil)
        workers.cancelAll(other)
        try #require(workers.snapshots.hasPendingRetirements)

        // Jobs remain active until the actor drains the mailbox, so the
        // validation deterministically holds the read in the queue.
        if queued {
            try #require(pool.validate(on: workers) { _ in } != nil)
        }
        let read = buffer.snapshot(on: workers) { _ in
            Issue.record("delivered cancelled snapshot")
        }
        try #require(read != nil)
        scheduler.releaseRetiredStorage(nextFrameIn: nil)
        #expect(workers.snapshots.hasPendingRetirements)
        read?.cancel()
        scheduler.releaseRetiredStorage(nextFrameIn: nil)
        // A queued cancellation leaves only validation. An active read
        // still owns its destination until the actor takes its reply.
        #expect(workers.snapshots.hasPendingRetirements == !queued)
        let deadline = ContinuousClock.now + .seconds(3)
        while client.used[.operations] != 0 && ContinuousClock.now < deadline {
            try scheduler.dispatch()
        }
        try #require(client.used[.operations] == 0)
        scheduler.releaseRetiredStorage(nextFrameIn: nil)
        #expect(!workers.snapshots.hasPendingRetirements)
        workers.snapshots.stop()
        #expect(other.used[.snapshots] == 0)
    }

    @Test func stagingReuseChargesCapacityAndPublishesOnlyTheCurrentImage() throws {
        let cache = ShmSnapshotCache()
        cache.supplier = WaylandShmStorageSupplier { size, answer in answer(Staging(size)) }
        let client = WaylandAccounts()
        let page = Int(getpagesize())
        let fd = unsafe memfd_create("resize-source", UInt32(MFD_CLOEXEC))
        try #require(fd >= 0)
        let file = ShmFile(WaylandOwnedFileDescriptor(fd))
        try #require(ftruncate(fd, page * 4) == 0)
        let reader = ShmReader()
        func layout(_ pages: Int) throws -> ShmLayout {
            try ShmLayout(
                format: 1, offset: 0, width: Int32(page / 4), height: Int32(pages),
                stride: Int32(page), extent: Int32(page * 4))
        }
        // Allocate two different sizes while both are held. A new copier
        // first sees the smaller allocation at only one page.
        var large = try cache.acquire(client, layout: layout(4))
        var medium = try cache.acquire(client, layout: layout(3))
        let largeStorage = try #require(large?.storage)
        let mediumStorage = try #require(medium?.storage)
        medium = nil
        large = nil
        var prior: WaylandShmUpdate?
        for pages in [1, 3, 2, 4] {
            let shape = try layout(pages)
            let snapshot = try #require(cache.acquire(client, layout: shape))
            #expect(snapshot.storage === (pages == 4 ? largeStorage : mediumStorage))
            #expect(client.used[.snapshots] == 7 * page)
            #expect(client.used[.snapshotSlots] == 2)
            let update = WaylandShmUpdate(metadata: shape.metadata, rows: [0..<1], after: prior)
            #expect(snapshot.begin(update) == nil)
            let expected = [UInt8](repeating: UInt8(pages), count: pages * page)
            try file.capture(shape, pixels: expected)
            try file.snapshot(shape, into: snapshot.destination, reader: reader)
            snapshot.filled(update)
            let actual = snapshot.withPixels { bytes in bytes.indices.map { bytes[$0] } }
            #expect(actual == expected)
            prior = update
        }
        let peer = WaylandAccounts()
        let other = try #require(cache.acquire(peer, layout: layout(2)))
        #expect(other.storage !== mediumStorage && other.storage !== largeStorage)
        let tiny = try ShmLayout(format: 0, offset: 0, width: 1, height: 1, stride: 4, extent: 4)
        let small = try #require(cache.acquire(client, layout: tiny))
        #expect(small.storage !== mediumStorage && small.storage !== largeStorage)
    }

    @Test func deliveryReleasesTheWorkersReferenceToThePoolFile() throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let accounts = WaylandAccounts()
        weak var retained: ShmFile?
        var done = false
        let deadline = ContinuousClock.now + .seconds(5)
        for _ in 0..<100 {
            done = false
            do {
                let fd = unsafe memfd_create("pool-lifetime", UInt32(MFD_CLOEXEC))
                try #require(fd >= 0)
                let pool = try ShmPool(
                    accounts: accounts, descriptor: WaylandOwnedFileDescriptor(fd), size: 4)
                try #require(ftruncate(fd, 4) == 0)
                retained = pool.file
                let ticket = pool.validate(on: workers) { result in
                    if case .failure = result { Issue.record("pool validation failed") }
                    done = true
                }
                try #require(ticket != nil)
            }
            while !done && ContinuousClock.now < deadline { try scheduler.dispatch() }
            try #require(done)
            try #require(retained == nil)
        }
    }

    @Test func alternatingClientsReuseIdleReadersWithoutWaitingForABusyReader() throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let display = WaylandAccounts()
        func makePool() throws -> ShmPool {
            let fd = unsafe memfd_create("reader-reuse", UInt32(MFD_CLOEXEC))
            try #require(fd >= 0)
            return try ShmPool(
                accounts: WaylandAccounts(parent: display),
                descriptor: WaylandOwnedFileDescriptor(fd), size: 4)
        }
        func reader(for pool: ShmPool) throws -> [UInt8] {
            var identity: [UInt8]?
            let ticket = workers.submit(
                accounts: pool.accounts, bytes: 0, pool: pool,
                work: { reader in
                    .success(Array(String(UInt(bitPattern: ObjectIdentifier(reader))).utf8))
                },
                finish: { identity = try? $0.get().pixels })
            try #require(ticket != nil)
            let deadline = ContinuousClock.now + .seconds(3)
            while identity == nil && ContinuousClock.now < deadline { try scheduler.dispatch() }
            return try #require(identity)
        }
        let first = try makePool()
        let second = try makePool()
        let a = try reader(for: first)
        let b = try reader(for: second)
        #expect(a != b)
        #expect(try reader(for: first) == a)
        #expect(try reader(for: second) == b)

        // Occupy the most recently returned thread with independent work.
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let blocker = workers.submit(
            accounts: WaylandAccounts(parent: display), bytes: 0,
            work: { _ in
                _ = gate.wait(timeout: .now() + 5)
                return .success([])
            }, finish: { _ in })
        try #require(blocker != nil)
        #expect(try reader(for: second) != b)
        #expect(try reader(for: first) == a)
    }

    @Test func truncatedMappingFailsOneTransferAndReaderRecovers() throws {
        let fd = unsafe memfd_create("snapshot-shrink", UInt32(MFD_CLOEXEC))
        try #require(fd >= 0)
        let file = ShmFile(WaylandOwnedFileDescriptor(fd))
        let reader = ShmReader()
        let page = Int(getpagesize())
        let size = page * 2
        let layout = try ShmLayout(
            format: 1, offset: 0, width: Int32(page / 4), height: 2, stride: Int32(page),
            extent: Int32(size))
        let destination = ShmDestination(capacity: size)
        let source = ShmMapping()
        try #require(ftruncate(fd, size) == 0)
        try file.capture(layout, pixels: [UInt8](repeating: 23, count: size))
        try file.validate(extent: size, writing: false)
        try destination.fill(layout, fd: fd, source: source, reader: reader)
        try file.validate(extent: size, writing: false)
        // Model shrink after validation. Access to the missing second
        // page faults even when the worker reuses the original mapping.
        try #require(ftruncate(fd, page) == 0)
        #expect(throws: ShmFailure.interruptedTransfer) {
            try destination.fill(layout, fd: fd, source: source, reader: reader)
        }
        try #require(ftruncate(fd, size) == 0)
        try file.capture(layout, pixels: [UInt8](repeating: 42, count: size))
        try destination.fill(layout, fd: fd, source: source, reader: reader)
        let recovered = destination.withPixels { bytes in
            bytes.indices.allSatisfy { bytes[$0] == 42 }
        }
        #expect(recovered)
    }

    @Test func snapshotDescriptorPressureOnlyEvictsIdleSlots() throws {
        let display = WaylandAccounts(limits: [.snapshotSlots: 1])
        let first = WaylandAccounts(parent: display)
        let other = WaylandAccounts(parent: display)
        let cache = ShmSnapshotCache()
        let layout = try ShmLayout(format: 0, offset: 0, width: 1, height: 1, stride: 4, extent: 4)
        var held = cache.acquire(first, layout: layout)
        #expect(held != nil)
        #expect(cache.acquire(other, layout: layout) == nil)
        held = nil
        #expect(display.used[.snapshotSlots] == 1)
        #expect(cache.acquire(other, layout: layout) != nil)
        #expect(first.used[.snapshotSlots] == 0)
        cache.stop()
        #expect(display.used[.snapshotSlots] == 0)
    }

    @Test func stoppedWorkersReleaseIdleAndLateReturns() throws {
        let client = WaylandAccounts()
        let cache = ShmSnapshotCache()
        let layout = try ShmLayout(format: 0, offset: 0, width: 1, height: 1, stride: 4, extent: 4)
        var held = cache.acquire(client, layout: layout)
        #expect(held != nil)
        #expect(cache.acquire(client, layout: layout) != nil)
        #expect(cache.idleBytes(for: client) == 4)
        cache.stop()
        #expect(client.used[.snapshots] == 4)
        #expect(cache.acquire(client, layout: layout) == nil)
        held = nil
        #expect(client.used[.snapshots] == 0)
    }

    @Test func snapshotsStayExclusiveThroughLastReaderAndPressure() throws {
        let display = WaylandAccounts(limits: [.snapshots: 32])
        let client = WaylandAccounts(parent: display, limits: [.snapshots: 24])
        let peer = WaylandAccounts(parent: display)
        let cache = ShmSnapshotCache()
        func take(_ owner: WaylandAccounts, _ width: Int32) throws -> WaylandShmSnapshot? {
            let layout = try ShmLayout(
                format: 0, offset: 0, width: width, height: 1, stride: width * 4, extent: 32)
            return cache.acquire(owner, layout: layout)
        }
        var scene = try take(client, 3)
        var pendingUpload = scene
        #expect(pendingUpload != nil)
        let first = try #require(scene.map { ObjectIdentifier($0.destination) })
        scene = nil
        var cursor = try take(client, 3)
        #expect(cursor != nil)
        #expect(cursor.map { ObjectIdentifier($0.destination) } != first)
        #expect(try take(client, 1) == nil)
        #expect(display.used[.snapshots] == 24)
        pendingUpload = nil
        #expect(cache.idleBytes(for: client) == 12)
        var next = try take(client, 3)
        #expect(next.map { ObjectIdentifier($0.destination) } == first)
        next = nil
        // A resize can reclaim the idle slot, while the cursor remains live.
        var resized = try take(client, 2)
        #expect(resized != nil)
        #expect(client.used[.snapshots] == 20)
        resized = nil
        let limited = WaylandAccounts(parent: display, limits: [.snapshots: 4])
        #expect(try take(limited, 2) == nil)
        #expect(cache.idleBytes(for: client) == 8)
        var other = try take(peer, 5)
        #expect(other != nil)
        #expect(client.used[.snapshots] == 12)
        #expect(display.used[.snapshots] == 32)
        cache.disconnect(client)
        #expect(try take(client, 1) == nil)
        cursor = nil
        #expect(client.used[.snapshots] == 0)
        other = nil
        #expect(cache.idleBytes(for: peer) == 20)
        cache.disconnect(peer)
        #expect(display.used[.snapshots] == 0)
    }

    @Test func shortReadThenReusedRowsExposeOnlyNewPixels() throws {
        let fd = unsafe memfd_create("snapshot-reuse", UInt32(MFD_CLOEXEC))
        try #require(fd >= 0)
        let file = ShmFile(WaylandOwnedFileDescriptor(fd))
        let destination = ShmDestination(capacity: 16)
        let tight = try ShmLayout(format: 1, offset: 0, width: 2, height: 2, stride: 8, extent: 16)
        let padded = try ShmLayout(format: 0, offset: 0, width: 1, height: 2, stride: 8, extent: 16)
        try #require(ftruncate(fd, 16) == 0)
        try file.capture(tight, pixels: [UInt8](repeating: 99, count: 16))
        try file.snapshot(tight, into: destination, reader: ShmReader())
        try file.validate(extent: 16, writing: false)
        try #require(ftruncate(fd, 10) == 0)
        #expect(throws: ShmFailure.interruptedTransfer) {
            try destination.fill(padded, fd: fd, source: ShmMapping(), reader: ShmReader())
        }
        try #require(ftruncate(fd, 16) == 0)
        try file.capture(tight, pixels: Array(1...16))
        try file.snapshot(padded, into: destination, reader: ShmReader())
        let result = destination.withPixels { bytes in bytes.indices.map { bytes[$0] } }
        #expect(result == [1, 2, 3, 4, 0, 0, 0, 0, 9, 10, 11, 12, 0, 0, 0, 0])
    }

    @Test func cancelledSnapshotRetainsCreditUntilWorkerRetires() throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let display = WaylandAccounts()
        let client = WaylandAccounts(parent: display)
        let fd = unsafe memfd_create("snapshot-cancel", UInt32(MFD_CLOEXEC))
        try #require(fd >= 0)
        let pool = try ShmPool(
            accounts: client, descriptor: WaylandOwnedFileDescriptor(fd), size: 4)
        try #require(ftruncate(fd, 4) == 0)
        let buffer = try ShmBuffer(pool: pool, format: 1, offset: 0, width: 1, height: 1, stride: 4)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        var retired = 0
        let blocker = workers.submit(
            accounts: client, bytes: 0,
            work: { _ in
                _ = gate.wait(timeout: .now() + 5)
                return .success([])
            }, finish: { _ in })
        try #require(blocker != nil)
        let queued = buffer.snapshot(on: workers, retire: { retired += 1 }) { _ in
            Issue.record("delivered cancelled snapshot")
        }
        try #require(queued != nil)
        queued?.cancel()
        #expect(retired == 1)
        #expect(workers.snapshots.idleBytes(for: client) == 4)
        gate.signal()
        let deadline = ContinuousClock.now + .seconds(3)
        while client.used[.operations] != 0 && ContinuousClock.now < deadline {
            try scheduler.dispatch()
        }
        try #require(client.used[.operations] == 0)
        let active = buffer.snapshot(on: workers, retire: { retired += 1 }) { _ in
            Issue.record("delivered disconnected snapshot")
        }
        try #require(active != nil)
        workers.cancelAll(client)
        #expect(display.used[.snapshots] == 4)
        while retired < 2 && ContinuousClock.now < deadline { try scheduler.dispatch() }
        #expect(retired == 2)
        #expect(display.used[.snapshots] == 0)
    }
}
