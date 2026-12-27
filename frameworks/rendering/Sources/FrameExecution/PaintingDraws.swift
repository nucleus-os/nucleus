internal import FramePlanning
internal import NucleusGraphics
internal import RenderModel

/// A painting's commands drawn among the operations around it.
///
/// They come out as they would from the renderer that makes its texture: the
/// same edges move to whole pixels, and lengths scale by the same rules.
extension FrameDraws {
    /// A shape with fewer pixels inside is drawn whole. More of them are worth
    /// drawing without blending, or leaving out where nothing shows.
    fileprivate static let largeInterior: UInt64 = 64 * 64

    /// Append how `content` is drawn where `quad` shows it, on an output with
    /// `scale` pixels to a point.
    static func append(
        _ content: PaintContentStore.Content, shownBy quad: TextureQuad, scale: Double,
        shown: (FrameComposition.Content) -> Shown?, to draws: inout [Draw]
    ) throws(Refusal) {
        let placement = PaintPlacement(of: content, over: quad.mapping.destination, scale: scale)
        var clip: RegionRect?
        if quad.unclippedPaintDestination != nil || content.direct?.staysInside != true {
            guard let held = quad.dst.centeredRect else { return }
            clip = held
        }
        let mask = quad.maskRRect.flatMap { $0.cuts(quad.dst) ? $0 : nil }
        for var command in content.commands {
            switch command.kind {
            case .save, .restore: continue
            case .textLayout: throw .text
            case .path, .clipPath: preconditionFailure("\(command.kind) is not drawn in place")
            case .rect, .roundedRect, .image: break
            }
            placement.edges?.local(to: command.transform)?.align(&command)
            command.alpha *= quad.alpha
            let outline = Outline(command, on: placement)
            if command.kind == .image {
                append(command, over: outline, clip: clip, mask: mask, shown: shown, to: &draws)
            } else {
                append(command, along: outline, clip: clip, mask: mask, to: &draws)
            }
        }
    }

    // MARK: - Shapes

    private static func append(
        _ command: PaintCommand, along outline: Outline, clip: RegionRect?, mask: RRectMask?,
        to draws: inout [Draw]
    ) {
        let color = command.color
        var quad = Quad(
            color: premultiplied((color.r, color.g, color.b, color.a * command.alpha)))
        guard quad.color.w > 0, let bounds = outline.bounds,
            let area = clip.map({ $0.intersection(bounds) }) ?? bounds
        else { return }
        if let shape = outline.inPixels {
            if shape.inner == nil, shape.radius == 0 {
                setEdges(shape.outer, of: &quad)
                setMask(mask, of: &quad)
                var opaque: RegionRect?
                if quad.color.w == 1, mask == nil, let whole = shape.outer.exactPixels,
                    whole.pixelCount >= largeInterior
                {
                    opaque = whole.intersection(area)
                }
                draws.append(.quad(quad, .quad, nil, clip: area, opaque: opaque))
                return
            }
            if shape.inner == nil, mask == nil {
                let radius = shape.radius
                setMask(
                    RRectMask(rect: shape.outer, radii: (radius, radius, radius, radius)),
                    of: &quad)
                draws.append(.quad(quad, .quad, nil, clip: area, opaque: nil))
                return
            }
            quad.column = SIMD4(1, 0, 0, 0)
            quad.row = SIMD4(0, 1, 0, 0)
            set(shape, mask: mask, of: &quad)
            // A border around much else touches only the pixels along it.
            let sides =
                shape.hollow.map { Region(area).subtracting(Region($0)) } ?? Region(area)
            for side in sides.rectangles {
                draws.append(.quad(quad, .shape, nil, clip: side, opaque: nil))
            }
            return
        }
        guard let (column, row) = outline.matrix.inverse else { return }
        quad.column = column
        quad.row = row
        set(outline.shape, mask: mask, of: &quad)
        draws.append(.quad(quad, .shape, nil, clip: area, opaque: nil))
    }

    private static func set(_ shape: Outline.Shape, mask: RRectMask?, of quad: inout Quad) {
        quad.edges = edges(shape.outer)
        quad.row.w = shape.radius
        if let inner = shape.inner {
            quad.texels = edges(inner)
            quad.features.insert(.hollow)
        }
        setMask(mask, of: &quad)
    }

