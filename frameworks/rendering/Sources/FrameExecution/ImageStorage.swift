/// The device memory that one renderer's images take, and which of them give
/// way when there is too little of it.
///
/// An image takes its bytes from when it is admitted until the device has
/// finished the last submission that may read it. Letting go of one that is
/// still being read therefore frees nothing yet, and an image that takes its
/// place overlaps it.
///
/// The ledger holds no image. Whoever owns one admits it before making it,
/// says when a recording reads it, and lets go of it when told to.
package final class ImageStorage {
    /// What an image is for, which decides whether it can give way.
    package enum Use: CaseIterable, Sendable {
        /// A layer's painting, or a tile of one.
        case painting
        case shadow
        /// The stationary stack beneath what changes.
        case group
        /// What an output shows.
        case composition
        /// A client's last content, which nothing can draw again.
        case snapshot
        /// A decoded picture. Paintings made from it would lose it, so its
        /// publisher alone lets go of it.
        case picture

        /// What drawing a byte of the image again costs, next to a byte of a
        /// stack of finished images; nil for one that cannot give way.
        var rebuildCost: Double? {
            switch self {
            case .group: 1
            case .painting: 4
            case .shadow: 8
            case .composition, .snapshot, .picture: nil
            }
        }
    }

    /// What becomes of a frame without the image.
    package enum Need: Sendable {
        /// The frame cannot be drawn.
        case required
        /// It is drawn some other way, or shows less.
        case optional
    }

    package struct Limits: Sendable, Equatable {
        /// What images may take while any of them could give way instead.
        package var budget: UInt64
        /// What they may take at all.
        package var ceiling: UInt64
        /// The pixels an image of the stationary stack has to spare a frame,
        /// beyond the copy it is read with. A frame that adds to the image
        /// needs another pass, however little it adds, which costs a GPU at
        /// its idle clock about as much as drawing a million pixels.
        package var stackSaving: UInt64

        package init(budget: UInt64, ceiling: UInt64, stackSaving: UInt64 = 1 << 20) {
            precondition(budget <= ceiling, "the budget lies within the ceiling")
            self.budget = budget
            self.ceiling = ceiling
            self.stackSaving = stackSaving
        }

        /// For a device with `bytes` of memory of its own, which other
        /// programs and the images clients lend use as well.
        package init(deviceBytes bytes: UInt64, stackSaving: UInt64 = 1 << 20) {
            let ceiling = max(bytes / 2, 256 << 20)
            self.init(
                budget: min(max(bytes / 8, 256 << 20), 1 << 30, ceiling), ceiling: ceiling,
                stackSaving: stackSaving)
        }
    }

    /// Names an admitted image. No two images share one.
    package struct Lease: Hashable, Sendable {
        fileprivate let id: UInt64
    }

    private struct Held {
        let use: Use
        let bytes: UInt64
        /// Set by each read. The lowest gives way first, and among equals the
        /// one read longest ago.
        var worth: Double
        var readAt: UInt64
        /// The newest submission that may read it; nil before the first.
        var lastRead: UInt64?
        let evict: (Lease) -> Void
    }

    /// Bytes let go of that the device may still read.
    private struct Retiring {
        let use: Use
        let bytes: UInt64
        var lastRead: UInt64?
        /// Whether the recording being made reads or draws them.
        var isRecorded: Bool
    }

    package let limits: Limits
    private var held: [UInt64: Held] = [:]
    /// Those of `held` that the recording being made reads or draws.
    private var recorded: Set<UInt64> = []
    private var retiring: [Retiring] = []
    private var admitted: UInt64 = 0
    private var reads: UInt64 = 0
    private var finished: UInt64 = 0
    /// The worth of what gave way last. What is read from then on is worth
    /// more than that, so an image nobody reads gives way in the end, however
    /// much it cost.
    private var floor: Double = 0

    package private(set) var heldBytes: UInt64 = 0
    package private(set) var retiringBytes: UInt64 = 0
    /// The most that was ever taken at once.
    package private(set) var peakBytes: UInt64 = 0
    /// How many images gave way, and how many were refused.
    package private(set) var evictions: UInt64 = 0
    package private(set) var refusals: UInt64 = 0

    package init(limits: Limits) { self.limits = limits }

    package var takenBytes: UInt64 { heldBytes + retiringBytes }

    package func bytes(of use: Use) -> UInt64 {
        held.values.reduce(0) { $0 + ($1.use == use ? $1.bytes : 0) }
            + retiring.reduce(0) { $0 + ($1.use == use ? $1.bytes : 0) }
    }

    // MARK: - Holding an image

    /// Take `bytes` for an image the recording being made draws. Images worth
    /// less give way first, each through the `evict` it was admitted with,
    /// which must not call back into the ledger. Nil, with nothing changed,
    /// when that would not make enough room.
    package func admit(
        _ use: Use, bytes: UInt64, need: Need, evict: @escaping (Lease) -> Void = { _ in }
    ) -> Lease? {
        if bytes > limits.budget || takenBytes > limits.budget - bytes {
            let most = need == .required ? limits.ceiling : limits.budget
            let idle = idleImages()
            let kept = takenBytes - idle.reduce(0) { $0 + $1.bytes }
            guard bytes <= most, kept <= most - bytes else {
                refusals += 1
                return nil
            }
            makeRoom(within: limits.budget > bytes ? limits.budget - bytes : 0, from: idle)
        }
        admitted += 1
        reads += 1
        held[admitted] = Held(
            use: use, bytes: bytes, worth: worth(of: use), readAt: reads, lastRead: nil,
            evict: evict)
        recorded.insert(admitted)
        heldBytes += bytes
        peakBytes = max(peakBytes, takenBytes)
        return Lease(id: admitted)
    }

    /// The recording being made reads the image.
    package func read(_ lease: Lease) {
        guard var image = held[lease.id] else { return }
        reads += 1
        image.readAt = reads
        image.worth = worth(of: image.use)
        held[lease.id] = image
        recorded.insert(lease.id)
    }

    /// The image's owner lets go of it.
    package func release(_ lease: Lease) {
        guard let image = held.removeValue(forKey: lease.id) else { return }
        heldBytes -= image.bytes
        let isRecorded = recorded.remove(lease.id) != nil
        guard isRecorded || (image.lastRead ?? 0) > finished else { return }
        retiring.append(
            Retiring(
                use: image.use, bytes: image.bytes, lastRead: image.lastRead,
                isRecorded: isRecorded))
        retiringBytes += image.bytes
    }

    // MARK: - What the device does

    /// The recording being made was submitted as `serial`, or discarded when
    /// that is nil, and reads nothing then.
    package func settle(submitted serial: UInt64?) {
        if let serial {
            for id in recorded { held[id]?.lastRead = serial }
        }
        recorded.removeAll(keepingCapacity: true)
        for index in retiring.indices where retiring[index].isRecorded {
            retiring[index].isRecorded = false
            if let serial { retiring[index].lastRead = serial }
        }
        dropFinished()
    }

    /// The device finished every submission through `serial`.
    package func finished(through serial: UInt64) {
        guard serial > finished else { return }
        finished = serial
        dropFinished()
    }

    private func dropFinished() {
        retiring.removeAll { image in
            guard !image.isRecorded, (image.lastRead ?? 0) <= finished else { return false }
            retiringBytes -= image.bytes
            return true
        }
    }

    // MARK: - Giving way

    /// The system is short of memory: every image that can be drawn again and
    /// that nothing reads gives way.
    package func relieve() { makeRoom(within: 0, from: idleImages()) }

    private struct Idle {
        let id: UInt64
        let bytes: UInt64
        let worth: Double
        let readAt: UInt64
    }

    /// What can give way now. An image a submission still reads would free
    /// nothing in time, and one the recording being made reads is needed.
    private func idleImages() -> [Idle] {
        held.compactMap { id, image in
            guard image.use.rebuildCost != nil, !recorded.contains(id),
                (image.lastRead ?? 0) <= finished
            else { return nil }
            return Idle(id: id, bytes: image.bytes, worth: image.worth, readAt: image.readAt)
        }
    }

    /// Have images of `idle` give way until no more than `most` is taken.
    private func makeRoom(within most: UInt64, from idle: [Idle]) {
        guard takenBytes > most else { return }
        for image in idle.sorted(by: { ($0.worth, $0.readAt) < ($1.worth, $1.readAt) }) {
            guard takenBytes > most else { return }
            guard let given = held.removeValue(forKey: image.id) else { continue }
            heldBytes -= image.bytes
            floor = max(floor, image.worth)
            evictions += 1
            given.evict(Lease(id: image.id))
        }
    }

    /// What an image read now is worth: what rebuilding each of its bytes
    /// costs, above what gave way last.
    private func worth(of use: Use) -> Double { floor + (use.rebuildCost ?? 0) }
}
