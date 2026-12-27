// Pure per-layer plan-command lowering. A content
// layer's textured-quad emission (fill-vs-native sizing, source-rect basis,
// rounded content mask, opaque coverage) and the accumulated-clip rounded mask.
//
// The live emit walker calls these geometry helpers directly.

/// Where a layer's texture content comes from. Mirrors `TextureContentKind`.
internal import RenderModel

internal import struct NucleusGeometry.Rect
internal import NucleusGraphics

enum TextureContentKind {
    case compositorExternal
    case waylandExternal
    case paint
    case snapshot
}

/// A resolved textured content source for a layer. Mirrors `TextureContent`.
struct TextureContent {
    var texture: PlanTextureHandle
    var kind: TextureContentKind
    var role: TextureQuadRole
    var srcOriginX: Double = 0
    var srcOriginY: Double = 0
    var srcWidth: Double
    var srcHeight: Double
    var transform = BufferTransform.none
    var logicalSize: Bounds
    var opaqueFullSurface: Bool = false
}

/// Lower a content layer into a textured quad. Nil when fully clipped. Mirrors
/// `lowerTextureQuad`.
func lowerTextureQuad(_ target: RenderTarget, _ input: LayerInput, _ content: TextureContent)
    -> TextureQuad?
{
    let frac = target.fractionalScale
    let targetSize = Bounds(w: Float(input.layerRect.width), h: Float(input.layerRect.height))

    // A non-identity world scale makes the layer's world rect differ from its
    // model bounds; the texture must then FILL the scaled rect. The threshold
    // ignores sub-pixel rounding so identity layers keep the native mapping.
    let layerIsScaled =
        abs(targetSize.w - input.bounds.w) > 0.5 || abs(targetSize.h - input.bounds.h) > 0.5
    let contentOverflows =
        content.logicalSize.w > targetSize.w || content.logicalSize.h > targetSize.h
    let fillRect = contentOverflows || layerIsScaled
    // An aligned layer shows its content over whole output pixels: a buffer
    // rendered at the output's scale for a logical size whose pixels are
    // fractional is round(size × scale) pixels, which it then covers exactly.
    let grid = input.aligned ? PixelGrid(target) : nil
    let contentW = grid?.alignedLength(content.logicalSize.w) ?? content.logicalSize.w
    let contentH = grid?.alignedLength(content.logicalSize.h) ?? content.logicalSize.h
    let renderedW: Double = fillRect ? Double(targetSize.w) : Double(contentW)
    let renderedH: Double = fillRect ? Double(targetSize.h) : Double(contentH)
    let rendered = LogicalRect(
        x: input.layerRect.x, y: input.layerRect.y, width: renderedW, height: renderedH)
    guard let visible = clipLayerRect(input.clip, rendered) else { return nil }

    // For a scaled layer the buffer stretches across the rendered extent, so the
    // source-per-logical basis is the rendered size; otherwise the buffer's
    // native logical size.
    let srcBasisW: Double = layerIsScaled ? renderedW : Double(contentW)
    let srcBasisH: Double = layerIsScaled ? renderedH : Double(contentH)
    // The shown part of the buffer, turned upright.
    let transform = content.transform
    let uprightW = transform.swapsAxes ? content.srcHeight : content.srcWidth
    let uprightH = transform.swapsAxes ? content.srcWidth : content.srcHeight
    let across = shownPixels(
        from: visible.x - rendered.x, visible.width, of: srcBasisW, holding: uprightW,
        outputScale: frac)
    let down = shownPixels(
        from: visible.y - rendered.y, visible.height, of: srcBasisH, holding: uprightH,
        outputScale: frac)

    var contentMask = roundedClipMask(target, input.clip)

    var dst = PlanRect(
        x: Float(logicalToTargetPhysicalX(target, visible.x)),
        y: Float(logicalToTargetPhysicalY(target, visible.y)),
        w: Float(visible.width * frac),
        h: Float(visible.height * frac))
    if input.aligned {
        // Whole pixels, without the logical round trip's float error.
        let right = (dst.x + dst.w).rounded()
        let bottom = (dst.y + dst.h).rounded()
        dst.x = dst.x.rounded()
        dst.y = dst.y.rounded()
        dst.w = right - dst.x
        dst.h = bottom - dst.y
        // A mask along the same pixels loses the same error. The least of it
        // leaves the content short of its mask, which draws a rounded edge
        // otherwise than where the two meet.
        contentMask?.rect.settleEdges()
    }

    let opaqueRect: PlanRect?
    if !content.opaqueFullSurface || input.combinedOpacity != 1 {
        opaqueRect = nil
    } else if let mask = contentMask {
        // A rounded window still hides its middle. Stay a pixel inside the
        // antialiased mask, beyond both corner arcs on each side. Keep the
        // destination and texture mapping of the original draw.
        let left = max(dst.x, mask.rect.x + max(mask.radii.0, mask.radii.3) + 1)
        let right = min(
            dst.x + dst.w, mask.rect.x + mask.rect.w - max(mask.radii.1, mask.radii.2) - 1)
        let top = max(dst.y, mask.rect.y + 1)
        let bottom = min(dst.y + dst.h, mask.rect.y + mask.rect.h - 1)
        opaqueRect =
            right > left && bottom > top
            ? PlanRect(x: left, y: top, w: right - left, h: bottom - top) : nil
    } else {
        opaqueRect = dst
    }

    let src = transform.apply(
        to: BufferPixelRect(
            x: across.start, y: down.start, width: across.length, height: down.length),
        width: uprightW, height: uprightH)
    let columns = bufferSpan(
        src.x, src.width, origin: content.srcOriginX, within: content.srcWidth)
    let rows = bufferSpan(
        src.y, src.height, origin: content.srcOriginY, within: content.srcHeight)

    return TextureQuad(
        layerId: input.layerId,
        role: content.role,
        texture: content.texture,
        dst: dst,
        src: PlanRect(x: columns.start, y: rows.start, w: columns.length, h: rows.length),
        transform: transform,
        alpha: input.combinedOpacity,
        maskRRect: contentMask,
        opaqueRect: opaqueRect)
}