    // MARK: - Images

    private static func append(
        _ command: PaintCommand, over outline: Outline, clip: RegionRect?, mask: RRectMask?,
        shown: (FrameComposition.Content) -> Shown?, to draws: inout [Draw]
    ) {
        let content = FrameComposition.Content.image(command.imageHandle)
        let place = outline.shape.outer
        guard command.imageHandle != 0, place.w > 0, place.h > 0, let bounds = outline.bounds,
            let area = clip.map({ $0.intersection(bounds) }) ?? bounds,
            let size = shown(content)?.size, size.width > 0, size.height > 0
        else { return }
        let alpha = unit(command.alpha)
        var quad = Quad(color: SIMD4(repeating: alpha))
        if command.tintsImage {
            let color = command.color
            quad.color = premultiplied((color.r, color.g, color.b, color.a)) * alpha
        }
        guard quad.color.w > 0 else { return }
        let program: Program
        if outline.matrix.keepsDirections, let shown = outline.inPixels?.outer {
            guard
                setImage(SourceMapping(source: nil, destination: shown), of: size, for: &quad)
                    != nil
            else { return }
            setEdges(shown, of: &quad)
            program = .quad
        } else {
            let whole = PlanRect(w: Float(size.width), h: Float(size.height))
            guard
                let (column, row) = outline.matrix.filling(place, with: whole).inverse
            else { return }
            quad.column = column
            quad.row = row
            quad.features = .image
            quad.edges = edges(whole)
            quad.texels = texels(whole, in: size)
            program = .shape
        }
        if command.tintsImage { quad.features.insert(.tint) }
        setMask(mask, of: &quad)
        draws.append(.quad(quad, program, .content(content), clip: area, opaque: nil))
    }
}

/// The rectangle a command draws, in a space of its own, and how that space
/// lies on the output.
private struct Outline {
    struct Shape {
        var outer: PlanRect
        /// Of the outer corners.
        var radius: Float
        /// What a stroke leaves inside.
        var inner: PlanRect?

        /// The pixels nothing is drawn in, where there are enough of them to
        /// be worth going around.
        var hollow: RegionRect? {
            guard let inner else { return nil }
            // A square inside a rounded corner of radius r ends 0.3 r from
            // both sides. A pixel more keeps clear of the edge.
            let corner = max(radius - (inner.x - outer.x), 0)
            let inset = (corner * 0.3).rounded(.up) + 1
            let left = (inner.x + inset).rounded(.up)
            let top = (inner.y + inset).rounded(.up)
            let right = (inner.x + inner.w - inset).rounded(.down)
            let bottom = (inner.y + inner.h - inset).rounded(.down)
            guard right > left, bottom > top,
                let hollow = PlanRect(x: left, y: top, w: right - left, h: bottom - top)
                    .outwardRect,
                hollow.pixelCount >= FrameDraws.largeInterior
            else { return nil }
            return hollow
        }
    }

    let shape: Shape
    let matrix: Affine

    init(_ command: PaintCommand, on placement: PaintPlacement) {
        let scale = SIMD2(placement.scaleX, placement.scaleY)
        // A command with a transform of its own is scaled with it. The lengths
        // of any other are pixels, those along no axis by the smaller scale.
        var lengths = SIMD2<Float>(1, 1)
        if let transform = command.transform {
            matrix = Affine(transform, scale: scale, at: placement.area)
        } else {
            matrix = Affine(
                PaintTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0), scale: SIMD2(1, 1),
                at: placement.area)
            lengths = scale
        }
        let length = lengths.min()
        let rect = PlanRect(
            x: command.x * lengths.x, y: command.y * lengths.y, w: max(command.w * lengths.x, 0),
            h: max(command.h * lengths.y, 0))
        let radius =
            command.kind == .roundedRect
            ? min(max(command.radius * length, 0), min(rect.w, rect.h) / 2) : 0
        guard command.stroke, command.kind != .image else {
            shape = Shape(outer: rect, radius: radius, inner: nil)
            return
        }
        let half = command.strokeWidth * length / 2
        func grown(_ by: Float) -> PlanRect {
            PlanRect(x: rect.x - by, y: rect.y - by, w: rect.w + 2 * by, h: rect.h + 2 * by)
        }
        let inner = grown(-half)
        shape = Shape(
            outer: grown(half),
            radius: radius > 0 ? radius + half : command.strokeJoin == .round ? half : 0,
            inner: inner.w > 0 && inner.h > 0 ? inner : nil)
    }

    /// The pixels it can touch.
    var bounds: RegionRect? { matrix.bounds(of: shape.outer).outwardRect }

    /// The shape in the output's pixels; nil where it is turned, or its corners
    /// are stretched.
    var inPixels: Shape? {
        guard matrix.keepsAxes, let scale = shape.radius == 0 ? 1 : matrix.evenScale
        else { return nil }
        func placed(_ rect: PlanRect) -> PlanRect {
            var placed = matrix.bounds(of: rect)
            placed.settleEdges()
            return placed
        }
        return Shape(
            outer: placed(shape.outer), radius: shape.radius * scale,
            inner: shape.inner.map(placed))
    }
}

