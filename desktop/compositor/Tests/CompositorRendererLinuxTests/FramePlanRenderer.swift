import FrameExecution
import BitmeadowGraphics
@testable import RenderModel
import SkiaGraphiteBridge

@testable import Renderer

/// What the control draws a composition's operations with.
@safe struct FrameResources {
    /// A painting whose commands are drawn in place, with its images.
    @safe struct Painting {
        let content: PaintContentStore.Content
        let images: [UInt64: bitmeadow.skia.Image]
    }

    let materials: MaterialPass
    var textures: [PlanTextureReference: bitmeadow.skia.Image] = unsafe [:]
    var paintings: [PaintContentHandle: Painting] = [:]
}

/// Draws a composition's operations with Skia's own shapes, images and blurs.
/// Nothing that ships composes this way: it is what the native composer's
/// pixels are compared with, which Graphite does not share a shader with.
@safe enum FramePlanRenderer {
    private static func rectF(_ r: PlanRect) -> bitmeadow.skia.RectF {
        bitmeadow.skia.RectF(x: r.x, y: r.y, width: r.w, height: r.h)
    }

    static func color(_ c: Float4) -> bitmeadow.skia.Color {
        bitmeadow.skia.Color(r: c.0, g: c.1, b: c.2, a: c.3)
    }

    private static func blend(_ mode: BlendMode) -> bitmeadow.skia.BlendMode {
        switch mode {
        case .srcOver: .srcOver
        case .src: .src
        }
    }

    private static func corners(_ radii: Float4) -> bitmeadow.skia.RRectRadii {
        bitmeadow.skia.RRectRadii(
            topLeft: radii.0, topRight: radii.1, bottomRight: radii.2, bottomLeft: radii.3)
    }

    /// Run `body` with `canvas` drawing inside `rect` alone.
    private static func clipped<T>(
        _ canvas: bitmeadow.skia.Canvas, to rect: RegionRect, _ body: () -> T
    ) -> T {
        unsafe canvas.save()
        defer { unsafe canvas.restore() }
        unsafe canvas.clipRect(rectF(PlanRect(rect)), false)
        return body()
    }

    /// Draw `composition`'s passes, which draw operations of `plan`, leaving
    /// every pixel of `surface` outside its repair as it is. Returns how many
    /// operations it drew.
    ///
    /// Each operation finishes across the whole repair before the next
    /// starts, so a backdrop finds what lies beneath it complete. The repair
    /// holds all a backdrop in it samples, so the backdrop itself needs no clip.
    static func draw(
        _ composition: FrameComposition, of plan: FramePlan, onto surface: bitmeadow.skia.Surface,
        background: bitmeadow.skia.Color, resources: FrameResources
    ) -> Int {
        composition.passes.reduce(0) { drawn, pass in
            unsafe drawn
                + draw(
                    pass, of: composition, in: plan, onto: surface, background: background,
                    resources: resources)
        }
    }

    private static func draw(
        _ pass: FrameComposition.Pass, of composition: FrameComposition, in plan: FramePlan,
        onto surface: bitmeadow.skia.Surface, background: bitmeadow.skia.Color,
        resources: FrameResources
    ) -> Int {
        let canvas = unsafe surface.getCanvas()
        switch pass {
        case .restore: preconditionFailure("the control keeps no stack to restore")
        case .clear(let region):
            for rect in region.rectangles {
                unsafe clipped(canvas, to: rect) { unsafe canvas.clear(background) }
            }
            return 0
        case .filter(let filtering):
            _ = unsafe resources.materials.filter(
                surface, by: filtering.pyramid, of: composition.output)
            return 0
        case .backdrop(let backdrop):
            guard case .backdrop(let spec) = plan.ops[backdrop.operation] else { return 0 }
            if backdrop.filter.blur != nil {
                return unsafe resources.materials.draw(spec, as: backdrop, onto: surface) ? 1 : 0
            }
            return unsafe blur(spec, onto: canvas)
        case .draw(let pieces):
            var operations = Set<Int>()
            for piece in pieces {
                let op = plan.ops[piece.operation]
                let isDrawn: Bool
                if case .shadowQuad(let quad) = op {
                    unsafe draw(quad, in: piece.area, isFlat: piece.isFlat, onto: canvas)
                    isDrawn = true
                } else if composition.cuts(piece, in: plan) {
                    isDrawn = unsafe clipped(canvas, to: piece.area) {
                        unsafe draw(op, inPlace: piece.inPlace, onto: canvas, with: resources)
                    }
                } else {
                    isDrawn = unsafe draw(
                        op, inPlace: piece.inPlace, onto: canvas, with: resources)
                }
                // An operation counts once, however many pieces it takes.
                if isDrawn { operations.insert(piece.operation) }
            }
            return operations.count
        }
    }

    /// Draw a clear blur of what lies beneath it with Skia's own Gaussian.
    private static func blur(_ spec: ExecSpec, onto canvas: bitmeadow.skia.Canvas) -> Int {
        guard let sigma = spec.clearBlurSigma else { return 0 }
        unsafe canvas.save()
        defer { unsafe canvas.restore() }
        switch spec.shape {
        case .rect(let r):
            unsafe canvas.clipRect(
                bitmeadow.skia.RectF(x: r.0, y: r.1, width: r.2, height: r.3), true)
        case .rrect(let r, let radii):
            unsafe canvas.clipRRect(
                bitmeadow.skia.RectF(x: r.0, y: r.1, width: r.2, height: r.3), corners(radii), true)
        }
        unsafe canvas.blurBackdrop(sigma, spec.alpha)
        return 1
    }

