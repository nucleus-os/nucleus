internal import FrameExecution
internal import NucleusRendering
internal import FramePlanning
internal import NucleusGraphics
internal import RenderModel
import SkiaGraphiteBridge

/// The pointer image as a texture, converted and uploaded once per image.
///
/// One pointer image shows on every output and in every capture, so only
/// the latest is kept. An image is recognized by its pixels: a cursor that
/// shares the kept one's storage compares without reading them.
///
/// The upload belongs to the recording that first draws the image. A
/// recording that is never submitted takes the upload with it, so its owner
/// discards the texture whenever it discards a recording.
@safe struct CursorTexture {
    typealias Upload = (nucleus.skia.RasterImage) -> MadeImage<nucleus.skia.Image>

    private let storage: ImageStorage
    private let upload: Upload
    private var pixels: [UInt8] = []
    private var width: Int32 = 0
    private var height: Int32 = 0
    private var image: nucleus.skia.Image?
    /// The place of `image`.
    private var hold: ImageStorage.Hold?

    /// `upload` fills a texture in the recording being made.
    init(storage: ImageStorage, upload: @escaping Upload) {
        self.storage = storage
        unsafe self.upload = upload
    }

    /// Forget the texture: its upload was in a recording that never ran, or
    /// the context that holds it is going away.
    mutating func discard() {
        unsafe image = nil
        hold = nil
        pixels = []
    }

    /// Draw `cursor`, positioned in output pixels, over `surface`, all of which
    /// shows `region` of the output.
    mutating func draw(
        _ cursor: OutputCursor, onto surface: nucleus.skia.Surface, showing region: RegionRect
    ) -> Bool {
        guard region.width > 0, region.height > 0, let image = unsafe texture(for: cursor)
        else { return false }
        let scaleX = Float(unsafe surface.width()) / Float(region.width)
        let scaleY = Float(unsafe surface.height()) / Float(region.height)
        var src = nucleus.skia.RectF()
        src.width = Float(cursor.width)
        src.height = Float(cursor.height)
        var dst = nucleus.skia.RectF()
        dst.x = Float(cursor.x - region.x) * scaleX
        dst.y = Float(cursor.y - region.y) * scaleY
        dst.width = Float(cursor.width) * scaleX
        dst.height = Float(cursor.height) * scaleY
        var paint = nucleus.skia.Paint()
        paint.blend = nucleus.skia.BlendMode.srcOver
        unsafe surface.getCanvas().drawImageRect(image, src, dst, paint)
        return true
    }

    private mutating func texture(for cursor: OutputCursor) -> nucleus.skia.Image? {
        if let image = unsafe image, cursor.width == width, cursor.height == height,
            cursor.pixels == pixels
        {
            hold?.read()
            return unsafe image
        }
        guard cursor.width > 0, cursor.height > 0,
            let raster = RawPixelBuffer(
                width: Int(cursor.width), height: Int(cursor.height),
                order: .bgra, isPremultiplied: true, pixels: cursor.pixels
            ).rasterImage()
        else { return nil }
        // The one it replaces goes first, should both not fit.
        discard()
        let made = unsafe storage.make(
            .pointer, bytes: raster.pixelStorageBytes(), need: .required
        ) { unsafe upload(raster) }
        guard let (uploaded, lease) = unsafe made.image else { return nil }
        unsafe image = uploaded
        hold = ImageStorage.Hold(lease, in: storage)
        pixels = cursor.pixels
        width = cursor.width
        height = cursor.height
        return unsafe uploaded
    }
}