/// The buffer pixels that `length` points of a side of the content show from
/// `start` on, where `side` points hold `pixels` of them.
///
/// Where the content is not cut it ends exactly where its buffer does. Its
/// layer's size and its own are worked out apart, and float error between the
/// two would have an encoder sample past the buffer or stop short of it. Only
/// an edge that lies on the content's own is such an error, which is judged on
/// the display: a buffer pixel can cover thousands of its pixels, and a
/// distance that is nothing there can be all that shows of the buffer.
private func shownPixels(
    from start: Double, _ length: Double, of side: Double, holding pixels: Double,
    outputScale: Double
) -> (start: Double, length: Double) {
    let tolerance = 0.01 / outputScale
    let pixelsPerPoint = side > 0 ? pixels / side : outputScale
    let end = start + length
    let first = start < tolerance ? 0 : start * pixelsPerPoint
    let last = abs(end - side) < tolerance ? pixels : end * pixelsPerPoint
    return (first, last - first)
}

/// `length` pixels from `start` on, along a side of the shown part of a
/// buffer, which is `side` pixels from `origin` on.
private func bufferSpan(
    _ start: Double, _ length: Double, origin: Double, within side: Double
) -> (start: Float, length: Float) {
    let first = Float(origin + start)
    // Rounded apart, a start and a length can add up past the end they reach.
    let reachesEnd = Float(start + length) == Float(side)
    return (first, reachesEnd ? Float(origin + side) - first : Float(length))
}

/// Build a per-corner rounded mask from the accumulated clip state, in target-
/// physical pixels. Nil for unbounded/empty/square clips. Mirrors
/// `roundedClipMask`.
func roundedClipMask(_ target: RenderTarget, _ clip: ClipState) -> RRectMask? {
    let radii = clipRadii(clip)
    if radii.0 <= 0 && radii.1 <= 0 && radii.2 <= 0 && radii.3 <= 0 { return nil }
    guard let rect = clipRect(clip) else { return nil }
    let frac = target.fractionalScale
    let maskW = Float(rect.width * frac)
    let maskH = Float(rect.height * frac)
    if maskW <= 0 || maskH <= 0 { return nil }
    return RRectMask(
        rect: PlanRect(
            x: Float(logicalToTargetPhysicalX(target, rect.x)),
            y: Float(logicalToTargetPhysicalY(target, rect.y)),
            w: maskW, h: maskH),
        radii: (
            Float(Double(radii.0) * frac), Float(Double(radii.1) * frac),
            Float(Double(radii.2) * frac), Float(Double(radii.3) * frac)
        ))
}
