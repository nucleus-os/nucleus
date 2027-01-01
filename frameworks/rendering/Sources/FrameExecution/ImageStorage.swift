internal import RenderModel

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
///
/// An image that a frame cannot do without can still find no room, or the
/// device can have no memory for it. The ledger then runs short for a while:
/// what is kept only to save work is let go of, so that the frame, asked for
/// again, needs no more than it cannot be drawn without.
package final class ImageStorage {
    /// What an image is for, which decides whether it can give way.
    package enum Use: CaseIterable, Sendable {
        /// A layer's painting, or a tile of one.
        case painting
        /// The stationary stack beneath what changes.
        case group
        /// The filtered half size of what lies beneath an output's materials.
        case filtered
        /// What an output shows.
        case composition
        /// A client's last content, which nothing can draw again.
        case snapshot
        /// A decoded picture. Paintings made from it would lose it, so its
        /// publisher alone lets go of it.
        case picture
        /// The pointer's picture.
        case pointer
        /// A table that the final pass reads.
        case table
        /// What a copy of a frame, or of a client's content, is drawn into
        /// until whoever asked for it has it.
        case capture
        /// What one recording draws into and reads, and no other.
        case scratch
        /// Backing that shows nothing any more, kept for another image.
        case spare

        /// What drawing a byte of the image again costs, next to a byte of a
        /// stack of finished images; nil for one that cannot give way.
        var rebuildCost: Double? {
            switch self {
            case .spare: 0
            case .group: 1
            // Four bytes of the composition are drawn again for each.
            case .painting, .filtered: 4
            case .composition, .snapshot, .picture, .pointer, .table, .capture, .scratch: nil
            }
        }
    }

    /// What becomes of whatever asked for the image without it.
    package enum Need: Sendable {
        /// It cannot be drawn.
        case required
        /// It is drawn some other way, or shows less.
        case optional
    }

    package struct Limits: Sendable, Equatable {
        /// What images may take while any of them could give way instead.
        package var budget: UInt64
        /// What they may take at all.
        package var ceiling: UInt64
        /// How many there may be at once, however small: each can take one of
        /// the few allocations a device has.
        package var images: Int
        /// The pixels an image of the stationary stack has to spare a frame,
        /// beyond the copy it is read with. A frame that adds to the image
        /// needs another pass, however little it adds.
        package var stackSaving: UInt64

        package init(
            budget: UInt64, ceiling: UInt64, images: Int = .max,
            stackSaving: UInt64 = FrameComposition.passCost
        ) {
            precondition(budget <= ceiling, "the budget lies within the ceiling")
            precondition(images > 0, "a renderer has images")
            self.budget = budget
            self.ceiling = ceiling
            self.images = images
            self.stackSaving = stackSaving
        }

        /// For a device with `bytes` of memory of its own, which other
        /// programs and the images clients lend use as well. A program may make
        /// `allocations` of it at once. Half of them are left to clients'
        /// images, buffers and what a painter keeps for itself.
        package init(
            deviceBytes bytes: UInt64, allocations: UInt32 = .max,
            stackSaving: UInt64 = FrameComposition.passCost
        ) {
            let ceiling = max(bytes / 2, 256 << 20)
            self.init(
                budget: min(max(bytes / 8, 256 << 20), 1 << 30, ceiling), ceiling: ceiling,
                images: max(Int(allocations / 2), 1), stackSaving: stackSaving)
        }
    }

    /// Names one admitted allocation. Only one live image may use it.
    package struct Lease: Hashable, Sendable {
        fileprivate let id: UInt64
    }

    /// The place of an image that goes with its last owner.
    package final class Hold {
        private let storage: ImageStorage
        private let lease: Lease

        package init(_ lease: Lease, in storage: ImageStorage) {
            self.storage = storage
            self.lease = lease
        }

        deinit { storage.release(lease) }

        /// The recording being made reads the image.
        package func read() { storage.read(lease) }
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
    private(set) var finished: UInt64 = 0
    /// The worth of what gave way last. What is read from then on is worth
    /// more than that, so an image nobody reads gives way in the end, however
    /// much it cost.
    private var floor: Double = 0
    /// The submitted recordings the ledger still runs short for. Trying again
    /// what was given up costs a frame when it still does not fit, so that is
    /// left to about once a second.
    private var shortRecordings = 0
    private static let shortSpan = 60
    /// Whether the device had no memory for an image of the recording being
    /// made.
    package private(set) var deviceIsFull = false

    package private(set) var heldBytes: UInt64 = 0
    package private(set) var retiringBytes: UInt64 = 0
    /// The most that was ever taken at once.
    package private(set) var peakBytes: UInt64 = 0
    /// How many images gave way, and how many were refused.
    package private(set) var evictions: UInt64 = 0
    package private(set) var refusals: UInt64 = 0
    /// How often what needed an image could not have it for now.
    package private(set) var shortages: UInt64 = 0

    /// Whether what only saves work is to be let go of.
    package var isShort: Bool { shortRecordings > 0 }

    package init(limits: Limits) { self.limits = limits }

    package var takenBytes: UInt64 { heldBytes + retiringBytes }

    /// How many images there are, with those the device may still read.
    package var takenImages: Int { held.count + retiring.count }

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
        if bytes > limits.budget || takenBytes > limits.budget - bytes
            || takenImages >= limits.images
        {
            let idle = idleImages()
            let most = need == .required ? limits.ceiling : limits.budget
            guard bytes <= most,
                takenBytes - idle.reduce(0, { $0 + $1.bytes }) <= most - bytes,
                takenImages - idle.count < limits.images
            else {
                refusals += 1
                if need == .required, bytes <= most { runShort() }
                return nil
            }
            makeRoom(
                within: limits.budget > bytes ? limits.budget - bytes : 0,
                images: limits.images - 1, from: idle)
        }
        let lease = hold(use, bytes: bytes, evict: evict)
        recorded.insert(lease.id)
        return lease
    }

    /// Take `bytes` for an image that is there already, and that nothing reads.
    /// It is kept only where there is room to spare: nil otherwise, with
    /// nothing changed.
    package func keep(
        _ use: Use, bytes: UInt64, evict: @escaping (Lease) -> Void
    ) -> Lease? {
        guard !isShort, bytes <= limits.budget, takenBytes <= limits.budget - bytes,
            takenImages < limits.images
        else { return nil }
        return hold(use, bytes: bytes, evict: evict)
    }

    /// Transfer a replaced composition to the spare pool. It stays
    /// charged, and neither eviction nor reuse may pass its last reader.
    package func setAside(_ lease: Lease, evict: @escaping (Lease) -> Void) -> Bool {
        guard !isShort, takenBytes <= limits.budget, !isRecorded(lease),
            let old = held[lease.id], old.use == .composition
        else { return false }
        held[lease.id] = Held(
            use: .spare, bytes: old.bytes, worth: worth(of: .spare), readAt: old.readAt,
            lastRead: old.lastRead, evict: evict)
        return true
    }

    /// A spare can become the next composition once its last submission
    /// has finished. Record a read only if the device makes the image.
    package func reclaim(_ lease: Lease) -> Bool {
        guard !isShort, !isRecorded(lease), let old = held[lease.id],
            old.use == .spare, (old.lastRead ?? 0) <= finished
        else { return false }
        held[lease.id] = Held(
            use: .composition, bytes: old.bytes, worth: worth(of: .composition),
            readAt: old.readAt, lastRead: nil, evict: { _ in })
        return true
    }

    private func hold(
        _ use: Use, bytes: UInt64, evict: @escaping (Lease) -> Void
    ) -> Lease {
        admitted += 1
        reads += 1
        held[admitted] = Held(
            use: use, bytes: bytes, worth: worth(of: use), readAt: reads, lastRead: nil,
            evict: evict)
        heldBytes += bytes
        peakBytes = max(peakBytes, takenBytes)
        return Lease(id: admitted)
    }

    /// Admit an image and have the device make it. One that is larger than
    /// all that images may take is as good as one the device cannot make. With
    /// no room for it, or no memory, nothing changed.
    package func make<Image>(
        _ use: Use, bytes: UInt64, need: Need, evict: @escaping (Lease) -> Void = { _ in },
        _ make: () -> MadeImage<Image>
    ) -> MadeImage<(image: Image, lease: Lease)> {
        guard bytes <= limits.ceiling else {
            refusals += 1
            return .unsupported
        }
        guard let lease = admit(use, bytes: bytes, need: need, evict: evict) else {
            return .unavailable
        }
        let made = make()
        if case .made(let image) = made { return .made((image, lease)) }
        // There is no image for the recording to read.
        recorded.remove(lease.id)
        release(lease)
        if case .unsupported = made { return .unsupported }
        deviceRefused()
        return .unavailable
    }

    /// The device had no memory for an image that the limits have room for:
    /// other programs took it. Once the recording being made is settled, every
    /// image that nothing reads gives way.
    package func deviceRefused() {
        refusals += 1
        deviceIsFull = true
        runShort()
    }

    private func runShort() {
        shortages += 1
        shortRecordings = Self.shortSpan
    }

    /// Whether the recording being made still needs this image.
    func isRecorded(_ lease: Lease) -> Bool { recorded.contains(lease.id) }

    /// The recording being made reads the image.
    package func read(_ lease: Lease) {
        // Many paintings lie on one page, and each reads it.
        guard !isRecorded(lease), var image = held[lease.id] else { return }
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
        if serial != nil, shortRecordings > 0 { shortRecordings -= 1 }
        dropFinished()
        if deviceIsFull {
            deviceIsFull = false
            relieve()
        }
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
    package func relieve() { makeRoom(within: 0, images: 0, from: idleImages()) }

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

    /// Have images of `idle` give way until no more than `most` bytes and
    /// `images` images are taken.
    private func makeRoom(within most: UInt64, images: Int, from idle: [Idle]) {
        guard takenBytes > most || takenImages > images else { return }
        for image in idle.sorted(by: { ($0.worth, $0.readAt) < ($1.worth, $1.readAt) }) {
            guard takenBytes > most || takenImages > images else { return }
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

/// What came of asking for an image.
package enum MadeImage<Image> {
    case made(Image)
    /// No such image can be made, however much memory there is.
    case unsupported
    /// There is no memory for it now.
    case unavailable

    /// The image, for whoever does without it either way.
    package var image: Image? {
        if case .made(let image) = self { image } else { nil }
    }

    package func map<Other>(_ transform: (Image) -> Other) -> MadeImage<Other> {
        switch self {
        case .made(let image): .made(transform(image))
        case .unsupported: .unsupported
        case .unavailable: .unavailable
        }
    }
}
