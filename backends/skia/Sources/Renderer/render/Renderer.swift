// Renderer consumes a Swift FramePlan directly and composites its ordered
// draw operations onto a Graphite canvas through the SkiaGraphite façade.
// The composite includes texture, fill, and shadow quads with blend modes,
// rounded-rect clip masks, source rects, and alpha, walked in z-order. No
// serialization sits between the plan and the renderer, and no Swift callback
// runs during recording/submission (the façade submit path is pure C++).

internal import FramePlanning
internal import NucleusGraphics
internal import RenderModel
import SkiaGraphiteBridge

struct RenderResult {
    var imageWidth: Int32
    var imageHeight: Int32
    var opsDrawn: Int
    var submitOk: Bool
}

/// Render-thread-confined safe facade over the Graphite C++ bridge.
@safe enum FramePlanRenderer {
    static func rectF(_ r: PlanRect) -> nucleus.skia.RectF {
        var out = nucleus.skia.RectF()
        out.x = r.x
        out.y = r.y
        out.width = r.w
        out.height = r.h
        return out
    }

    static func color(_ c: Float4) -> nucleus.skia.Color {
        var out = nucleus.skia.Color()
        out.r = c.0
        out.g = c.1
        out.b = c.2
        out.a = c.3
        return out
    }

    static func blend(_ mode: BlendMode) -> nucleus.skia.BlendMode {
        switch mode {
        case .srcOver: return nucleus.skia.BlendMode.srcOver
        case .src: return nucleus.skia.BlendMode.src
        }
    }

    static func radii(_ mask: RRectMask) -> nucleus.skia.RRectRadii {
        nucleus.skia.RRectRadii(
            topLeft: mask.radii.0, topRight: mask.radii.1,
            bottomRight: mask.radii.2, bottomLeft: mask.radii.3)
    }

    /// Composite `plan`'s ordered ops onto `canvas`. `resolveTexture` maps a plan
    /// texture reference to a façade source image (the renderer-owned texture
    /// registry in the live path). Returns the number of ops drawn. Pure
    /// recording — no submit, no Swift callback beyond `resolveTexture`.
    static func composite(
        plan: FramePlan, onto canvas: nucleus.skia.Canvas,
        resolveTexture: (PlanTextureReference) -> nucleus.skia.Image?
    ) -> Int {
        var drawn = 0
        for op in plan.ops {
            drawn += unsafe composite(
                op: op, onto: canvas, resolveTexture: resolveTexture)
        }
        return drawn
    }

    /// Composite `ops` onto the surface in order. A backdrop samples
    /// exactly the content composited before it. Returns the draws and the
    /// backdrop draws made.
    static func composite(
        ops: [PlanOp], onto surface: nucleus.skia.Surface,
        resolveTexture: (PlanTextureReference) -> nucleus.skia.Image?,
        resolveShadow: (UInt64) -> nucleus.skia.Image?
    ) -> (drawn: Int, backdropDraws: Int) {
        var drawn = 0
        let canvas = unsafe surface.getCanvas()
        var backdropDraws = 0
        for op in ops {
            if case .backdrop(let spec) = op {
                if let sigma = spec.clearBlurSigma {
                    if spec.enabled && spec.alpha > 0 {
                        unsafe canvas.save()
                        unsafe Backdrop.clip(to: spec.shape, on: canvas)
                        unsafe canvas.blurBackdrop(sigma, spec.alpha)
                        unsafe canvas.restore()
                        backdropDraws += 1
                    }
                    continue
                }
                backdropDraws += unsafe Backdrop.draw(spec, on: surface, onto: canvas)
            } else {
                drawn += unsafe composite(
                    op: op, onto: canvas, resolveTexture: resolveTexture,
                    resolveShadow: resolveShadow)
            }
        }
        return (drawn, backdropDraws)
    }

