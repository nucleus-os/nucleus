// Paint-command rasterization: decode a stored command list + payload blob and
// draw it onto a canvas.
//
// Kept apart from `PaintProducer` so it does not require a Graphite recorder.
// The producer needs a GPU-backed offscreen surface, but *this* logic — payload
// decode, point scaling, shading construction — is where the authoring side and
// the rasterizing side can silently disagree, and a disagreement here yields a
// plausible wrong picture rather than a crash. Against a CPU raster surface it
// is verifiable headless, which is the only way to assert the pixels.

import SkiaGraphiteBridge
internal import BitmeadowGraphics
internal import RenderModel

/// Safe facade over the Skia C++ paint bridge. Every pointer is borrowed only
/// for its enclosing buffer closure and all C++ values remain render-thread
/// confined.
@safe enum PaintRasterizer {
    static func paintColor(_ rgba: Color) -> bitmeadow.skia.Color {
        var color = bitmeadow.skia.Color()
        color.r = rgba.r
        color.g = rgba.g
        color.b = rgba.b
        color.a = rgba.a
        return color
    }

    static func scaledRect(_ command: PaintCommand, _ sx: Float, _ sy: Float)
        -> bitmeadow.skia.RectF
    {
        var rect = bitmeadow.skia.RectF()
        rect.x = command.x * sx
        rect.y = command.y * sy
        rect.width = command.w * sx
        rect.height = command.h * sy
        return rect
    }

    /// Draw a whole command list, into a texture of its own or where it is
    /// shown. `alpha` fades each command, so it must be one for commands that
    /// cover one another, and for text. `edges` moves what meets the painting's
    /// far edges to those of its last whole pixels, and rules, rectangles'
    /// strokes and images to whole pixels.
    ///
    /// Commands restore only what they saved themselves, and no clip of theirs
    /// outlasts them.
    static func draw(
        commands: [PaintCommand],
        payload: [UInt8],
        onto canvas: bitmeadow.skia.Canvas,
        scaleX sx: Float,
        scaleY sy: Float,
        edges: PaintEdges? = nil,
        alpha: Float = 1,
        resolveImage: (UInt64) -> bitmeadow.skia.Image?,
        resolveEffect: (UInt64) -> bitmeadow.skia.RuntimeEffect?
    ) {
        unsafe canvas.save()
        var saved = 1
        defer { for _ in 0..<saved { unsafe canvas.restore() } }
        for var command in commands {
            // Save and restore keep the canvas's state, and have no geometry.
            if command.kind == .save {
                unsafe canvas.save()
                saved += 1
                continue
            }
            if command.kind == .restore {
                guard saved > 1 else { continue }
                unsafe canvas.restore()
                saved -= 1
                continue
            }
            command.alpha *= alpha
            let edges = edges?.local(to: command.transform)
            edges?.align(&command)
            // A stroked path is centered on its outline, so it meets no edge.
            unsafe drawPaintCommand(
                command, payload: payload, onto: canvas, scaleX: sx, scaleY: sy,
                edges: command.stroke ? nil : edges,
                resolveImage: resolveImage, resolveEffect: resolveEffect)
        }
    }