    /// Draw the pixels `area` of `shadow`. Where `isFlat`, they are one color.
    private static func draw(
        _ shadow: ShadowQuad, in area: RegionRect, isFlat: Bool, onto canvas: bitmeadow.skia.Canvas
    ) {
        var color = color(shadow.color)
        color.a *= shadow.alpha
        guard !isFlat else {
            var paint = bitmeadow.skia.Paint()
            paint.color = color
            unsafe canvas.drawRect(rectF(PlanRect(area)), paint)
            return
        }
        let deviation = shadow.deviation
        var shape = bitmeadow.skia.BlurredRRect()
        shape.rect = rectF(shadow.shape)
        shape.radii = corners(shadow.cornerRadii)
        shape.deviationX = deviation.x
        shape.deviationY = deviation.y
        shape.radiusScaleX = shadow.scale.x
        shape.radiusScaleY = shadow.scale.y
        shape.color = color
        unsafe canvas.drawBlurredRRect(shape, rectF(PlanRect(area)))
    }

    /// Draw all of `op`, a painting `inPlace` by its commands. False when what
    /// it samples is missing.
    private static func draw(
        _ op: PlanOp, inPlace: Bool, onto canvas: bitmeadow.skia.Canvas,
        with resources: FrameResources
    ) -> Bool {
        switch op {
        case .fillQuad(let quad):
            var paint = bitmeadow.skia.Paint()
            paint.color = color(quad.color)
            paint.blend = blend(quad.blendMode)
            unsafe canvas.save()
            if let mask = quad.maskRRect {
                unsafe canvas.clipRRect(rectF(mask.rect), corners(mask.radii), true)
            }
            unsafe canvas.drawRect(rectF(quad.dst), paint)
            unsafe canvas.restore()
            return true
        case .visualStyle(let quad):
            var style = bitmeadow.skia.StyledRRect()
            style.rect = rectF(quad.dst)
            style.radii = corners(quad.cornerRadii)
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
            return true
        case .textureQuad(let quad):
            return unsafe inPlace
                ? paint(quad, onto: canvas, with: resources)
                : draw(quad, onto: canvas, with: resources)
        case .shadowQuad, .backdrop: return false
        }
    }

    private static func draw(
        _ quad: TextureQuad, onto canvas: bitmeadow.skia.Canvas, with resources: FrameResources
    ) -> Bool {
        guard let handle = quad.texture,
            let image = unsafe resources.textures[.init(role: quad.role, handle: handle)]
        else { return false }
        var paint = bitmeadow.skia.Paint()
        paint.alpha = quad.alpha
        paint.blend = blend(quad.blendMode)
        // An application that only draws at whole scales is shrunk on a
        // display between two of them, and any window is in an animation.
        paint.averagesWhenShrunk = quad.role == .content
        let (mapping, isCut) = unsafe quad.placing(width: image.width(), height: image.height())
        unsafe canvas.save()
        defer { unsafe canvas.restore() }
        if isCut { unsafe canvas.clipRect(rectF(quad.dst), false) }
        if let mask = quad.maskRRect {
            unsafe canvas.clipRRect(rectF(mask.rect), corners(mask.radii), true)
        }
        var stored = mapping.destination
        if mapping.transform != .none {
            let (turned, matrix) = upright(mapping.transform, onto: stored)
            unsafe canvas.concat(matrix.span)
            stored = turned
        }
        if let source = mapping.source {
            unsafe canvas.drawImageRect(image, rectF(source), rectF(stored), paint)
        } else {
            unsafe canvas.drawImage(image, rectF(stored), paint)
        }
        return true
    }

    /// Draw the commands of the painting `quad` shows where the quad lies,
    /// among those of the operations around it.
    private static func paint(
        _ quad: TextureQuad, onto canvas: bitmeadow.skia.Canvas, with resources: FrameResources
    ) -> Bool {
        guard let handle = quad.texture,
            let painting = resources.paintings[PaintContentHandle(raw: handle.raw)]
        else { return false }
        let content = painting.content
        let placement = PaintPlacement(of: content, over: quad.mapping.destination, scale: 1)
        unsafe canvas.save()
        defer { unsafe canvas.restore() }
        if quad.unclippedPaintDestination != nil || content.direct?.staysInside != true {
            unsafe canvas.clipRect(rectF(quad.dst), false)
        }
        if let mask = quad.maskRRect, mask.cuts(quad.dst) {
            unsafe canvas.clipRRect(rectF(mask.rect), corners(mask.radii), true)
        }
        let place: [Float] = [1, 0, placement.area.x, 0, 1, placement.area.y, 0, 0, 1]
        unsafe canvas.concat(place.span)
        unsafe PaintRasterizer.draw(
            commands: content.commands, payload: content.payload, onto: canvas,
            scaleX: placement.scaleX, scaleY: placement.scaleY, edges: placement.edges,
            alpha: quad.alpha, resolveImage: { unsafe painting.images[$0] },
            resolveEffect: { _ in nil })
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
}
