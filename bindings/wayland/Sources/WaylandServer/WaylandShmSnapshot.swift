import Dispatch
import Glibc
import NucleusSynchronization
import Tracy
import WaylandSocketC

/// Memory the display's owner supplies for snapshots, so that a consumer
/// reads a client's image where the copier wrote it. A copier maps
/// `descriptor` writable and the display maps it readable. The memory keeps
/// its size and outlives every snapshot written into it.
/// Final release of idle storage can run on the cache's retirement queue.
@MainActor
package protocol WaylandShmStorage: AnyObject, Sendable {
    var descriptor: Int32 { get }
}

/// The worker owns the only write until posting its completion. The actor
/// publishes a read-only lease only on success. A slot cannot be checked
/// out again until the final lease retires, including after disconnect.
@safe final class ShmDestination: @unchecked Sendable {
    private let capacity: Int
    /// Published only after the exclusive writer completed the entire image.
    private var filledBytes = 0
    private let mapping = ShmMapping()
    /// Supplied storage's descriptor, which its slot keeps open, or a
    /// size-sealed file the first fill makes and this closes.
    private var descriptor: Int32
    private let supplied: Bool
    @unsafe private var bytes: UnsafeMutableRawPointer?

    init(capacity: Int) {
        self.capacity = capacity
        descriptor = -1
        supplied = false
    }

    init(capacity: Int, supplied descriptor: Int32) {
        self.capacity = capacity
        self.descriptor = descriptor
        supplied = true
    }

    deinit {
        if let bytes = unsafe bytes { _ = unsafe munmap(bytes, capacity) }
        if !supplied, descriptor >= 0 { _ = close(descriptor) }
    }

    func fill(
        _ layout: ShmLayout, fd: Int32, source: ShmMapping, reader: ShmReader,
        rows: [Range<Int>]? = nil
    ) throws(ShmFailure) {
        precondition(capacity >= layout.metadata.byteCount)
        filledBytes = 0
        if unsafe bytes == nil {
            // Only this size-sealed, compositor-owned file is visible here.
            let storage = supplied ? descriptor : wayland_shm_storage(capacity)
            guard storage >= 0 else { throw .interruptedTransfer }
            guard let start = unsafe mmap(nil, capacity, PROT_READ, MAP_SHARED, storage, 0),
                unsafe start != MAP_FAILED
            else {
                if !supplied { _ = close(storage) }
                throw .interruptedTransfer
            }
            unsafe bytes = start
            descriptor = storage
        }
        try reader.copy(
            layout, rows: rows, from: fd, source: source, to: descriptor, destination: mapping)
        filledBytes = layout.metadata.byteCount
    }

    func withPixels<T>(_ body: (borrowing Span<UInt8>) -> T) -> T {
        // The immutable lease outlives the borrow and pins the mapping.
        let span = unsafe Span<UInt8>(
            _unsafeStart: bytes!.assumingMemoryBound(to: UInt8.self), count: filledBytes)
        return body(span)
    }
}

@MainActor
final class ShmSnapshotCache {
    struct Slot {
        let accounts: WaylandAccounts
        let charge: WaylandCharge
        let storage: WaylandCharge
        let capacity: Int
        /// The supplied memory the destination writes, nil for a sealed file.
        let memory: (any WaylandShmStorage)?
        let destination: ShmDestination
        var generation: WaylandShmUpdate.Generation?
    }

    private var idle: [Slot] = []
    private var pending: [Slot] = []
    var hasPendingRetirements: Bool { !pending.isEmpty }
    private let retirement = DispatchQueue(label: "org.nucleus.wayland.snapshot-retirement")
    private var sequence: UInt64 = 0
    private var retiring: [UInt64: [(WaylandCharge, WaylandCharge)]] = [:]
    private var stopped = false
    /// Supplies the memory of each new slot; nil, or a nil result, keeps the
    /// slot in a sealed file. Idle slots hold memory from the previous
    /// supplier, so a change drops them.
    var makeStorage: (@MainActor (_ byteCount: Int) -> (any WaylandShmStorage)?)? {
        didSet { discardIdle() }
    }

    private func retire(_ slot: Slot) {
        if slot.memory != nil { pending.append(slot) }
    }

    /// Device memory destruction can contend with the next upload even
    /// off the main thread. Start it between bursts of output work. Keep
    /// both charges on the actor to bound queued and in-progress storage.
    func releaseRetiredStorage() {
        guard !pending.isEmpty else { return }
        sequence += 1
        let id = sequence
        retiring[id] = pending.map { ($0.charge, $0.storage) }
        // Clear the payload explicitly before posting completion. Dispatch
        // may retain the work item's captures after its body returns.
        let payload = Lock(pending.map { ($0.destination, $0.memory) })
        pending.removeAll(keepingCapacity: true)
        retirement.async { [weak self] in
            Trace.zone("Wayland staging destruction") {
                payload.withLock { $0.removeAll() }
            }
            DispatchQueue.main.async { [weak self] in
                self?.retiring[id] = nil
            }
        }
    }

    private func discardIdle() {
        while let slot = idle.popLast() { retire(slot) }
    }

    /// The serial queue never waits for the actor. Completion callbacks
    /// arriving after a drain cannot release a newer slot's charges.
    private func drainRetirements() {
        releaseRetiredStorage()
        guard !retiring.isEmpty else { return }
        Trace.zone("Wayland staging drain") { retirement.sync {} }
        retiring.removeAll()
    }

    isolated deinit { drainRetirements() }