    private static func drawPaintCommand(
        _ command: PaintCommand,
        payload: [UInt8],
        onto canvas: bitmeadow.skia.Canvas,
        scaleX sx: Float,
        scaleY sy: Float,
        edges: PaintEdges.Local? = nil,
        resolveImage: (UInt64) -> bitmeadow.skia.Image?,
        resolveEffect: (UInt64) -> bitmeadow.skia.RuntimeEffect?
    ) {
        // A clip must survive after its command-local matrix is gone. Applying a
        // matrix inside save/restore would restore the clip too, so map the path
        // through the complete device transform and clip without changing the CTM.
        if command.kind == .clipPath {
            guard
                let path = decodePath(
                    command, payload: payload,
                    scaleX: command.transform == nil ? sx : 1,
                    scaleY: command.transform == nil ? sy : 1, edges: edges)
            else { return }
            if let transform = command.transform {
                let matrix = deviceMatrix(transform, scaleX: sx, scaleY: sy)
                unsafe canvas.clipPathTransformed(path, matrix.span, command.antialias)
            } else {
                unsafe canvas.clipPath(path, command.antialias)
            }
            return
        }

        // Paint geometry stays local. Concatenating device scale with the command's
        // complete affine transform lets Skia transform paths as outlines, so
        // anisotropic stroke and radial-gradient behavior are not approximated by
        // one scalar.
        if let transform = command.transform {
            unsafe canvas.save()
            let matrix = deviceMatrix(transform, scaleX: sx, scaleY: sy)
            unsafe canvas.concat(matrix.span)
        }
        defer { if command.transform != nil { unsafe canvas.restore() } }

        // With a carried transform the canvas is already in the command's space, so
        // geometry and radii are used as authored rather than pre-scaled.
        let deviceScaleX = command.transform == nil ? sx : 1
        let deviceScaleY = command.transform == nil ? sy : 1
        // Stroke width and blur follow the same rule as geometry: the carried
        // matrix already scales them, so pre-scaling as well would apply it twice.
        guard
            let paint = skiaPaint(
                command, scaleX: deviceScaleX, scaleY: deviceScaleY
            )
        else { return }

        switch command.kind {
        case .rect:
            unsafe canvas.drawRect(scaledRect(command, deviceScaleX, deviceScaleY), paint)
        case .roundedRect:
            let radius = max(0, command.radius) * min(deviceScaleX, deviceScaleY)
            let radii = bitmeadow.skia.RRectRadii(
                topLeft: radius, topRight: radius,
                bottomRight: radius, bottomLeft: radius)
            unsafe canvas.drawRRect(scaledRect(command, deviceScaleX, deviceScaleY), radii, paint)
        case .path:
            unsafe drawPathCommand(
                command, payload: payload, onto: canvas, paint: paint,
                scaleX: deviceScaleX, scaleY: deviceScaleY, edges: edges,
                resolveEffect: resolveEffect)
        case .image:
            guard command.imageHandle != 0, let image = unsafe resolveImage(command.imageHandle)
            else { break }
            unsafe canvas.drawImage(
                image, scaledRect(command, deviceScaleX, deviceScaleY), paint)
        case .textLayout:
            var rect = scaledRect(command, deviceScaleX, deviceScaleY)
            snapOrigin(of: &rect, for: command, scale: sx, at: (0, 0))
            unsafe drawText(command, in: rect, on: canvas)
        case .clipPath, .save, .restore:
            break
        }
    }

    /// One layout on a page. Its caller owns the save and restore. Fold the
    /// place into the transform, leaving Skia to scale the layout as usual.
    static func drawLabel(
        _ command: PaintCommand, at place: bitmeadow.skia.RectF, scale: Float,
        on canvas: bitmeadow.skia.Canvas
    ) {
        if let transform = command.transform {
            var matrix = deviceMatrix(transform, scaleX: scale, scaleY: scale)
            matrix[2] += place.x
            matrix[5] += place.y
            unsafe canvas.concat(matrix.span)
            var rect = scaledRect(command, 1, 1)
            snapOrigin(of: &rect, for: command, scale: scale, at: (place.x, place.y))
            unsafe drawText(command, in: rect, on: canvas)
        } else {
            var rect = scaledRect(command, scale, scale)
            snapOrigin(of: &rect, for: command, scale: scale, at: (0, 0))
            rect.x += place.x
            rect.y += place.y
            unsafe drawText(command, in: rect, on: canvas)
        }
    }

    /// Start a text command that snaps on the whole pixel nearest its origin.
    /// `rect` is in the canvas's space: already scaled without a transform,
    /// and as authored under one, which with `scale` and `place` carries it
    /// to pixels. A transform that turns or skews has no such pixel.
    private static func snapOrigin(
        of rect: inout bitmeadow.skia.RectF, for command: PaintCommand, scale: Float,
        at place: (x: Float, y: Float)
    ) {
        guard command.flags.contains(.snapsToPixels) else { return }
        guard let transform = command.transform else {
            rect.x = rect.x.rounded()
            rect.y = rect.y.rounded()
            return
        }
        guard transform.b == 0, transform.c == 0, transform.a > 0, transform.d > 0, scale > 0
        else { return }
        func snapped(_ value: Float, _ factor: Float, _ shift: Float) -> Float {
            ((factor * value + shift).rounded() - shift) / factor
        }
        rect.x = snapped(rect.x, transform.a * scale, transform.tx * scale + place.x)
        rect.y = snapped(rect.y, transform.d * scale, transform.ty * scale + place.y)
    }

