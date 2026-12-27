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

/// What paintings draw besides their commands.
@safe struct PaintSources {
    /// Decoded images. One still decoding is missing, and draws nothing.
    var pictures: [UInt64: nucleus.skia.Image] = unsafe [:]
    var effect: (UInt64) -> nucleus.skia.RuntimeEffect? = { _ in nil }
    /// Which images some handles stand for now.
    var dependencies: ([UInt64]) -> PaintImageDependencies = { _ in .init() }
    /// The colors a painting draws, its pictures' included.
    var range: (PaintContentStore.Content) -> ContentRange = {
        $0.needsExtendedRange ? .extended : .standard
    }
}

/// Draws paintings and shadows into images of their own. `PaintedImages`
/// decides which are drawn, what of an older image still holds and how long
/// each is kept.
@safe struct PaintProducer: ContentPainter {
    let recorder: nucleus.skia.Recorder
    let sources: PaintSources

    init(recorder: nucleus.skia.Recorder, sources: PaintSources = PaintSources()) {
        unsafe self.recorder = recorder
        self.sources = sources
    }

    func dependencies(on pictures: [UInt64], headroom: Float) -> PaintImageDependencies {
        var found = sources.dependencies(pictures)
        if pictures.contains(where: { unsafe sources.pictures[$0]?.hasGainmap() == true }) {
            found.headroom = headroom
        }
        return found
    }

    func range(of content: PaintContentStore.Content) -> ContentRange { sources.range(content) }

    func image(
        of production: PaintProduction, as drawing: PaintedImages<SampledImage>.Drawing
    ) -> MadeImage<SampledImage> {
        let held = drawing.key.held
        return unsafe image(width: held.width, height: held.height, range: drawing.key.range) {
            unsafe Self.draw(
                production, as: drawing.key, over: drawing.previous, from: sources, on: $0)
        }
    }

    func image(of shadow: ShadowKey) -> MadeImage<SampledImage> {
        unsafe image(width: shadow.width, height: shadow.height, range: shadow.range) {
            unsafe Self.draw(shadow, on: $0)
        }
    }

    /// An image that `draw` covers.
    private func image(
        width: Int32, height: Int32, range: ContentRange, draw: (nucleus.skia.Canvas) -> Void
    ) -> MadeImage<SampledImage> {
        unsafe recorder.surface(width: width, height: height, range: range).map { surface in
            unsafe draw(surface.getCanvas())
            // The surface is written no more, so its image needs no copy.
            return unsafe SampledImage(surface.imageView())
        }
    }

    // MARK: - Drawing

    /// Cover `canvas`, which has the pixels `key` holds of `production`: all
    /// of them drawn, or `previous` with its damage alone drawn again.
    static func draw(
        _ production: PaintProduction, as key: PaintKey,
        over previous: (image: SampledImage, damage: PlanRect)?, from sources: PaintSources,
        on canvas: nucleus.skia.Canvas
    ) {
        let held = key.held
        let scale = Float(production.scale)
        unsafe repaint(canvas, over: previous, width: held.width, height: held.height) {
            canvas, damage in
            if key.area != nil {
                let place: [Float] = [1, 0, -Float(held.x), 0, 1, -Float(held.y), 0, 0, 1]
                unsafe canvas.concat(place.span)
            }
            if let headroom = key.pictures.headroom { unsafe canvas.setHeadroom(headroom) }
            unsafe PaintRasterizer.draw(
                commands: production.commands(for: key, within: damage),
                payload: production.content.payload, onto: canvas, scaleX: scale, scaleY: scale,
                edges: production.edges, resolveImage: { unsafe sources.pictures[$0] },
                resolveEffect: sources.effect)
        }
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

    /// Cover `canvas` with `shadow`'s blurred rounded rect.
    static func draw(_ shadow: ShadowKey, on canvas: nucleus.skia.Canvas) {
        unsafe canvas.clear(nucleus.skia.Color(r: 0, g: 0, b: 0, a: 0))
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
