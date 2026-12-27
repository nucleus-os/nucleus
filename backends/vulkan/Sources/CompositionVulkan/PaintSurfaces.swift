#if os(Linux) || os(Android) || os(Windows)
import FrameExecution
import VulkanC

/// The images that paintings are drawn into. Content that changes takes a new
/// image each time, so one that nothing shows or reads any more is kept for a
/// while and drawn into again, which spares the device an allocation.
///
/// `PaintedImages` decides how long each painting is kept. The image's place in
/// the storage is the painting's until then, and a spare one's afterwards.
final class PaintSurfaces {
    private struct Entry {
        var image: CompositionImage
        let bytes: UInt64
        /// Its place in the storage while nothing shows or reads it.
        var spare: ImageStorage.Lease?
        /// How many submissions in a row did without it since then.
        var unused = 0

        func fits(_ size: CompositionFormat, _ format: VkFormat) -> Bool {
            image.width == size.width && image.height == size.height && image.format == format
        }
    }

    private let storage: ImageStorage
    private var entries: [Entry] = []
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
        _ size: CompositionFormat, format: VkFormat,
        make: () throws(CompositionError) -> CompositionImage
    ) throws(CompositionError) -> CompositionImage {
        for index in entries.indices
        where entries[index].fits(size, format) && takesUnused(index) {
            return entries[index].image
        }
        collect()
        let image = try make()
        entries.append(Entry(image: image, bytes: size.bytes))
        return image
    }

    /// Whether nothing uses the image, which has no spare one's place then.
    private func takesUnused(_ index: Int) -> Bool {
        if let lease = entries[index].spare {
            storage.release(lease)
            entries[index].spare = nil
            return true
        }
        return isKnownUniquelyReferenced(&entries[index].image)
    }

    /// Keep what nothing uses any more, as far as there is room to spare. The
    /// storage counts what gave way as gone, so this comes before anything else
    /// is made.
    func collect() {
        for index in entries.indices.reversed()
        where entries[index].spare == nil && isKnownUniquelyReferenced(&entries[index].image) {
            let lease = storage.keep(.spare, bytes: entries[index].bytes) { [weak self] lease in
                self?.entries.removeAll { $0.spare == lease }
            }
            if let lease {
                entries[index].spare = lease
                entries[index].unused = 0
            } else {
                entries.remove(at: index)
            }
        }
        while storage.bytes(of: .spare) > mostSpareBytes {
            let oldest = entries.lazy.filter { $0.spare != nil }.map(\.unused).max()
            guard let index = entries.firstIndex(where: { $0.spare != nil && $0.unused == oldest })
            else { return }
            removeSpare(at: index)
        }
    }

    private func removeSpare(at index: Int) {
        if let lease = entries.remove(at: index).spare { storage.release(lease) }
    }

    /// The submission being made was given to the device, or came to nothing.
    func settle(submitted: Bool) {
        for index in entries.indices.reversed() where entries[index].spare != nil {
            if submitted { entries[index].unused += 1 }
            if storage.isShort || entries[index].unused >= CompositionRetention.heldFrames {
                removeSpare(at: index)
            }
        }
        collect()
    }

    /// Let go of every image that nothing uses.
    func removeAll() {
        collect()
        for index in entries.indices.reversed() where entries[index].spare != nil {
            removeSpare(at: index)
        }
    }
}
#endif