/// Takes (u, v) to (a u + c v + x, b u + d v + y).
private struct Affine {
    var a: Double
    var b: Double
    var c: Double
    var d: Double
    var x: Double
    var y: Double

    /// `transform`, then `scale`, from the corner of `place`.
    init(_ transform: PaintTransform, scale: SIMD2<Float>, at place: PlanRect) {
        let (across, down) = (Double(scale.x), Double(scale.y))
        a = Double(transform.a) * across
        b = Double(transform.b) * down
        c = Double(transform.c) * across
        d = Double(transform.d) * down
        x = Double(transform.tx) * across + Double(place.x)
        y = Double(transform.ty) * down + Double(place.y)
    }

    /// Puts `source` where this puts `rect`.
    func filling(_ rect: PlanRect, with source: PlanRect) -> Affine {
        let across = Double(rect.w) / Double(source.w)
        let down = Double(rect.h) / Double(source.h)
        let left = Double(rect.x) - Double(source.x) * across
        let top = Double(rect.y) - Double(source.y) * down
        var filling = self
        filling.a = a * across
        filling.b = b * across
        filling.c = c * down
        filling.d = d * down
        filling.x = a * left + c * top + x
        filling.y = b * left + d * top + y
        return filling
    }

    /// Whether the sides of a rectangle stay along the axes.
    var keepsAxes: Bool { b == 0 && c == 0 || a == 0 && d == 0 }
    /// Whether nothing is turned or mirrored.
    var keepsDirections: Bool { b == 0 && c == 0 && a > 0 && d > 0 }
    /// The scale along both axes; nil where they differ, or are not kept.
    var evenScale: Float? {
        let (across, down) = (abs(a) + abs(b), abs(c) + abs(d))
        guard keepsAxes, abs(across - down) <= across / 1024 else { return nil }
        return Float(across)
    }

    func bounds(of rect: PlanRect) -> PlanRect {
        let (left, top) = (Double(rect.x), Double(rect.y))
        let (right, bottom) = (left + Double(rect.w), top + Double(rect.h))
        func span(_ perU: Double, _ perV: Double, _ start: Double) -> (Double, Double) {
            let (u0, u1) = (perU * left, perU * right)
            let (v0, v1) = (perV * top, perV * bottom)
            return (min(u0, u1) + min(v0, v1) + start, max(u0, u1) + max(v0, v1) + start)
        }
        let across = span(a, c, x)
        let down = span(b, d, y)
        return PlanRect(
            x: Float(across.0), y: Float(down.0), w: Float(across.1 - across.0),
            h: Float(down.1 - down.0))
    }

    /// The rows that take a pixel (x, y, 1) back to u and to v; nil where a
    /// rectangle covers nothing.
    var inverse: (column: SIMD4<Float>, row: SIMD4<Float>)? {
        let determinant = a * d - b * c
        guard determinant != 0, determinant.isFinite else { return nil }
        func row(_ perX: Double, _ perY: Double) -> SIMD4<Float> {
            let (perX, perY) = (perX / determinant, perY / determinant)
            return SIMD4(Float(perX), Float(perY), Float(-(perX * x + perY * y)), 0)
        }
        return (row(d, -c), row(-b, a))
    }
}
