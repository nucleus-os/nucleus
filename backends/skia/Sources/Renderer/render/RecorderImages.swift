package import FrameExecution
import SkiaGraphiteBridge

extension nucleus.skia.Recorder {
    /// A texture of the recorder's own that the recording being made fills with
    /// `raster`. Graphite allocates it at once and reports only that it could
    /// not: within the size a texture can have, the device had no memory for it.
    package func texture(of raster: nucleus.skia.RasterImage) -> MadeImage<nucleus.skia.Image> {
        let longest = unsafe maxTextureSize()
        guard raster.isValid(), raster.width() <= longest, raster.height() <= longest
        else { return unsafe .unsupported }
        let image = unsafe makeTextureImage(raster)
        return unsafe image.isValid() ? .made(image) : .unavailable
    }
}
