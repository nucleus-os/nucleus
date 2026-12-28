internal import FrameExecution
internal import NucleusGraphics
import SkiaGraphiteBridge

/// Copies of what clients showed, kept while something still shows them after
/// the client moved on or went. Nothing can draw one again, so none gives way
/// to other images: one that finds no room is not made.
@safe final class SnapshotImages {
    private struct Entry {
        enum Content {
            /// Graphite drew it.
            case graphite(SampledImage)
            /// A composer did, into an image of its own.
            case composed(AnyObject)
        }

        let content: Content
        let range: ContentRange
        let lease: ImageStorage.Lease
    }

    private let storage: ImageStorage
    private var entries: [UInt64: Entry] = [:]
    /// Names are never reused, so a late release finds nothing else.
    private var made: UInt64 = 0

    init(storage: ImageStorage) { self.storage = storage }

    var count: Int { entries.count }

    /// Record a copy of `source`, which shows colors of `range`, and return its
    /// name. Whoever asked releases it again when the recording comes to
    /// nothing.
    func copy(
        _ source: nucleus.skia.Image, range: ContentRange, recorder: nucleus.skia.Recorder
    ) -> UInt64? {
        let width = unsafe source.width()
        let height = unsafe source.height()
        guard unsafe source.isValid(), width > 0, height > 0 else { return nil }
        let format = CompositionFormat(width: width, height: height, range: range)
        let copy = unsafe storage.make(.snapshot, bytes: format.bytes, need: .optional) {
            unsafe recorder.surface(width: width, height: height, range: format.range)
        }
        guard let (surface, lease) = unsafe copy.image else { return nil }
        let canvas = unsafe surface.getCanvas()
        unsafe canvas.clear(nucleus.skia.Color(r: 0, g: 0, b: 0, a: 0))
        let whole = nucleus.skia.RectF(x: 0, y: 0, width: Float(width), height: Float(height))
        unsafe canvas.drawImageRect(source, whole, whole, nucleus.skia.Paint())
        // The surface is written no more, so its image needs no copy.
        return unsafe keep(.graphite(SampledImage(surface.imageView())), format.range, lease)
    }

    /// Keep an image of `format` that `make` makes, for a composer to draw a
    /// copy into, and return it with its name. Whoever asked releases it again
    /// when it is not drawn.
    func make(
        _ format: CompositionFormat, by make: () -> MadeImage<AnyObject>
    ) -> (name: UInt64, image: AnyObject)? {
        let copy = storage.make(.snapshot, bytes: format.bytes, need: .optional, make)
        guard let (image, lease) = copy.image else { return nil }
        return (keep(.composed(image), format.range, lease), image)
    }

    private func keep(
        _ content: Entry.Content, _ range: ContentRange, _ lease: ImageStorage.Lease
    ) -> UInt64 {
        made += 1
        entries[made] = Entry(content: content, range: range, lease: lease)
        return made
    }

    /// The colors a copy holds, which are those its client showed.
    func range(of name: UInt64) -> ContentRange { entries[name]?.range ?? .standard }

    /// The image for Graphite to sample in the recording being made.
    func image(_ name: UInt64) -> nucleus.skia.Image? {
        guard let entry = entries[name], case .graphite(let image) = entry.content
        else { return nil }
        storage.read(entry.lease)
        return unsafe image.image
    }

    /// The image for the composer to sample in the submission being made.
    func composed(_ name: UInt64) -> AnyObject? {
        guard let entry = entries[name], case .composed(let image) = entry.content
        else { return nil }
        storage.read(entry.lease)
        return image
    }

    func release(_ name: UInt64) {
        if let entry = entries.removeValue(forKey: name) { storage.release(entry.lease) }
    }

    func removeAll() {
        for entry in entries.values { storage.release(entry.lease) }
        entries.removeAll()
    }
}