    /// Run `body` with `canvas` drawing inside `rect` alone.
    static func clipped<T>(
        _ canvas: nucleus.skia.Canvas, to rect: RegionRect, _ body: () -> T
    ) -> T {
        unsafe canvas.save()
        defer { unsafe canvas.restore() }
        unsafe canvas.clipRect(
            rectF(
                PlanRect(
                    x: Float(rect.x), y: Float(rect.y), w: Float(rect.width),
                    h: Float(rect.height))), false)
        return body()
    }

    /// Draw `composition`'s passes, which draw operations of `plan`, leaving
    /// every pixel of `surface` outside its repair as it is.
    ///
    /// Each operation finishes across the whole repair before the next
    /// starts, so a backdrop finds its prefix complete. The repair holds all a
    /// backdrop in it samples, so the backdrop itself needs no clip.
    static func draw(
        _ composition: FrameComposition, of plan: FramePlan, onto surface: nucleus.skia.Surface,
        background: nucleus.skia.Color, resources: FrameResources
    ) -> (drawn: Int, backdropDraws: Int) {
        let canvas = unsafe surface.getCanvas()
        var drawn = 0
        var backdropDraws = 0
        unsafe canvas.setHeadroom(resources.headroom)
        func compose(_ item: FrameComposition.Draw) -> Int {
            let index = item.operation
            if item.inPlace, case .textureQuad(let quad) = plan.ops[index] {
                return unsafe paint(quad, onto: canvas, resources: resources)
            }
            if case .textureQuad(let quad) = plan.ops[index], quad.role == .paint,
                let handle = quad.texture,
                let tiles = resources.tiles[PlanTextureReference(role: .paint, handle: handle)]
            {
                return unsafe draw(tiles, as: quad, onto: canvas)
            }
            return unsafe composite(
                op: plan.ops[index], onto: canvas,
                resolveTexture: { unsafe resources.textures[$0] },
                resolveShadow: { unsafe resources.shadows[$0] })
        }
        for pass in composition.passes {
            switch pass {
            case .restore(let region):
                // Both images have the output's exact extent and working
                // color range. Replace the repair before any backdrop reads.
                guard let image = unsafe resources.prefix else {
                    preconditionFailure("a restore pass requires its prefix image")
                }
                for rect in region.rectangles {
                    unsafe clipped(canvas, to: rect) {
                        _ = unsafe present(image, source: nil, onto: surface)
                    }
                }
            case .clear(let region):
                if composition.repair == nil {
                    unsafe canvas.clear(background)
                } else {
                    for rect in region.rectangles {
                        unsafe clipped(canvas, to: rect) { unsafe canvas.clear(background) }
                    }
                }
            case .backdrop(let index, _):
                backdropDraws +=
                    unsafe composite(
                        ops: [plan.ops[index]], onto: surface, resolveTexture: { _ in nil },
                        resolveShadow: { _ in nil }
                    ).backdropDraws
            case .draw(let operations):
                for item in operations {
                    let op = plan.ops[item.operation]
                    guard let repair = item.clip ?? composition.repair,
                        let footprint = op.footprint
                    else {
                        drawn += compose(item)
                        continue
                    }
                    var count = 0
                    for rect in repair.rectangles {
                        guard let part = rect.intersection(footprint) else { continue }
                        // Clipping an operation that ends inside changes
                        // nothing, and costs a state change.
                        if part == footprint {
                            count = compose(item)
                        } else {
                            unsafe clipped(canvas, to: rect) { count = compose(item) }
                        }
                    }
                    drawn += count
                }
            }
        }
        return (drawn, backdropDraws)
    }

    /// Where a painting's texture of `width` by `height` lies to show it over
    /// `whole`. Two places can show one painting over a pixel more or less, and
    /// share the larger texture: the smaller cuts its last pixel off.
    private static func held(by whole: PlanRect, width: Int32, height: Int32) -> PlanRect {
        guard let pixels = whole.wholePixels, 0...1 ~= width - pixels.width,
            0...1 ~= height - pixels.height
        else { return whole }
        return PlanRect(
            x: Float(pixels.x), y: Float(pixels.y), w: Float(width), h: Float(height))
    }

