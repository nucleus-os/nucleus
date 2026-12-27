#if os(Linux) || os(Android) || os(Windows)
import FrameExecution

/// The images that paintings are drawn into. Content that changes takes a new
/// image each time, so one that nothing shows or reads any more is kept for a
/// while and drawn into again, which spares the device an allocation.
///
/// `PaintedImages` decides how long each painting is kept. The image's place in
/// the storage is the painting's until then, and a spare one's afterwards. An
/// image comes back when its last user lets go of it, and is found again by its
/// size, so neither takes longer the more images there are.
final class PaintSurfaces {
    /// An image that nothing uses.
    private struct Idle {
        let backing: CompositionImage.Backing
        let size: CompositionFormat
        /// Its place in the storage; nil until `collect` finds it one.
        var spare: ImageStorage.Lease?
        /// How many submissions there had been by then.
        var since = 0
    }

    private let storage: ImageStorage
    /// By number, which grows in the order they came back.
    private var idle: [Int: Idle] = [:]
    private var returned = 0
    /// The numbers of each size, newest last. Some may be gone from `idle`.
    private var sizes: [CompositionFormat: [Int]] = [:]
    /// The sizes that lost images since `settle` last looked.
    private var changed: Set<CompositionFormat> = []
    /// Those that came back since `collect` last looked, and those it kept,
    /// oldest first. Some may be gone from `idle`.
    private var uncounted: [Int] = []
    private var kept: [Int] = []
    private var submissions = 0
    private var spareBytes: UInt64 = 0
    /// What spare images may take at most. Content that changes its size leaves
    /// ones behind that nothing will ask for.
    private let mostSpareBytes: UInt64

    init(in storage: ImageStorage) {
        self.storage = storage
        mostSpareBytes = storage.limits.budget / 8
    }

    /// An image of exactly `size` that nothing uses, or the one `make` makes.
    /// What it holds does not matter.
    func image(
        _ size: CompositionFormat, make: () throws(CompositionError) -> CompositionImage
    ) throws(CompositionError) -> CompositionImage {
        let image: CompositionImage
        if let backing = take(size) {
            image = CompositionImage(backing)
        } else {
            collect()
            image = try make()
        }
        image.letGo = { [weak self] in self?.comeBack($0, size) }
        return image
    }

    private func take(_ size: CompositionFormat) -> CompositionImage.Backing? {
        while let number = sizes[size]?.popLast() {
            if let found = remove(number) { return found.backing }
        }
        return nil
    }

    /// The storage may be making room just now, so it hears of this in
    /// `collect`.
    private func comeBack(_ backing: CompositionImage.Backing, _ size: CompositionFormat) {
        returned += 1
        idle[returned] = Idle(backing: backing, size: size)
        sizes[size, default: []].append(returned)
        uncounted.append(returned)
    }

    @discardableResult
    private func remove(_ number: Int) -> Idle? {
        guard let found = idle.removeValue(forKey: number) else { return nil }
        if let lease = found.spare {
            storage.release(lease)
            spareBytes -= found.size.bytes
        }
        changed.insert(found.size)
        return found
    }

    /// The storage took back the place of a spare image.
    private func giveWay(_ number: Int) {
        guard let gone = idle.removeValue(forKey: number) else { return }
        spareBytes -= gone.size.bytes
        changed.insert(gone.size)
    }

    /// Keep what nothing uses any more, as far as there is room to spare. The
    /// storage counts what gave way as gone, so this comes before anything else
    /// is made.
    func collect() {
        guard !uncounted.isEmpty else { return }
        for number in uncounted {
            guard let size = idle[number]?.size else { continue }
            let lease = storage.keep(.spare, bytes: size.bytes) { [weak self] _ in
                self?.giveWay(number)
            }
            guard let lease else {
                remove(number)
                continue
            }
            idle[number]?.spare = lease
            idle[number]?.since = submissions
            spareBytes += size.bytes
            kept.append(number)
        }
        uncounted.removeAll(keepingCapacity: true)
        removeOldest { _ in spareBytes > mostSpareBytes }
    }

    /// Let go of those kept longest, up to the first that `goes` says no to.
    private func removeOldest(while goes: (Idle) -> Bool) {
        let end = kept.firstIndex { number in
            guard let oldest = idle[number] else { return false }
            guard goes(oldest) else { return true }
            remove(number)
            return false
        }
        kept.removeFirst(end ?? kept.count)
    }

    /// The submission being made was given to the device, or came to nothing.
    func settle(submitted: Bool) {
        if submitted { submissions += 1 }
        removeOldest {
            storage.isShort || submissions - $0.since >= CompositionRetention.heldFrames
        }
        collect()
        for size in changed {
            sizes[size]?.removeAll { idle[$0] == nil }
            if sizes[size]?.isEmpty == true { sizes[size] = nil }
        }
        changed.removeAll(keepingCapacity: true)
    }

    /// Let go of every image that nothing uses.
    func removeAll() {
        for number in Array(idle.keys) { remove(number) }
        uncounted.removeAll()
        kept.removeAll()
    }
}
#endif
