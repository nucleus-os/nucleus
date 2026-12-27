internal import FrameExecution
internal import FramePlanning
internal import NucleusGraphics
internal import RenderModel
import SkiaGraphiteBridge

/// An image that frames sample, confined to its recorder. Skia keeps the
/// backing for submitted uses after its last owner lets go.
@safe struct SampledImage {
    let image: nucleus.skia.Image

    init(_ image: nucleus.skia.Image) { unsafe self.image = image }
}

/// Draws paintings and shadows into images of their own. `PaintedImages`
/// decides which are drawn, what of an older image still holds and how long
/// each is kept.
@safe struct PaintProducer {
    let recorder: nucleus.skia.Recorder

    init(recorder: nucleus.skia.Recorder) { unsafe self.recorder = recorder }

    /// Draw what `drawing` asks for of `production`. Nil when the device makes
    /// no such image.
    func image(
        of production: PaintProduction, as drawing: PaintedImages<SampledImage>.Drawing,
        resolveImage: (UInt64) -> nucleus.skia.Image?,
        resolveEffect: (UInt64) -> nucleus.skia.RuntimeEffect?
    ) -> SampledImage? {
        let key = drawing.key
        let held = key.held
        let surface = unsafe recorder.makeOffscreenSurface(
            held.width, held.height, key.range.surfaceRange)
        guard unsafe surface.isValid() else { return nil }
        let scale = Float(production.scale)
        unsafe Self.repaint(
            surface.getCanvas(), over: drawing.previous, width: held.width, height: held.height
        ) { canvas, damage in
            if key.area != nil {
                let place: [Float] = [1, 0, -Float(held.x), 0, 1, -Float(held.y), 0, 0, 1]
                unsafe canvas.concat(place.span)
            }
            if let headroom = key.pictures.headroom { unsafe canvas.setHeadroom(headroom) }
            unsafe PaintRasterizer.draw(
                commands: production.commands(for: key, within: damage),
                payload: production.content.payload, onto: canvas, scaleX: scale, scaleY: scale,
                edges: production.edges, resolveImage: resolveImage, resolveEffect: resolveEffect)
        }
        return unsafe Self.finished(surface)
    }

    func image(of shadow: ShadowKey) -> SampledImage? {
        let surface = unsafe recorder.makeOffscreenSurface(
            shadow.width, shadow.height, shadow.range.surfaceRange)
        guard unsafe surface.isValid() else { return nil }
        let canvas = unsafe surface.getCanvas()
        unsafe canvas.clear(nucleus.skia.Color(r: 0, g: 0, b: 0, a: 0))
        unsafe Self.draw(shadow, on: canvas)
        return unsafe Self.finished(surface)
    }

    /// The surface is written no more, so its image needs no copy.
    private static func finished(_ surface: nucleus.skia.Surface) -> SampledImage? {
        let image = unsafe surface.imageView()
        return unsafe image.isValid() ? SampledImage(image) : nil
    }

    /// Draw a cleared `canvas` whole, or `previous` with its damage alone
    /// drawn again.
    ///
    /// The damage clips the complete command list, so nested save, restore and
    /// clip commands cannot escape it.
    static func repaint(
        _ canvas: nucleus.skia.Canvas, over previous: (image: SampledImage, damage: PlanRect)?,
        width: Int32, height: Int32, draw: (nucleus.skia.Canvas, PlanRect?) -> Void
    ) {
        var clear = nucleus.skia.Color()
        clear.a = 0
        guard let previous else {
            unsafe canvas.clear(clear)
            unsafe draw(canvas, nil)
            return
        }
        let full = nucleus.skia.RectF(x: 0, y: 0, width: Float(width), height: Float(height))
        unsafe canvas.drawImage(previous.image.image, full, 1)
        unsafe canvas.save()
        let damage = FramePlanRenderer.rectF(previous.damage)
        unsafe canvas.clipRect(damage, false)
        var paint = nucleus.skia.Paint()
        paint.color = clear
        paint.alpha = 1
        paint.blend = .src
        unsafe canvas.drawRect(damage, paint)
        unsafe draw(canvas, previous.damage)
        unsafe canvas.restore()
    }

    /// Draw `shadow`'s blurred rounded rect onto its cleared canvas.
    static func draw(_ shadow: ShadowKey, on canvas: nucleus.skia.Canvas) {
        let rect = nucleus.skia.RectF(
            x: shadow.shape.x, y: shadow.shape.y, width: shadow.shape.z, height: shadow.shape.w)
        var paint = nucleus.skia.Paint()
        paint.color = nucleus.skia.Color(
            r: shadow.color.x, g: shadow.color.y, b: shadow.color.z, a: shadow.color.w)
        paint.blurSigma = shadow.blurSigma
        let radii = nucleus.skia.RRectRadii(
            topLeft: shadow.cornerRadii.x, topRight: shadow.cornerRadii.y,
            bottomRight: shadow.cornerRadii.z, bottomLeft: shadow.cornerRadii.w)
        unsafe canvas.drawRRect(rect, radii, paint)
    }
}