    /// Draw a large painting's tiles where `quad` lies. Each fills whole pixels
    /// up to its neighbors', so no seam shows, faded or between pixels.
    static func draw(
        _ tiles: FrameResources.Tiles, as quad: TextureQuad, onto canvas: nucleus.skia.Canvas
    ) -> Int {
        let shown = quad.unclippedPaintDestination ?? quad.dst
        let whole = held(by: shown, width: tiles.width, height: tiles.height)
        let sx = whole.w / Float(tiles.width)
        let sy = whole.h / Float(tiles.height)
        var paint = nucleus.skia.Paint()
        paint.alpha = quad.alpha
        paint.blend = blend(quad.blendMode)
        unsafe canvas.save()
        defer { unsafe canvas.restore() }
        if quad.unclippedPaintDestination != nil || whole != shown {
            unsafe canvas.clipRect(rectF(quad.dst), false)
        }
        if let mask = quad.maskRRect {
            unsafe canvas.clipRRect(rectF(mask.rect), radii(mask), true)
        }
        for unsafe (tile, image) in unsafe tiles.parts {
            // The painting's own edge keeps its antialiasing: only the sides
            // that meet a neighbor are cut.
            let area = tile.area
            let left = area.x == 0 ? whole.x - 1 : whole.x + Float(area.x) * sx
            let top = area.y == 0 ? whole.y - 1 : whole.y + Float(area.y) * sy
            let right =
                area.x + area.width == tiles.width
                ? whole.x + whole.w + 1 : whole.x + Float(area.x + area.width) * sx
            let bottom =
                area.y + area.height == tiles.height
                ? whole.y + whole.h + 1 : whole.y + Float(area.y + area.height) * sy
            unsafe canvas.save()
            unsafe canvas.clipRect(
                rectF(PlanRect(x: left, y: top, w: right - left, h: bottom - top)), false)
            unsafe canvas.drawImageRect(
                image, nucleus.skia.RectF(),
                rectF(
                    PlanRect(
                        x: whole.x + Float(tile.held.x) * sx, y: whole.y + Float(tile.held.y) * sy,
                        w: Float(tile.held.width) * sx, h: Float(tile.held.height) * sy)), paint)
            unsafe canvas.restore()
        }
        return 1
    }

    /// Draw the commands of the painting `quad` shows where the quad lies,
    /// among those of the operations around it.
    static func paint(
        _ quad: TextureQuad, onto canvas: nucleus.skia.Canvas, resources: FrameResources
    ) -> Int {
        guard let handle = quad.texture,
            let painting = resources.paintings[PaintContentHandle(raw: handle.raw)]
        else { return 0 }
        let content = painting.content
        let placement = PaintPlacement(
            of: content, over: quad.unclippedPaintDestination ?? quad.dst, scale: resources.scale)
        unsafe canvas.save()
        defer { unsafe canvas.restore() }
        if quad.unclippedPaintDestination != nil || content.direct?.staysInside != true {
            unsafe canvas.clipRect(rectF(quad.dst), false)
        }
        if let mask = quad.maskRRect, mask.cuts(quad.dst) {
            unsafe canvas.clipRRect(rectF(mask.rect), radii(mask), true)
        }
        let place: [Float] = [1, 0, placement.area.x, 0, 1, placement.area.y, 0, 0, 1]
        unsafe canvas.concat(place.span)
        unsafe PaintRasterizer.draw(
            commands: content.commands, payload: content.payload, onto: canvas,
            scaleX: placement.scaleX, scaleY: placement.scaleY, edges: placement.edges,
            alpha: quad.alpha, resolveImage: { unsafe painting.images[$0] },
            resolveEffect: { _ in nil })
        return 1
    }

