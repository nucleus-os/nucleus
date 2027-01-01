internal import FrameExecution
internal import BitmeadowGraphics

/// Copies of what clients showed, kept while something still shows them after
/// the client moved on or went. The composer makes and draws their images.
/// Nothing can draw one again, so none gives way to other images: one that
/// finds no room is not made.
final class SnapshotImages {
    private struct Entry {
        let image: AnyObject
        let range: ContentRange
        let lease: ImageStorage.Lease
    }

    private let storage: ImageStorage
    private var entries: [UInt64: Entry] = [:]
    /// Names are never reused, so a late release finds nothing else.
    private var made: UInt64 = 0

    init(storage: ImageStorage) { self.storage = storage }

    var count: Int { entries.count }

    /// Keep an image of `format` that `make` makes, for a copy to be drawn
    /// into, and return it with its name. Whoever asked releases it again when
    /// it is not drawn.
    func make(
        _ format: CompositionFormat, by make: () -> MadeImage<AnyObject>
    ) -> (name: UInt64, image: AnyObject)? {
        let copy = storage.make(.snapshot, bytes: format.bytes, need: .optional, make)
        guard let (image, lease) = copy.image else { return nil }
        made += 1
        entries[made] = Entry(image: image, range: format.range, lease: lease)
        return (made, image)
    }

    /// The colors a copy holds, which are those its client showed.
    func range(of name: UInt64) -> ContentRange { entries[name]?.range ?? .standard }

    /// The image for the submission being made to sample.
    func image(_ name: UInt64) -> AnyObject? {
        guard let entry = entries[name] else { return nil }
        storage.read(entry.lease)
        return entry.image
    }

    func release(_ name: UInt64) {
        if let entry = entries.removeValue(forKey: name) { storage.release(entry.lease) }
    }

    func removeAll() {
        for entry in entries.values { storage.release(entry.lease) }
        entries.removeAll()
    }
}
