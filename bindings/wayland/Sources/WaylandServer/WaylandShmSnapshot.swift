import Glibc
import NucleusSynchronization
import Tracy
import WaylandSocketC

/// Memory the display's owner supplies for snapshots, so that a consumer
/// reads a client's image where the copier wrote it. A copier maps
/// `descriptor` writable and the display maps it readable. The memory keeps
/// its size and outlives every snapshot written into it. Its supplier frees
/// it, wherever it does that.
@MainActor
package protocol WaylandShmStorage: AnyObject, Sendable {
    var descriptor: Int32 { get }
    /// Whether the supplier takes no new snapshot in this memory, as once
    /// whatever reads it was replaced. The display copies nothing more into
    /// it and frees it once its last reader lets go. It never reverts.
    var isRetired: Bool { get }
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
        precondition(capacity >= layout.stored.byteCount)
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
        filledBytes = layout.stored.byteCount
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
        let credit: ShmStorageCredit
        /// The supplied memory the destination writes, nil for a sealed file.
        let memory: (any WaylandShmStorage)?
        /// Frees the supplied memory.
        let release: WaylandShmStorageSupplier.Release?
        let destination: ShmDestination
        var generation: WaylandShmUpdate.Generation?
        var accounts: WaylandAccounts { credit.accounts }
        var capacity: Int { credit.bytes }

        /// A slot in a sealed file.
        @MainActor
        init(credit: ShmStorageCredit) {
            self.credit = credit
            memory = nil
            release = nil
            destination = ShmDestination(capacity: credit.bytes)
        }

        @MainActor
        init(
            credit: ShmStorageCredit, memory: any WaylandShmStorage,
            release: @escaping WaylandShmStorageSupplier.Release
        ) {
            self.credit = credit
            self.memory = memory
            self.release = release
            destination = ShmDestination(capacity: credit.bytes, supplied: memory.descriptor)
        }
    }

    private var idle: [Slot] = []
    /// Supplied slots set aside, oldest first, each freed in its turn.
    private var pending: [Slot] = []
    var hasPendingRetirements: Bool { !pending.isEmpty }
    /// Slots a shortage frees one after another, and the credit of the one
    /// being freed.
    private var retiring: [Slot] = []
    private var beingFreed: ShmStorageCredit?
    /// How long the recent frees held up their supplier, oldest first.
    private var freeCosts: [Duration] = []
    private static let freeCostWindow = 16
    /// Requests whose job was cancelled before the supplier answered.
    private var abandoned: [ShmStorageRequest] = []
    private var stopped = false
    /// Supplies the memory of each new slot; nil, or a nil answer, keeps the
    /// slot in a sealed file. Idle slots hold memory from the previous
    /// supplier, so a change drops them.
    var supplier: WaylandShmStorageSupplier? {
        didSet { discardIdle() }
    }
    /// Storage was freed, so a job that was short may have room now.
    var creditReturned: (@MainActor () -> Void)?

    private func retire(_ slot: Slot) {
        if slot.memory != nil { pending.append(slot) }
    }

    /// Freeing device memory holds up the supplier's next upload or frame.
    /// Free the oldest slot set aside when the longest of the recent frees
    /// ends before the supplier's next frame starts, `nextFrameIn` from now,
    /// or when no frame is due, which is nil. Until one free was timed, wait
    /// for that. Keep the credit on the actor to bound queued and in-progress
    /// storage.
    func releaseRetiredStorage(nextFrameIn: Duration?) {
        guard beingFreed == nil, !pending.isEmpty else { return }
        if let nextFrameIn, freeCosts.max().map({ $0 > nextFrameIn }) ?? true {
            Trace.plot("Wayland staging deferred for frame", Int64(1))
            return
        }
        retiring.append(pending.removeFirst())
        freeNext()
    }

    /// A job short of credit waits for what is set aside: free all of it,
    /// beside output work and reads.
    private func releaseAllRetiredStorage() {
        retiring += pending
        pending.removeAll(keepingCapacity: true)
        freeNext()
    }

    /// Free one slot at a time, so whatever the supplier is asked for
    /// meanwhile waits for one at most.
    private func freeNext() {
        guard beingFreed == nil, let next = takeRetiring() else { return }
        beingFreed = next.credit
        // The credit returns with `beingFreed`, not with this answer.
        next.release(next.free) { [weak self, cost = next.cost] in
            guard let self else { return }
            beingFreed = nil
            if let cost = cost.withLock({ $0 }) {
                if freeCosts.count == Self.freeCostWindow { freeCosts.removeFirst() }
                freeCosts.append(cost)
            }
            creditReturned?()
            freeNext()
        }
    }

    /// The next slot to free, as the call that frees it, and how long that
    /// call took once it ran. Once this returns only that call holds the
    /// memory and its mapping, so they go where it runs, or where it is
    /// dropped if the supplier is gone.
    private func takeRetiring() -> (
        credit: ShmStorageCredit, release: WaylandShmStorageSupplier.Release,
        free: @Sendable () -> Void, cost: Lock<Duration?>
    )? {
        guard !retiring.isEmpty else { return nil }
        let slot = retiring.removeFirst()
        guard let memory = slot.memory, let release = slot.release else {
            preconditionFailure("a sealed file has nothing to free")
        }
        let payload = Lock<(ShmDestination, any WaylandShmStorage)?>((slot.destination, memory))
        let cost = Lock<Duration?>(nil)
        return (
            slot.credit, release,
            {
                let start = ContinuousClock.now
                Trace.zone("Wayland staging destruction") { payload.withLock { $0 = nil } }
                cost.withLock { $0 = start.duration(to: .now) }
            },
            cost
        )
    }

    private func discardIdle() {
        while let slot = idle.popLast() { retire(slot) }
    }

    /// Set aside idle memory its supplier takes no new snapshot in.
    private func discardRetiredIdle() {
        for index in idle.indices.reversed() where idle[index].memory?.isRetired == true {
            retire(idle.remove(at: index))
        }
    }

    isolated deinit { stop() }

    /// Hand every idle slot back, and each other once its reader lets go.
    func stop() {
        stopped = true
        discardIdle()
        handBack()
        beingFreed = nil
    }

    /// Nobody takes credit any more, so it returns at once and nothing waits
    /// for the memory.
    private func handBack() {
        retiring += pending
        pending.removeAll()
        while let next = takeRetiring() { next.release(next.free) {} }
    }

    func idleBytes(for accounts: WaylandAccounts) -> Int {
        idle.reduce(0) { $0 + ($1.accounts === accounts ? $1.capacity : 0) }
    }

    /// Credit that returns without a reader letting go of its image: storage
    /// set aside or being freed, and memory owed to cancelled jobs.
    private func returning(to accounts: WaylandAccounts?) -> (bytes: Int, slots: Int) {
        var credits = (pending + retiring).map(\.credit) + abandoned.compactMap(\.credit)
        if let beingFreed { credits.append(beingFreed) }
        return credits.reduce(into: (bytes: 0, slots: 0)) { total, credit in
            guard accounts == nil || credit.accounts === accounts else { return }
            total.bytes += credit.bytes
            total.slots += 1
        }
    }

    private enum Room { case free, short(ShmStorageShortage), refused }

    /// Make room for `bytes` in `slots` new slots, setting idle storage aside
    /// when credit is short. Freeing that storage takes time the actor never
    /// waits for; `creditReturned` follows it.
    private func room(for accounts: WaylandAccounts, bytes: Int, slots: Int) -> Room {
        func fits(
            _ credit: @MainActor (WaylandAccounts.Item) -> Int,
            _ returning: (bytes: Int, slots: Int) = (0, 0)
        ) -> Bool {
            credit(.snapshots) >= bytes - returning.bytes
                && credit(.snapshotSlots) >= slots - returning.slots
        }
        if fits(accounts.credit) { return .free }
        // A request over its own limit cannot evict a different client's slots.
        while !fits(accounts.localCredit, returning(to: accounts)),
            let index = idle.firstIndex(where: { $0.accounts === accounts })
        {
            retire(idle.remove(at: index))
        }
        guard fits(accounts.localCredit, returning(to: accounts)) else { return .refused }
        while !fits(accounts.sharedCredit, returning(to: nil)), !idle.isEmpty {
            retire(idle.removeFirst())
        }
        guard fits(accounts.sharedCredit, returning(to: nil)) else { return .refused }
        // A sealed file returned its credit when it was set aside.
        if fits(accounts.credit) { return .free }
        releaseAllRetiredStorage()
        return .short(fits(accounts.localCredit) ? .display : .client)
    }

    /// Give a job what it needs or say what it waits for. A job behind
    /// another that is short leaves returning credit to it, so it may reuse
    /// an idle slot but not take credit.
    func admit(
        _ need: ShmStorageNeed, for accounts: WaylandAccounts, mayTakeCredit: Bool = true
    ) -> ShmStorageAdmission {
        guard !stopped, !accounts.disconnected else { return .refused }
        discardRetiredIdle()
        let bytes: Int
        let slots: Int
        switch need {
        case .credit(let count):
            bytes = count
            slots = 0
        case .image(let layout):
            bytes = layout.stored.byteCount
            slots = 1
            if let index = reusableSlot(for: accounts, size: bytes) {
                let slot = idle.remove(at: index)
                if Trace.enabled {
                    Trace.plot("Wayland snapshot reused bytes", Int64(slot.capacity))
                }
                return .held(
                    .image(WaylandShmSnapshot(slot: slot, cache: self, metadata: layout.stored)))
            }
        }
        guard mayTakeCredit || bytes == 0 else { return .short(.client) }
        switch room(for: accounts, bytes: bytes, slots: slots) {
        case .refused: return .refused
        case .short(let shortage): return .short(shortage)
        case .free: break
        }
        switch need {
        case .credit:
            return WaylandCharge(accounts, .snapshots, bytes).map { .held(.credit($0)) } ?? .refused
        case .image(let layout):
            guard let credit = ShmStorageCredit(accounts, bytes: bytes) else { return .refused }
            return ask(credit, for: layout.stored)
        }
    }

    private func ask(
        _ credit: ShmStorageCredit, for metadata: WaylandShmMetadata
    ) -> ShmStorageAdmission {
        if Trace.enabled { Trace.plot("Wayland snapshot allocated bytes", Int64(credit.bytes)) }
        guard let supplier else {
            let slot = Slot(credit: credit)
            return .held(.image(WaylandShmSnapshot(slot: slot, cache: self, metadata: metadata)))
        }
        let request = ShmStorageRequest(credit: credit, metadata: metadata)
        supplier.request(credit.bytes) { [weak self, release = supplier.release] memory in
            self?.answer(request, with: memory, release: release)
        }
        guard let image = request.image else { return .asked(request) }
        request.image = nil
        return .held(.image(image))
    }

    private func answer(
        _ request: ShmStorageRequest, with memory: (any WaylandShmStorage)?,
        release: @escaping WaylandShmStorageSupplier.Release
    ) {
        func makeSlot() -> Slot {
            guard let credit = request.credit.take() else {
                preconditionFailure("snapshot memory was answered twice")
            }
            guard let memory else { return Slot(credit: credit) }
            return Slot(credit: credit, memory: memory, release: release)
        }
        if let index = abandoned.firstIndex(where: { $0 === request }) {
            abandoned.remove(at: index)
            // Keep no reference: a slot nobody can use gives its credit back
            // before the notice.
            recycle(makeSlot())
            creditReturned?()
            return
        }
        let slot = makeSlot()
        let image = WaylandShmSnapshot(slot: slot, cache: self, metadata: request.metadata)
        if let answered = request.answered.take() {
            answered(image)
        } else {
            request.image = image
        }
    }

    /// The job that asked is gone. Its client can still use the memory, and
    /// the credit stays taken until that arrives and is freed.
    func abandon(_ request: ShmStorageRequest) {
        request.answered = nil
        abandoned.append(request)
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
        if stopped {
            retire(slot)
            handBack()
            return
        }
        if slot.accounts.disconnected || slot.memory?.isRetired == true {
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