    /// Draw `image` stretched over `target`, replacing its pixels: the
    /// accumulator's present into an output's surface. Returns false if either
    /// side is unusable.
    static func present(
        _ image: nucleus.skia.Image, source: nucleus.skia.RectF?,
        onto target: nucleus.skia.Surface, alpha: Float = 1
    ) -> Bool {
        guard unsafe target.isValid(), unsafe image.isValid() else { return false }
        let canvas = unsafe target.getCanvas()
        guard unsafe canvas.isValid() else { return false }
        var dst = nucleus.skia.RectF()
        dst.x = 0
        dst.y = 0
        dst.width = Float(unsafe target.width())
        dst.height = Float(unsafe target.height())
        var paint = nucleus.skia.Paint()
        paint.alpha = alpha
        paint.blend = nucleus.skia.BlendMode.src
        unsafe canvas.drawImageRect(image, source ?? nucleus.skia.RectF(), dst, paint)
        return true
    }

    /// Where to draw a buffer that stores its picture under `transform`, and
    /// the matrix that turns it upright over `destination`.
    private static func upright(
        _ transform: BufferTransform, onto destination: PlanRect
    ) -> (stored: PlanRect, matrix: [Float]) {
        let stored =
            transform.swapsAxes
            ? PlanRect(x: 0, y: 0, w: destination.h, h: destination.w)
            : PlanRect(x: 0, y: 0, w: destination.w, h: destination.h)
        func place(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
            transform.inverse.apply(
                x: x, y: y, width: Double(stored.w), height: Double(stored.h))
        }
        let origin = place(0, 0)
        let right = place(1, 0)
        let down = place(0, 1)
        return (
            stored,
            [
                Float(right.x - origin.x), Float(down.x - origin.x),
                destination.x + Float(origin.x),
                Float(right.y - origin.y), Float(down.y - origin.y),
                destination.y + Float(origin.y),
                0, 0, 1,
            ]
        )
    }

