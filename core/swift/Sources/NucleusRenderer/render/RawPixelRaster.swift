internal import NucleusRenderModel
import NucleusSkiaGraphiteBridge

extension RawPixelBuffer {
    /// The buffer as a premultiplied RGBA image, converted once into the
    /// memory the image owns. Nil when the buffer does not hold its geometry
    /// or the image's memory cannot be made.
    func rasterImage() -> nucleus.skia.RasterImage? {
        // A buffer that cannot be converted is refused before its image's
        // memory is allocated.
        guard isWellFormed, let width = Int32(exactly: width), let height = Int32(exactly: height)
        else { return nil }
        var pixels = nucleus.skia.makeRasterPixelsRGBA(width, height)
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
