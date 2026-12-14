internal import NucleusFramePlanning
import NucleusSkiaGraphiteBridge

package struct CaptureOverlay: Sendable {
    package var rgbaPixels: [UInt8]
    package var width: Int32
    package var height: Int32
    package var x: Int32
    package var y: Int32

    package init(
        rgbaPixels: [UInt8],
        width: Int32,
        height: Int32,
        x: Int32,
        y: Int32
    ) {
        self.rgbaPixels = rgbaPixels
        self.width = width
        self.height = height
        self.x = x
        self.y = y
    }

    /// Draw `overlay`, positioned in output pixels, over a copy of `source`
    /// scaled into `surface`.
    func draw(
        onto surface: nucleus.skia.Surface,
        recorder: nucleus.skia.Recorder, source: FrameCopyRegion?,
        sourceWidth: Int32, sourceHeight: Int32
    ) -> Bool {
        let overlay = self
        guard overlay.width > 0, overlay.height > 0,
            overlay.rgbaPixels.count >= Int(overlay.width) * Int(overlay.height) * 4
        else { return false }
        let region =
            source ?? FrameCopyRegion(x: 0, y: 0, width: sourceWidth, height: sourceHeight)
        guard region.width > 0, region.height > 0 else { return false }
        let decoded = nucleus.skia.makeRasterImageRGBA(
            overlay.width, overlay.height, overlay.rgbaPixels.span)
        let image = unsafe recorder.makeTextureImage(decoded)
        guard unsafe image.isValid() else { return false }
        let scaleX = Float(unsafe surface.width()) / Float(region.width)
        let scaleY = Float(unsafe surface.height()) / Float(region.height)
        var src = nucleus.skia.RectF()
        src.width = Float(overlay.width)
        src.height = Float(overlay.height)
        var dst = nucleus.skia.RectF()
        dst.x = Float(overlay.x - region.x) * scaleX
        dst.y = Float(overlay.y - region.y) * scaleY
        dst.width = Float(overlay.width) * scaleX
        dst.height = Float(overlay.height) * scaleY
        var paint = nucleus.skia.Paint()
        paint.blend = nucleus.skia.BlendMode.srcOver
        unsafe surface.getCanvas().drawImageRect(image, src, dst, paint)
        return true
    }
}