    func stop() {
        stopped = true
        discardIdle()
        drainRetirements()
    }

    func idleBytes(for accounts: WaylandAccounts) -> Int {
        idle.reduce(0) { $0 + ($1.accounts === accounts ? $1.capacity : 0) }
    }

    func reclaim(for accounts: WaylandAccounts, bytes: Int, slots: Int = 0) {
        func needsSpace() -> Bool {
            accounts.credit(.snapshots) < bytes || accounts.credit(.snapshotSlots) < slots
        }
        guard needsSpace() else { return }
        drainRetirements()
        // A request over its own limit cannot evict a different client's slots.
        while needsSpace(),
            let index = idle.firstIndex(where: { $0.accounts === accounts })
        {
            idle.remove(at: index)
        }
        guard accounts.localCredit(.snapshots) >= bytes,
            accounts.localCredit(.snapshotSlots) >= slots
        else { return }
        while !idle.isEmpty && needsSpace() {
            idle.removeFirst()
        }
    }

    func acquire(_ accounts: WaylandAccounts, layout: ShmLayout) -> WaylandShmSnapshot? {
        guard !stopped, !accounts.disconnected, accounts.credit(.operations) > 0 else { return nil }
        let size = layout.metadata.byteCount
        let slot: Slot
        if let index = reusableSlot(for: accounts, size: size) {
            slot = idle.remove(at: index)
            if Trace.enabled { Trace.plot("Wayland snapshot reused bytes", Int64(slot.capacity)) }
        } else {
            reclaim(for: accounts, bytes: size, slots: 1)
            guard let charge = WaylandCharge(accounts, .snapshots, size),
                let storage = WaylandCharge(accounts, .snapshotSlots)
            else { return nil }
            let memory = Trace.zone("Wayland snapshot allocation") { makeStorage?(size) }
            if Trace.enabled { Trace.plot("Wayland snapshot allocated bytes", Int64(size)) }
            slot = Slot(
                accounts: accounts, charge: charge, storage: storage, capacity: size,
                memory: memory,
                destination: memory.map {
                    ShmDestination(capacity: size, supplied: $0.descriptor)
                } ?? ShmDestination(capacity: size))
        }
        return WaylandShmSnapshot(slot: slot, cache: self, metadata: layout.metadata)
    }

    /// Prefer the most recent exact match, then the smallest renderer
    /// allocation that fits. Allow halving both dimensions without
    /// pinning arbitrarily large storage for a small image.
    private func reusableSlot(for accounts: WaylandAccounts, size: Int) -> Int? {
        var best: Int?
        for index in idle.indices.reversed() where idle[index].accounts === accounts {
            let slot = idle[index]
            if slot.capacity == size { return index }
            if slot.memory != nil, slot.capacity > size, slot.capacity <= size * 4,
                slot.capacity < (best.map { idle[$0].capacity } ?? Int.max)
            {
                best = index
            }
        }
        return best
    }

    fileprivate func recycle(_ slot: Slot) {
        guard !stopped else { return }
        if slot.accounts.disconnected {
            retire(slot)
            return
        }
        // Two alternating images cover one committed image and its successor.
        // Bound idle entries even for clients attaching one-pixel buffers.
        let matching = idle.indices.filter { idle[$0].accounts === slot.accounts }
        if matching.count == 2 {
            Trace.zone("Wayland snapshot eviction") { retire(idle.remove(at: matching[0])) }
        }
        idle.append(slot)
    }

    func disconnect(_ accounts: WaylandAccounts) {
        accounts.disconnected = true
        for index in idle.indices.reversed() where idle[index].accounts === accounts {
            retire(idle.remove(at: index))
        }
    }
}

@MainActor
package final class WaylandShmSnapshot {
    private var slot: ShmSnapshotCache.Slot
    private weak var cache: ShmSnapshotCache?
    package let metadata: WaylandShmMetadata

    fileprivate init(
        slot: ShmSnapshotCache.Slot, cache: ShmSnapshotCache, metadata: WaylandShmMetadata
    ) {
        self.slot = slot
        self.cache = cache
        self.metadata = metadata
    }

    var destination: ShmDestination { slot.destination }

    /// The supplied memory that holds the image, nil when a sealed file does.
    package var storage: (any WaylandShmStorage)? { slot.memory }

    private(set) var bytesRead = 0
    private var update: WaylandShmUpdate?

    /// Invalidate provenance before handing storage to the worker. Even
    /// cancellation after a partial write must leave the slot untrusted.
    func begin(_ update: WaylandShmUpdate?) -> [Range<Int>]? {
        defer { slot.generation = nil }
        let rows = update?.repair(since: slot.generation)
        let count = rows?.reduce(0) { $0 + $1.count } ?? metadata.height
        bytesRead = count * metadata.width * 4
        return rows
    }

    func filled(_ update: WaylandShmUpdate?) {
        slot.generation = update?.generation
        self.update = update
    }

    /// The attachment this image is of, nil when its history is unknown.
    package var generation: WaylandShmUpdate.Generation? { update?.generation }

    /// The rows in which this image differs from the image of `generation`,
    /// or nil when any row may: for a consumer that keeps that image and
    /// takes only what changed.
    package func rows(since generation: WaylandShmUpdate.Generation?) -> [Range<Int>]? {
        update?.repair(since: generation)
    }

    package func withPixels<T>(_ body: (borrowing Span<UInt8>) -> T) -> T {
        withExtendedLifetime(self) { slot.destination.withPixels(body) }
    }

    isolated deinit { cache?.recycle(slot) }
}
