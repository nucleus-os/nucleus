package import FrameExecution
package import FramePlanning
package import NucleusGraphics
package import RenderModel
import SkiaGraphiteBridge

/// An image that frames sample, confined to its recorder. Skia keeps the
/// backing for submitted uses after its last owner lets go.
@safe package struct SampledImage {
    let image: nucleus.skia.Image
    /// What a `FrameComposer` samples the same pixels through; nil for an image
    /// that only Graphite can draw.
    package let native: AnyObject?

    package init(_ image: nucleus.skia.Image, native: AnyObject? = nil) {
        unsafe self.image = image
        self.native = native
    }
}

/// What paintings draw besides their commands.
@safe package struct PaintSources {
    /// Decoded images. One still decoding is missing, and draws nothing.
    ///
    /// Swift does not import a declaration of another module that has a
    /// dictionary of C++ values in its type, so `show` sets them there.
    var pictures: [UInt64: nucleus.skia.Image] = unsafe [:]
    /// The sources of the effects they draw with.
    package var effects: [UInt64: RuntimeEffectSource]
    private let compiled: CompiledEffects
    /// Which images some handles stand for now.
    package var versions: ([UInt64]) -> PaintImageDependencies
    /// The colors a painting draws, its pictures' included.
    package var range: (PaintContentStore.Content) -> ContentRange

    package init(
        effects: [UInt64: RuntimeEffectSource] = [:],
        compiled: CompiledEffects = CompiledEffects(),
        versions: @escaping ([UInt64]) -> PaintImageDependencies = { _ in .init() },
        range: @escaping (PaintContentStore.Content) -> ContentRange = {
            $0.needsExtendedRange ? .extended : .standard
        }
    ) {
        self.effects = effects
        self.compiled = compiled
        self.versions = versions
        self.range = range
    }

    /// Have `handle` draw `picture`, or nothing.
    package mutating func show(_ picture: SampledImage?, for handle: UInt64) {
        unsafe pictures[handle] = unsafe picture?.image
    }

    func effect(_ handle: UInt64) -> nucleus.skia.RuntimeEffect? {
        effects[handle].flatMap { compiled.program(handle, of: $0) }
    }

    /// What `handles` stand for, shown at `headroom` where one has a gain map.
    package func dependencies(
        on handles: [UInt64], headroom: Float
    ) -> PaintImageDependencies {
        var found = versions(handles)
        if handles.contains(where: { unsafe pictures[$0]?.hasGainmap() == true }) {
            found.headroom = headroom
        }
        return found
    }
}

/// Draws paintings and shadows into images of their own. `PaintedImages`
/// decides which are drawn, what of an older image still holds and how long
/// each is kept.
@safe package struct PaintProducer: ContentPainter {
    let recorder: nucleus.skia.Recorder
    let sources: PaintSources

    init(recorder: nucleus.skia.Recorder, sources: PaintSources = PaintSources()) {
        unsafe self.recorder = recorder
        self.sources = sources
    }

    package func dependencies(
        on pictures: [UInt64], headroom: Float
    ) -> PaintImageDependencies { sources.dependencies(on: pictures, headroom: headroom) }

    package func range(of content: PaintContentStore.Content) -> ContentRange {
        sources.range(content)
    }

    package func image(
        of production: PaintProduction, as drawing: PaintedImages<SampledImage>.Drawing
    ) -> MadeImage<SampledImage> {
        let held = drawing.key.held
        return unsafe image(width: held.width, height: held.height, range: drawing.key.range) {
            unsafe Self.draw(
                production, as: drawing.key, over: drawing.previous, from: sources, on: $0)
        }
    }

    package func image(of shadow: ShadowKey) -> MadeImage<SampledImage> {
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
    /// of them drawn, or `previous` with its damage alone drawn again. The
    /// canvas can take another drawing afterwards.
    package static func draw(
        _ production: PaintProduction, as key: PaintKey,
        over previous: (image: SampledImage, damage: PlanRect)?, from sources: PaintSources,
        on canvas: nucleus.skia.Canvas
    ) {
        let held = key.held
        let scale = Float(production.scale)
        unsafe canvas.save()
        defer { unsafe canvas.restore() }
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
                resolveEffect: { sources.effect($0) })
        }
    }

    /// Draw all of `canvas`, whatever it held, or `previous` with its damage
    /// alone drawn again.
    ///
    /// The damage clips the complete command list, so nested save, restore and
    /// clip commands cannot escape it.
    static func repaint(
        _ canvas: nucleus.skia.Canvas, over previous: (image: SampledImage, damage: PlanRect)?,
        width: Int32, height: Int32, draw: (nucleus.skia.Canvas, PlanRect?) -> Void
    ) {
        var clear = nucleus.skia.Color()
        clear.a = 0
        unsafe canvas.clear(clear)
        guard let previous else {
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
    package static func draw(_ shadow: ShadowKey, on canvas: nucleus.skia.Canvas) {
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
