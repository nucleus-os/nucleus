package import FrameExecution
internal import NucleusGraphics
import SkiaGraphiteBridge

/// Images of a recorder's own. Graphite allocates each at once and reports
/// only that it could not: within the size a texture can have, the device had
/// no memory for it.
extension nucleus.skia.Recorder {
    /// A surface to draw into, which holds `range`'s colors.
    func surface(
        width: Int32, height: Int32, range: ContentRange
    ) -> MadeImage<nucleus.skia.Surface> {
        guard unsafe isTextureSize(width, height) else { return unsafe .unsupported }
        let surface = unsafe makeOffscreenSurface(width, height, range.surfaceRange)
        return unsafe surface.isValid() ? .made(surface) : .unavailable
    }

    /// A texture that the recording being made fills with `raster`.
    package func texture(of raster: nucleus.skia.RasterImage) -> MadeImage<nucleus.skia.Image> {
        guard raster.isValid(), unsafe isTextureSize(raster.width(), raster.height())
        else { return unsafe .unsupported }
        let image = unsafe makeTextureImage(raster)
        return unsafe image.isValid() ? .made(image) : .unavailable
    }

    private func isTextureSize(_ width: Int32, _ height: Int32) -> Bool {
        let longest = unsafe maxTextureSize()
        return width > 0 && height > 0 && width <= longest && height <= longest
    }
}
