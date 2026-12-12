import Glibc
import WaylandSocketC

/// The worker owns the only write until posting its completion. The actor
/// publishes a read-only lease only on success. A slot cannot be checked
/// out again until the final lease retires, including after disconnect.
@safe final class ShmDestination: @unchecked Sendable {
    private let capacity: Int
    private let mapping = ShmMapping()
    private var descriptor: Int32 = -1
    @unsafe private var bytes: UnsafeMutableRawPointer?

    init(capacity: Int) { self.capacity = capacity }

    deinit {
        if let bytes = unsafe bytes { _ = unsafe munmap(bytes, capacity) }
        if descriptor >= 0 { _ = close(descriptor) }
    }

    func fill(
        _ layout: ShmLayout, fd: Int32, source: ShmMapping, reader: ShmReader,
        rows: [Range<Int>]? = nil
    ) throws(ShmFailure) {
        precondition(capacity == layout.metadata.byteCount)
        if descriptor < 0 {
            // Only this size-sealed, compositor-owned file is visible here.
            let storage = wayland_shm_storage(capacity)
            guard storage >= 0 else { throw .interruptedTransfer }
            guard let start = unsafe mmap(nil, capacity, PROT_READ, MAP_SHARED, storage, 0),
                unsafe start != MAP_FAILED
            else {
                _ = close(storage)
                throw .interruptedTransfer
            }
            unsafe bytes = start
            descriptor = storage
        }
        try reader.copy(
            layout, rows: rows, from: fd, source: source, to: descriptor, destination: mapping)
    }

    func withPixels<T>(_ body: (borrowing Span<UInt8>) -> T) -> T {
        // The immutable lease outlives the borrow and pins the mapping.
        let span = unsafe Span<UInt8>(
            _unsafeStart: bytes!.assumingMemoryBound(to: UInt8.self), count: capacity)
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
        let destination: ShmDestination
        var generation: WaylandShmUpdate.Generation?
    }

    private var idle: [Slot] = []
    private var stopped = false

    func stop() {
        stopped = true
        idle.removeAll()
    }

    func idleBytes(for accounts: WaylandAccounts) -> Int {
        idle.reduce(0) { $0 + ($1.accounts === accounts ? $1.capacity : 0) }
    }

    func reclaim(for accounts: WaylandAccounts, bytes: Int, slots: Int = 0) {
        func needsSpace() -> Bool {
            accounts.credit(.snapshots) < bytes || accounts.credit(.snapshotSlots) < slots
        }
        guard needsSpace() else { return }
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
        if let index = idle.lastIndex(where: { $0.accounts === accounts && $0.capacity == size }) {
            slot = idle.remove(at: index)
        } else {
            reclaim(for: accounts, bytes: size, slots: 1)
            guard let charge = WaylandCharge(accounts, .snapshots, size),
                let storage = WaylandCharge(accounts, .snapshotSlots)
            else { return nil }
            slot = Slot(
                accounts: accounts, charge: charge, storage: storage, capacity: size,
                destination: ShmDestination(capacity: size))
        }
        return WaylandShmSnapshot(slot: slot, cache: self, metadata: layout.metadata)
    }

    fileprivate func recycle(_ slot: Slot) {
        guard !stopped, !slot.accounts.disconnected else { return }
        // Two alternating images cover one committed image and its successor.
        // Bound idle entries even for clients attaching one-pixel buffers.
        let matching = idle.indices.filter { idle[$0].accounts === slot.accounts }
        if matching.count == 2 { idle.remove(at: matching[0]) }
        idle.append(slot)
    }

    func disconnect(_ accounts: WaylandAccounts) {
        accounts.disconnected = true
        idle.removeAll { $0.accounts === accounts }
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

    private(set) var bytesRead = 0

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
    }

    package func withPixels<T>(_ body: (borrowing Span<UInt8>) -> T) -> T {
        withExtendedLifetime(self) { slot.destination.withPixels(body) }
    }

    isolated deinit { cache?.recycle(slot) }
}