    private static func drawText(
        _ command: PaintCommand, in rect: bitmeadow.skia.RectF, on canvas: bitmeadow.skia.Canvas
    ) {
        unsafe canvas.drawTextLayout(
            command.textLayoutHandle, rect, paintColor(command.color), command.overridesForeground,
            command.overridesForeground ? command.alpha : command.alpha * command.color.a)
    }

    private static func deviceMatrix(
        _ transform: PaintTransform, scaleX sx: Float, scaleY sy: Float
    ) -> [Float] {
        [
            transform.a * sx, transform.c * sx, transform.tx * sx,
            transform.b * sy, transform.d * sy, transform.ty * sy,
            0, 0, 1,
        ]
    }

    /// Lower a decoded command's style onto a façade `Paint`. Until now this set
    /// only `color`, so stroke width, blend, alpha, blur, and saturation were
    /// carried through the pipeline and then dropped at the last step.
    static func skiaPaint(
        _ command: PaintCommand, scaleX sx: Float, scaleY sy: Float
    ) -> bitmeadow.skia.Paint? {
        var paint = bitmeadow.skia.Paint()
        paint.color = paintColor(command.color)
        paint.alpha = command.alpha
        paint.antialias = command.antialias
        guard
            bitmeadow.skia.setPaintBlend(
                &paint, Int32(command.blend.rawValue)),
            bitmeadow.skia.setPaintStyle(&paint, command.stroke ? 1 : 0),
            bitmeadow.skia.setPaintStrokeCap(
                &paint, Int32(command.strokeCap.rawValue)),
            bitmeadow.skia.setPaintStrokeJoin(
                &paint, Int32(command.strokeJoin.rawValue))
        else { return nil }
        paint.blurSigma = command.blurSigma * min(sx, sy)
        paint.saturation = command.saturation
        if case .coverage = command.sample { paint.tintsImage = true }
        paint.nearestImage = command.flags.contains(.nearestImage)
        paint.strokeWidth = command.strokeWidth * min(sx, sy)
        return paint
    }

    /// Decode a command's payload slice into a Skia path and draw it with the
    /// requested shading. A payload that fails to decode is dropped rather than
    /// drawn from misread bytes; the decoder rejects out-of-range slices,
    /// inconsistent region sizes, and verbs that over-consume points.
    static func drawPathCommand(
        _ command: PaintCommand,
        payload: [UInt8],
        onto canvas: bitmeadow.skia.Canvas,
        paint: bitmeadow.skia.Paint,
        scaleX sx: Float,
        scaleY sy: Float,
        edges: PaintEdges.Local? = nil,
        resolveEffect: (UInt64) -> bitmeadow.skia.RuntimeEffect?
    ) {
        guard
            let regions = PaintPayload.decode(
                payload, offset: command.payloadOffset, length: command.payloadLength),
            let path = makeSkiaPath(
                regions, evenOdd: command.evenOddFill, scaleX: sx, scaleY: sy, edges: edges,
                snaps: command.flags.contains(.snapsToPixels))
        else { return }

        guard
            let shader = unsafe makeShader(
                command, regions: regions, scaleX: sx, scaleY: sy, resolveEffect: resolveEffect)
        else {
            if command.shading != .effect { unsafe canvas.drawPath(path, paint) }
            return
        }
        guard unsafe shader.isValid() else { return }
        unsafe canvas.drawPathWithShader(path, shader, paint)
    }

    /// Decode a command's payload into a Skia path, or nil if it does not
    /// decode. Shared by path draws and clips.
    static func decodePath(
        _ command: PaintCommand, payload: [UInt8], scaleX sx: Float, scaleY sy: Float,
        edges: PaintEdges.Local? = nil
    ) -> bitmeadow.skia.Path? {
        guard
            let regions = PaintPayload.decode(
                payload, offset: command.payloadOffset, length: command.payloadLength)
        else { return nil }
        return makeSkiaPath(
            regions, evenOdd: command.evenOddFill, scaleX: sx, scaleY: sy, edges: edges,
            snaps: command.flags.contains(.snapsToPixels))
    }