    /// Composite one non-effect command; `.backdrop` composites through
    /// `composite(ops:…)`, which snapshots the accumulator at its z point.
    static func composite(
        op: PlanOp, onto canvas: nucleus.skia.Canvas,
        resolveTexture: (PlanTextureReference) -> nucleus.skia.Image?,
        resolveShadow: (UInt64) -> nucleus.skia.Image? = { _ in nil }
    ) -> Int {
        switch op {
        case .fillQuad(let quad):
            var paint = nucleus.skia.Paint()
            paint.color = color(quad.color)
            paint.blend = blend(quad.blendMode)
            if let mask = quad.maskRRect {
                unsafe canvas.save()
                unsafe canvas.clipRRect(rectF(mask.rect), radii(mask), true)
                unsafe canvas.drawRect(rectF(quad.dst), paint)
                unsafe canvas.restore()
            } else {
                unsafe canvas.drawRect(rectF(quad.dst), paint)
            }
            return 1

        case .visualStyle(let quad):
            var style = nucleus.skia.StyledRRect()
            style.rect = rectF(quad.dst)
            style.radii = nucleus.skia.RRectRadii(
                topLeft: quad.cornerRadii.0, topRight: quad.cornerRadii.1,
                bottomRight: quad.cornerRadii.2, bottomLeft: quad.cornerRadii.3)
            style.background = color(quad.backgroundColor)
            style.borderTopWidth = quad.borderWidths.0
            style.borderRightWidth = quad.borderWidths.1
            style.borderBottomWidth = quad.borderWidths.2
            style.borderLeftWidth = quad.borderWidths.3
            style.borderTopColor = color(quad.borderTopColor)
            style.borderRightColor = color(quad.borderRightColor)
            style.borderBottomColor = color(quad.borderBottomColor)
            style.borderLeftColor = color(quad.borderLeftColor)
            unsafe canvas.drawStyledRRect(style, quad.alpha)
            return 1

        case .textureQuad(let quad):
            guard let handle = quad.texture,
                let image = unsafe resolveTexture(
                    PlanTextureReference(
                        role: quad.role, handle: handle))
            else { return 0 }
            var paint = nucleus.skia.Paint()
            paint.alpha = quad.alpha
            paint.blend = blend(quad.blendMode)
            // An application that only draws at whole scales is shrunk on a
            // display between two of them, and any window is in an animation.
            paint.averagesWhenShrunk = quad.role == .content
            let shown = quad.unclippedPaintDestination ?? quad.dst
            var destination = shown
            if quad.role == .paint, quad.src.w <= 0, quad.src.h <= 0 {
                destination = unsafe held(
                    by: shown, width: image.width(), height: image.height())
            }
            let cut = quad.unclippedPaintDestination != nil || destination != shown
            let clipped = cut || quad.maskRRect != nil || quad.transform != .none
            if clipped { unsafe canvas.save() }
            if cut {
                unsafe canvas.clipRect(rectF(quad.dst), false)
            }
            if let mask = quad.maskRRect {
                unsafe canvas.clipRRect(rectF(mask.rect), radii(mask), true)
            }
            if quad.transform == .none {
                unsafe canvas.drawImageRect(image, rectF(quad.src), rectF(destination), paint)
            } else {
                let (stored, upright) = upright(quad.transform, onto: destination)
                unsafe canvas.concat(upright.span)
                unsafe canvas.drawImageRect(image, rectF(quad.src), rectF(stored), paint)
            }
            if clipped { unsafe canvas.restore() }
            return 1

        case .shadowQuad(let quad):
            let image: nucleus.skia.Image?
            if let texture = quad.texture {
                unsafe image = resolveTexture(
                    PlanTextureReference(
                        role: .shadow, handle: texture))
            } else if let material = quad.material {
                unsafe image = resolveShadow(material.layerId)
            } else {
                unsafe image = nil
            }
            guard let image = unsafe image else { return 0 }
            var paint = nucleus.skia.Paint()
            paint.alpha = quad.alpha
            guard let flat = quad.flatMiddle, let whole = quad.dst.outwardRect else {
                unsafe canvas.drawImageRect(image, rectF(quad.src), rectF(quad.dst), paint)
                return 1
            }
            // A window's shadow is one color but for a band along its edges.
            // Read the band alone, each pixel as the whole image shows it,
            // and stretch one texel over the rest: under a large window that
            // spares reading an image its size.
            for band in Region(whole).subtracting(Region(flat.pixels)).rectangles {
                unsafe clipped(canvas, to: band) {
                    unsafe canvas.drawImageRect(image, rectF(quad.src), rectF(quad.dst), paint)
                }
            }
            let middle = PlanRect(
                x: Float(flat.pixels.x), y: Float(flat.pixels.y),
                w: Float(flat.pixels.width), h: Float(flat.pixels.height))
            unsafe canvas.drawImageRect(image, rectF(flat.texel), rectF(middle), paint)
            return 1

        case .backdrop:
            return 0
        }
    }

    /// Render `plan` into a fresh offscreen target (the standalone tail the
    /// renderer fixture drives). `resolveTexture` maps a plan texture reference to a
    /// façade source image. Returns nil if the recorder/surface could not be
    /// created.
    static func renderOffscreen(
        context: nucleus.skia.GraphiteContext,
        plan: FramePlan,
        width: Int32,
        height: Int32,
        submissionSerial: UInt64,
        resolveTexture: (PlanTextureReference) -> nucleus.skia.Image?
    ) -> RenderResult? {
        let recorder = unsafe context.makeRecorder()
        guard unsafe recorder.isValid() else { return nil }
        let surface = unsafe recorder.makeOffscreenSurface(width, height, .standard)
        guard unsafe surface.isValid() else { return nil }

        let canvas = unsafe surface.getCanvas()
        var background = nucleus.skia.Color()
        background.a = 1  // opaque black
        unsafe canvas.clear(background)

        let (composited, backdropDraws) = unsafe composite(
            ops: plan.ops, onto: surface,
            resolveTexture: resolveTexture, resolveShadow: { _ in nil })
        let drawn = composited + backdropDraws

        let image = unsafe surface.imageView()
        let recording = unsafe recorder.snapRecording()
        let result = unsafe context.submitAsync(recording, submissionSerial)

        return RenderResult(
            imageWidth: unsafe image.width(),
            imageHeight: unsafe image.height(),
            opsDrawn: drawn,
            submitOk: result.isOk())
    }
}
