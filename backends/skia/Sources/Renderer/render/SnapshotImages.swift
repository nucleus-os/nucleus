internal import FrameExecution
internal import NucleusGraphics
import SkiaGraphiteBridge

/// Copies of what clients showed, kept while something still shows them after
/// the client moved on or went. Nothing can draw one again, so none gives way
/// to other images: one that finds no room is not made.
@safe final class SnapshotImages {
    private let storage: ImageStorage
    private var entries: [UInt64: (image: SampledImage, lease: ImageStorage.Lease)] = [:]
    /// Names are never reused, so a late release finds nothing else.
    private var made: UInt64 = 0

    init(storage: ImageStorage) { self.storage = storage }

    var count: Int { entries.count }

    /// Record a copy of `source` and return its name. Whoever asked releases
    /// it again when the recording comes to nothing.
    func copy(_ source: nucleus.skia.Image, recorder: nucleus.skia.Recorder) -> UInt64? {
        let width = unsafe source.width()
        let height = unsafe source.height()
        guard unsafe source.isValid(), width > 0, height > 0 else { return nil }
        let range: ContentRange = unsafe source.isExtendedRange() ? .extended : .standard
        let bytes = UInt64(width) * UInt64(height) * range.bytesPerPixel
        guard let lease = storage.admit(.snapshot, bytes: bytes, need: .optional) else {
            return nil
        }
        let surface = unsafe recorder.makeOffscreenSurface(width, height, range.surfaceRange)
        guard unsafe surface.isValid() else {
            storage.release(lease)
            return nil
        }
        let canvas = unsafe surface.getCanvas()
        unsafe canvas.clear(nucleus.skia.Color(r: 0, g: 0, b: 0, a: 0))
        let whole = nucleus.skia.RectF(x: 0, y: 0, width: Float(width), height: Float(height))
        unsafe canvas.drawImageRect(source, whole, whole, nucleus.skia.Paint())
        // The surface is written no more, so its image needs no copy.
        let image = unsafe surface.imageView()
        guard unsafe image.isValid() else {
            storage.release(lease)
            return nil
        }
        made += 1
        entries[made] = unsafe (SampledImage(image), lease)
        return made
    }

    /// The image to sample in the recording being made.
    func image(_ name: UInt64) -> nucleus.skia.Image? {
        guard let entry = entries[name] else { return nil }
        storage.read(entry.lease)
        return unsafe entry.image.image
    }

    func release(_ name: UInt64) {
        if let entry = entries.removeValue(forKey: name) { storage.release(entry.lease) }
    }

    func removeAll() {
        for entry in entries.values { storage.release(entry.lease) }
        entries.removeAll()
    }
}