    /// Scale authored points into raster space and build the path, moving
    /// those on `edges`, or every one to a whole pixel when it `snaps`. Arc
    /// verbs encode (origin, size, angles): the first four floats scale, the
    /// two angles must not.
    static func makeSkiaPath(
        _ regions: PaintPayload.Regions, evenOdd: Bool, scaleX sx: Float, scaleY sy: Float,
        edges: PaintEdges.Local? = nil, snaps: Bool = false
    ) -> bitmeadow.skia.Path? {
        func moved(_ value: Float, _ axis: PaintEdges.Axis) -> Float {
            snaps ? axis.nearest(value) : axis.edge(value)
        }
        var verbs: [UInt8] = []
        verbs.reserveCapacity(regions.verbs.count)
        for verb in regions.verbs { verbs.append(verb.rawValue) }

        var points = regions.points
        var cursor = 0
        for verb in regions.verbs {
            switch verb {
            case .arc:
                if let edges {
                    let x = points[cursor]
                    let y = points[cursor + 1]
                    points[cursor + 2] = edges.x.edge(x + points[cursor + 2]) - x
                    points[cursor + 3] = edges.y.edge(y + points[cursor + 3]) - y
                }
                points[cursor] *= sx
                points[cursor + 1] *= sy
                points[cursor + 2] *= sx
                points[cursor + 3] *= sy
            default:
                var i = 0
                while i < verb.floatCount {
                    if let edges {
                        points[cursor + i] = moved(points[cursor + i], edges.x)
                        points[cursor + i + 1] = moved(points[cursor + i + 1], edges.y)
                    }
                    points[cursor + i] *= sx
                    points[cursor + i + 1] *= sy
                    i += 2
                }
            }
            cursor += verb.floatCount
        }

        let path = bitmeadow.skia.makePath(verbs.span, points.span, evenOdd)
        return path.isValid() ? path : nil
    }

    /// Build the shader for a command's shading, or nil for a plain color fill
    /// (and for a shading whose parameters do not decode, which falls back to
    /// the command color rather than dropping the draw entirely).
    static func makeShader(
        _ command: PaintCommand,
        regions: PaintPayload.Regions,
        scaleX sx: Float,
        scaleY sy: Float,
        resolveEffect: (UInt64) -> bitmeadow.skia.RuntimeEffect?
    ) -> bitmeadow.skia.Shader? {
        let scalars = regions.scalars
        var colors: [bitmeadow.skia.Color] = []
        colors.reserveCapacity(regions.colors.count)
        for color in regions.colors {
            colors.append(paintColor(color))
        }
        // Stops trail the geometry scalars, one per color.
        func stops(after geometry: Int) -> [Float] {
            Array(scalars.dropFirst(geometry))
        }

        switch command.shading {
        case .color:
            return nil
        case .linearGradient:
            guard scalars.count >= 4, colors.count >= 2 else { return nil }
            let positions = stops(after: 4)
            let validPositions = positions.count == colors.count ? positions : []
            return unsafe bitmeadow.skia.makeLinearGradient(
                scalars[0] * sx, scalars[1] * sy, scalars[2] * sx, scalars[3] * sy,
                colors.span, validPositions.span, .clamp)
        case .radialGradient:
            guard scalars.count >= 3, colors.count >= 2 else { return nil }
            let positions = stops(after: 3)
            let validPositions = positions.count == colors.count ? positions : []
            return unsafe bitmeadow.skia.makeRadialGradient(
                scalars[0] * sx, scalars[1] * sy, scalars[2] * min(sx, sy),
                colors.span, validPositions.span, .clamp)
        case .sweepGradient:
            guard scalars.count >= 4, colors.count >= 2 else { return nil }
            let positions = stops(after: 4)
            let validPositions = positions.count == colors.count ? positions : []
            return unsafe bitmeadow.skia.makeSweepGradient(
                scalars[0] * sx, scalars[1] * sy, scalars[2], scalars[3],
                colors.span, validPositions.span, .clamp)
        case .effect:
            guard command.effectHandle != 0,
                let effect = resolveEffect(command.effectHandle)
            else { return nil }
            return unsafe effect.makeShader(scalars.span)
        }
    }
}
