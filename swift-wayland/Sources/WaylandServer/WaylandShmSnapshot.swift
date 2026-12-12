import Glibc

/// The worker owns the only write until posting its completion. The actor
/// publishes a read-only lease only on success. A slot cannot be checked
/// out again until the final lease retires, including after disconnect.
@safe final class ShmDestination: @unchecked Sendable {
    @unsafe private let bytes: UnsafeMutableBufferPointer<UInt8>

    init(capacity: Int) {
        unsafe bytes = .allocate(capacity: capacity)
    }

    deinit { unsafe bytes.deallocate() }

    func fill(_ layout: ShmLayout, fd: Int32, rows: [Range<Int>]? = nil) throws(ShmFailure) {
        let count = layout.metadata.byteCount
        precondition(unsafe bytes.count == count)
        let base = unsafe bytes.baseAddress!
        let stride = layout.metadata.stride
        if let rows {
            // At most 64 row transfers plus a bounded allowance for short
            // reads and interruptions. Never publish an incomplete repair.
            var remaining = 128
            for band in rows {
                guard
                    layout.transfer(
                        rows: band,
                        { index, length, position in
                            guard remaining > 0 else { return 0 }
                            remaining -= 1
                            return unsafe pread(fd, base.advanced(by: index), length, position)
                        })
                else { throw .interruptedTransfer }
            }
            return
        }
        if layout.rowBytes < stride {
            for row in Swift.stride(from: 0, to: count, by: stride) {
                unsafe base.advanced(by: row + layout.rowBytes).initialize(
                    repeating: 0, count: stride - layout.rowBytes)
            }
        }
        guard
            layout.transfer({ index, length, position in
                unsafe pread(fd, base.advanced(by: index), length, position)
            })
        else { throw .interruptedTransfer }
    }

    func withPixels<T>(_ body: (borrowing Span<UInt8>) -> T) -> T {
        // The fixed allocation outlives the borrow and cannot resize.
        let span = unsafe Span<UInt8>(_unsafeStart: bytes.baseAddress!, count: bytes.count)
        return body(span)
    }
}

@MainActor
final class ShmSnapshotCache {
    struct Slot {
        let accounts: WaylandAccounts
        let charge: WaylandCharge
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

    func reclaim(for accounts: WaylandAccounts, bytes: Int) {
        guard accounts.credit(.snapshots) < bytes else { return }
        // A request over its own limit cannot evict a different client's slots.
        while accounts.credit(.snapshots) < bytes,
            let index = idle.firstIndex(where: { $0.accounts === accounts })
        {
            idle.remove(at: index)
        }
        guard accounts.localCredit(.snapshots) >= bytes else { return }
        while !idle.isEmpty && accounts.credit(.snapshots) < bytes {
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
            reclaim(for: accounts, bytes: size)
            guard let charge = WaylandCharge(accounts, .snapshots, size) else { return nil }
            slot = Slot(
                accounts: accounts, charge: charge, capacity: size,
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
