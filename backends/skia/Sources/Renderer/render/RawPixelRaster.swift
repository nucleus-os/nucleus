internal import RenderModel
import SkiaGraphiteBridge

extension RawPixelBuffer {
    /// The buffer as a premultiplied RGBA image, converted once into the
    /// memory the image owns. Nil when the buffer does not hold its geometry
    /// or the image's memory cannot be made.
    func rasterImage() -> bitmeadow.skia.RasterImage? {
        // A buffer that cannot be converted is refused before its image's
        // memory is allocated.
        guard isWellFormed, let width = Int32(exactly: width), let height = Int32(exactly: height)
        else { return nil }
        var pixels = bitmeadow.skia.makeRasterPixelsRGBA(width, height)
        guard pixels.isValid() else { return nil }
        // The bytes are `pixels`' own memory, which this function alone holds
        // and neither finishes nor releases until the conversion returns.
        let memory = unsafe pixels.bytes()
        let bytes = unsafe UnsafeMutableBufferPointer(
            start: memory.__dataUnsafe(), count: Int(memory.size()))
        var destination = unsafe bytes.mutableSpan
        guard writePremultipliedRGBA(into: &destination) else { return nil }
        let image = pixels.finish()
        return image.isValid() ? image : nil
    }
}
