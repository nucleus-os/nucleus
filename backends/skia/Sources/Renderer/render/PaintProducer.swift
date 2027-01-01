package import FrameExecution
package import BitmeadowGraphics
package import RenderModel
import SkiaGraphiteBridge

/// An image that frames sample, confined to its recorder. Skia keeps the
/// backing for submitted uses after its last owner lets go.
@safe package struct SampledImage {
    let image: bitmeadow.skia.Image
    /// What a `FrameComposer` samples the same pixels through; nil for an image
    /// that only Graphite can draw.
    package let native: AnyObject?

    package init(_ image: bitmeadow.skia.Image, native: AnyObject? = nil) {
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
    var pictures: [UInt64: bitmeadow.skia.Image] = unsafe [:]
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

    func effect(_ handle: UInt64) -> bitmeadow.skia.RuntimeEffect? {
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

/// Draws paintings into images of their own, which the composer makes.
/// `PaintedImages` decides which are drawn, what of an older image still holds
/// and how long each is kept.
@safe package enum PaintProducer {
    @safe private final class Glyphs: AtlasRun {
        let run: bitmeadow.skia.LabelRun
        let count: Int
        let color: Color

        init?(_ command: PaintCommand, scale: Float) {
            unsafe self.run = bitmeadow.skia.LabelRun(
                command.textLayoutHandle, command.w * scale, scale)
            count = unsafe Int(run.count())
            color = command.color
            if count == 0 { return nil }
        }

        func inkRows(_ index: Int) -> [UInt8]? {
            let height = unsafe run.at(Int32(index)).height
            var rows = [UInt8](repeating: 0, count: 2 * Int(height))
            var destination = rows.mutableSpan
            guard unsafe run.inkRows(Int32(index), PaintRasterizer.paintColor(color), &destination)
            else { return nil }
            return rows
        }

        func glyph(_ index: Int) -> AtlasGlyph {
            let ink = unsafe run.at(Int32(index))
            return AtlasGlyph(
                face: ink.face, options: ink.options, glyph: ink.glyph, size: ink.size,
                phaseX: ink.phaseX, phaseY: ink.phaseY,
                area: RegionRect(x: ink.x, y: ink.y, width: ink.width, height: ink.height))
        }
    }

    package static func glyphs(of production: PaintProduction) -> (any AtlasRun)? {
        guard let command = label(of: production) else { return nil }
        return Glyphs(command, scale: Float(production.scale))
    }

    package static func drawGlyph(
        _ glyph: AtlasDrawing,
        at area: RegionRect, on canvas: bitmeadow.skia.Canvas
    ) -> Bool {
        guard let glyphs = glyph.run as? Glyphs else { return false }
        let color = PaintRasterizer.paintColor(glyphs.color)
        for index in glyph.indices {
            let original = unsafe glyphs.run.at(Int32(index))
            guard
                unsafe canvas.drawGlyph(
                    glyphs.run, Int32(index), area.x + original.x - glyph.bounds.x,
                    area.y + original.y - glyph.bounds.y, color)
            else { return false }
        }
        return true
    }

    /// Cover `canvas`, which has the pixels `key` holds of `production`: all
    /// of them drawn, or `previous` with its damage alone drawn again. The
    /// canvas can take another drawing afterwards.
    package static func draw(
        _ production: PaintProduction, as key: PaintKey,
        over previous: (image: SampledImage, damage: PlanRect)?, from sources: PaintSources,
        on canvas: bitmeadow.skia.Canvas
    ) {
        let held = key.held
        unsafe canvas.save()
        defer { unsafe canvas.restore() }
        unsafe repaint(canvas, over: previous, width: held.width, height: held.height) {
            canvas, damage in
            unsafe rasterize(
                production, as: key, within: damage, movedBy: (-held.x, -held.y), from: sources,
                on: canvas)
        }
    }

    /// Cover `area` of `canvas`, a page, with all of `production`, and leave the
    /// rest. What `area` holds goes first, unless it `isClear`.
    package static func draw(
        _ production: PaintProduction, as key: PaintKey, at area: RegionRect, isClear: Bool,
        from sources: PaintSources, on canvas: bitmeadow.skia.Canvas
    ) {
        unsafe canvas.save()
        defer { unsafe canvas.restore() }
        let bounds = bitmeadow.skia.RectF(
            x: Float(area.x), y: Float(area.y), width: Float(area.width),
            height: Float(area.height))
        unsafe canvas.clipRect(bounds, false)
        if !isClear { unsafe canvas.drawRect(bounds, clearing) }
        if let label = label(of: production) {
            // The page has already saved and clipped the canvas. A layout
            // uses its own paint and never snaps to a painting's far edges.
            unsafe PaintRasterizer.drawLabel(
                label, at: bounds, scale: Float(production.scale), on: canvas)
            return
        }
        // Headroom belongs to the wrapper, outside Skia's save stack.
        defer { if key.pictures.headroom != nil { unsafe canvas.setHeadroom(1) } }
        unsafe rasterize(
            production, as: key, within: nil, movedBy: (area.x, area.y), from: sources,
            on: canvas)
    }

    /// The one text layout that is all of `production`; nil if it draws
    /// anything else.
    package static func label(of production: PaintProduction) -> PaintCommand? {
        let commands = production.content.commands
        guard commands.count == 1, let command = commands.first, command.kind == .textLayout
        else { return nil }
        return command
    }

    private static func rasterize(
        _ production: PaintProduction, as key: PaintKey, within damage: PlanRect?,
        movedBy offset: (x: Int32, y: Int32), from sources: PaintSources,
        on canvas: bitmeadow.skia.Canvas
    ) {
        if offset != (0, 0) {
            let place: [Float] = [1, 0, Float(offset.x), 0, 1, Float(offset.y), 0, 0, 1]
            unsafe canvas.concat(place.span)
        }
        if let headroom = key.pictures.headroom { unsafe canvas.setHeadroom(headroom) }
        let scale = Float(production.scale)
        unsafe PaintRasterizer.draw(
            commands: production.commands(for: key, within: damage),
            payload: production.content.payload, onto: canvas, scaleX: scale, scaleY: scale,
            edges: production.edges, resolveImage: { unsafe sources.pictures[$0] },
            resolveEffect: { sources.effect($0) })
    }

    /// Leaves nothing where it draws.
    private static var clearing: bitmeadow.skia.Paint {
        var paint = bitmeadow.skia.Paint()
        paint.color.a = 0
        paint.alpha = 1
        paint.blend = .src
        return paint
    }

    /// Draw all of `canvas`, whatever it held, or `previous` with its damage
    /// alone drawn again.
    ///
    /// The damage clips the complete command list, so nested save, restore and
    /// clip commands cannot escape it.
    static func repaint(
        _ canvas: bitmeadow.skia.Canvas, over previous: (image: SampledImage, damage: PlanRect)?,
        width: Int32, height: Int32, draw: (bitmeadow.skia.Canvas, PlanRect?) -> Void
    ) {
        var clear = bitmeadow.skia.Color()
        clear.a = 0
        unsafe canvas.clear(clear)
        guard let previous else {
            unsafe draw(canvas, nil)
            return
        }
        let full = bitmeadow.skia.RectF(x: 0, y: 0, width: Float(width), height: Float(height))
        unsafe canvas.drawImage(previous.image.image, full, 1)
        unsafe canvas.save()
        let damage = bitmeadow.skia.RectF(
            x: previous.damage.x, y: previous.damage.y, width: previous.damage.w,
            height: previous.damage.h)
        unsafe canvas.clipRect(damage, false)
        unsafe canvas.drawRect(damage, clearing)
        unsafe draw(canvas, previous.damage)
        unsafe canvas.restore()
    }
}
