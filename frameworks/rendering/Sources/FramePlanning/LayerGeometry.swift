// Pure functions over retained layer-model state + per-output target metadata:
// the local→world matrix, world-rect mapping, rounded-clip accumulation down
// the tree, and logical→target-physical projection. Shared by the
// emit/damage walkers and hit-testing. No mutation, no allocation.

/// Per-output composition target. The renderer and damage walker are
/// parameterized by this; each output derives its own from its Display.
/// Mirrors `RenderTarget`.
internal import RenderModel

internal import struct NucleusGeometry.Rect

package struct RenderTarget: Sendable, Equatable {
    package var outputId: DisplayID
    package var logicalRect: LogicalRect
    package var pixelSize: PixelSize
    package var scale: Float
    package var fractionalScale: Double
    package var overlayUsableArea: UsableArea
    /// The display headroom images with a gain map render to: one on an SDR
    /// display, its peak over reference white on an HDR one.
    package var headroom: Float = 1
    /// How its materials blur where a pixel shows a point. Another strength
    /// takes effect with the next frame, which draws every material again.
    package var materialBlur = ExecSpec.materialBlur
}

/// Accumulated rounded clip: the intersection rect plus the per-corner radii of
/// the innermost rounded ancestor clip (world-logical, already bounds-scaled).
/// All-zero radii mean a plain rectangular clip. Mirrors `RoundedClip`.
struct RoundedClip: Equatable {
    var rect: LogicalRect
    var radii: Float4 = (0, 0, 0, 0)

    static func == (lhs: RoundedClip, rhs: RoundedClip) -> Bool {
        lhs.rect == rhs.rect && float4Equal(lhs.radii, rhs.radii)
    }
}

/// Accumulated clip state as the walker descends. Mirrors `ClipState`.
enum ClipState {
    case none
    case rect(RoundedClip)
    case empty
}

/// The bounds a layer's sublayers resolve their resizing against: the bounds
/// the producer authored and the bounds the layer presents in this frame.
struct ParentFrame {
    var model: Bounds
    var presented: Bounds
}

/// One output's pixel grid in logical coordinates: whole output pixels lie
/// at the output's origin plus multiples of one over its scale.
///
/// A layer at rest whose world transform is a plain translation is aligned
/// to its output's grid, so no edge is a blend of two pixels. Each of its
/// edges moves to the nearest pixel, measured from the origin of the window
/// it is in (`AlignedOrigin`). Rounding never adds up through nested layers,
/// so views that share an edge share its pixel whatever contains them.
/// A layer that shows a client's buffer, or a window around one, takes the
/// whole pixels nearest its size instead, wherever it lies: the client drew
/// its buffer for the size alone.
/// A layer in motion keeps its exact geometry and lands aligned. Scrolled
/// content stays aligned: its offset is whole pixels in every frame.
struct PixelGrid {
    var originX: Double
    var originY: Double
    var scale: Double

    init(_ target: RenderTarget) {
        originX = target.logicalRect.x
        originY = target.logicalRect.y
        scale = target.fractionalScale
    }

    /// The logical length of the whole pixels nearest `length`.
    func alignedLength(_ length: Float) -> Float {
        guard length > 0, scale > 0 else { return length }
        return Float((Double(length) * scale).rounded() / scale)
    }

    /// `value`, a distance from a whole pixel, as the nearest whole pixels.
    func aligned(_ value: Double) -> Double {
        guard scale > 0 else { return value }
        return Self.nearest(value * scale) / scale
    }

    /// The boundary between pixels nearest `position`, in pixels. Halfway goes
    /// up on either side of zero, and so does what only the rounding of a sum
    /// kept below halfway, so an edge reached by two sums has one boundary.
    static func nearest<Value: BinaryFloatingPoint>(_ position: Value) -> Value {
        (position + 0.5 + 1 / 1024).rounded(.down)
    }

    /// The pixels between the boundaries nearest the edges of a span at
    /// `start`, a distance from a whole pixel: at least one where the span has
    /// a length. A rule, a span of one point or less, has the pixels nearest
    /// its thickness wherever it lies, and ends at its far edge's boundary, so
    /// what follows it covers none of it.
    func alignedSpan(_ start: Double, _ length: Float) -> (start: Double, length: Float) {
        guard scale > 0, length > 0 else { return (aligned(start), length) }
        let near = Self.nearest(start * scale)
        let far = Self.nearest((start + Double(length)) * scale)
        guard length <= 1 else {
            return (near / scale, Float(max(far - near, 1) / scale))
        }
        let thickness = Double(PixelGrid.wholeWidth(length * Float(scale)))
        return ((far - thickness) / scale, Float(thickness / scale))
    }

    /// The whole pixels a line `width` pixels wide is drawn with: the nearest
    /// number, and at least one for a line that has a width.
    static func wholeWidth(_ width: Float) -> Float {
        width > 0 ? max(nearest(width), 1) : 0
    }

    /// Where layers under `parentMatrix`, a plain translation, measure from.
    func origin(at parentMatrix: M44) -> AlignedOrigin {
        AlignedOrigin(
            baseX: originX, baseY: originY,
            x: Double(parentMatrix.c3.x) - originX, y: Double(parentMatrix.c3.y) - originY)
    }
}

/// Where an aligned layer's sublayers measure from: a whole pixel, and the
/// layer's exact distance from it. A window's own origin is the whole pixel
/// for all its contents, so moving the window rounds none of them anew.
struct AlignedOrigin: Equatable {
    /// The whole pixel, in world coordinates.
    var baseX: Double
    var baseY: Double
    /// The layer's own origin from there, as authored.
    var x: Double
    var y: Double

    /// The origin of content scrolled by `offset`, which shows at whole pixels.
    func scrolled(by offset: Point2D, on grid: PixelGrid) -> AlignedOrigin {
        AlignedOrigin(
            baseX: baseX - grid.aligned(Double(offset.x)),
            baseY: baseY - grid.aligned(Double(offset.y)), x: x, y: y)
    }
}

/// A layer's geometry in one frame: its presented bounds and its local →
/// parent matrix, with its resizing resolved against its parent's frame.
struct ResolvedLayerGeometry {
    var bounds: Bounds
    var localMatrix: M44
}

/// Resolve `layer`'s geometry for this frame. Its own presented values come
/// through the `effective*` getters, so in-flight animations drive them; its
/// resizing then follows `parent`'s presented bounds. A layer without a
/// parent frame (a root) keeps its own geometry. With a `grid`, the layer's
/// size is whole pixels of it (see `PixelGrid`).
func resolveLayerGeometry(
    _ layer: Layer, in parent: ParentFrame?, grid: PixelGrid? = nil
) -> ResolvedLayerGeometry {
    var bounds = layer.effectiveBounds()
    var position = layer.effectivePosition()
    let anchor = layer.effectiveAnchorPoint()
    func aligned(_ bounds: Bounds) -> Bounds {
        guard let grid else { return bounds }
        return Bounds(w: grid.alignedLength(bounds.w), h: grid.alignedLength(bounds.h))
    }
    switch (layer.model.properties.resizing, parent) {
    case (.scalesToFill, let parent?):
        bounds = aligned(bounds)
        let sx = bounds.w > 0 ? parent.presented.w / bounds.w : 1
        let sy = bounds.h > 0 ? parent.presented.h / bounds.h : 1
        return ResolvedLayerGeometry(bounds: bounds, localMatrix: M44.scale(sx, sy, 1))
    case (.autoresizing(let mask), let parent?):
        let x = autoresize(
            start: position.x - anchor.x * bounds.w, length: bounds.w,
            parentModel: parent.model.w, parentPresented: parent.presented.w,
            leading: mask.contains(.flexibleLeftMargin), size: mask.contains(.flexibleWidth),
            trailing: mask.contains(.flexibleRightMargin))
        let y = autoresize(
            start: position.y - anchor.y * bounds.h, length: bounds.h,
            parentModel: parent.model.h, parentPresented: parent.presented.h,
            leading: mask.contains(.flexibleTopMargin), size: mask.contains(.flexibleHeight),
            trailing: mask.contains(.flexibleBottomMargin))
        bounds = aligned(Bounds(w: x.length, h: y.length))
        position = Point2D(x: x.start + anchor.x * x.length, y: y.start + anchor.y * y.length)
    case (.none, _), (.scalesToFill, nil), (.autoresizing, nil):
        bounds = aligned(bounds)
    }
    return ResolvedLayerGeometry(
        bounds: bounds,
        localMatrix: M44.layerComposition(
            position: position,
            anchorPoint: anchor,
            transform: layer.composedTransform(),
            width: bounds.w,
            height: bounds.h))
}

/// One axis of autoresizing: the parent's change in length is shared among
/// the flexible parts (leading margin, length, trailing margin) in proportion
/// to their current lengths, or equally when those sum to zero or less.
private func autoresize(
    start: Float, length: Float, parentModel: Float, parentPresented: Float,
    leading: Bool, size: Bool, trailing: Bool
) -> (start: Float, length: Float) {
    let delta = parentPresented - parentModel
    let flexible = SIMD3<Float>(leading ? 1 : 0, size ? 1 : 0, trailing ? 1 : 0)
    let count = flexible.sum()
    guard delta != 0, count > 0 else { return (start, length) }
    let parts = flexible * SIMD3(start, length, parentModel - start - length)
    let total = parts.x + parts.y + parts.z
    let share = total > 0 ? delta * parts / total : delta * flexible / count
    return (start + share.x, max(0, length + share.y))
}

/// The matrix children compose against: the layer's own world matrix, shifted
/// by its scroll offset.
///
/// The offset applies to children and not to the layer's own content, borders,
/// or shadow — a scrolling view's frame and chrome stay put while what it
/// contains moves. This is the one place scrolling exists in the renderer: a
/// scroll is a property update on one layer, and no descendant re-records.
func layerContentMatrix(_ worldMatrix: M44, _ layer: Layer, compiled: CompiledLayer? = nil) -> M44 {
    let scroll = compiled?.scroll ?? layer.effectiveScrollOffset()
    guard scroll.x != 0 || scroll.y != 0 else { return worldMatrix }
    return worldMatrix.concat(M44.translate(-scroll.x, -scroll.y, 0))
}

/// Map a layer's local bounds-rect into world logical space. Mirrors
/// `mappedLogicalRect`.
func mappedLogicalRect(_ worldMatrix: M44, _ bounds: Bounds) -> LogicalRect {
    let mapped = worldMatrix.mapRect(0, 0, bounds.w, bounds.h)
    return LogicalRect(
        x: Double(mapped.x), y: Double(mapped.y),
        width: Double(mapped.w), height: Double(mapped.h))
}

/// Intersection of two logical rects; nil if degenerate. Mirrors
/// `intersectLogicalRects`.
func intersectLogicalRects(_ a: LogicalRect, _ b: LogicalRect) -> LogicalRect? {
    let x0 = max(a.x, b.x)
    let y0 = max(a.y, b.y)
    let x1 = min(a.maxX, b.maxX)
    let y1 = min(a.maxY, b.maxY)
    if x1 <= x0 || y1 <= y0 { return nil }
    return LogicalRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
}

/// Signed area of the intersection of two logical rects (0 if disjoint).
/// Mirrors `rectIntersectionArea`.
func rectIntersectionArea(_ a: LogicalRect, _ b: LogicalRect) -> Double {
    let left = max(a.x, b.x)
    let top = max(a.y, b.y)
    let right = min(a.maxX, b.maxX)
    let bottom = min(a.maxY, b.maxY)
    if right <= left || bottom <= top { return 0 }
    return (right - left) * (bottom - top)
}

/// World-space rounded clip of a layer's own clip, if set, fitted to the
/// layer's presented `bounds`. Mirrors `layerClipRect`.
func layerClipRect(
    _ layer: Layer, _ bounds: Bounds, _ worldMatrix: M44, prepared: RenderClip? = nil
) -> RoundedClip? {
    guard
        let clip = prepared
            ?? ComposeHelpers.scaledClipForBounds(
                clip: layer.model.properties.clip,
                modelBounds: layer.model.properties.bounds,
                effectiveBounds: bounds)
    else { return nil }
    let clipMatrix = worldMatrix.concat(clip.transform)
    let mapped = clipMatrix.mapRect(clip.rect.0, clip.rect.1, clip.rect.2, clip.rect.3)
    return RoundedClip(
        rect: LogicalRect(
            x: Double(mapped.x), y: Double(mapped.y),
            width: Double(mapped.w), height: Double(mapped.h)),
        radii: clip.radii)
}

/// Fold `layer`'s local clip into the inherited parent clip. An empty result
/// propagates. The tighter (innermost) rounded clip's radii win. Mirrors
/// `accumulateClip`.
func accumulateClip(
    _ parentClip: ClipState, _ layer: Layer, _ bounds: Bounds, _ worldMatrix: M44,
    prepared: RenderClip? = nil
) -> ClipState {
    let localClip = layerClipRect(layer, bounds, worldMatrix, prepared: prepared)
    switch parentClip {
    case .empty:
        return .empty
    case .none:
        if let clip = localClip { return .rect(clip) }
        return .none
    case .rect(let parent):
        guard let clip = localClip else { return .rect(parent) }
        if let merged = intersectLogicalRects(parent.rect, clip.rect) {
            return .rect(RoundedClip(rect: merged, radii: mergeClipRadii(parent, clip, merged)))
        }
        return .empty
    }
}

/// Pick the radii for a merged clip. The innermost rounded clip whose rect
/// equals the merged intersection owns the corners; otherwise square. Mirrors
/// `mergeClipRadii`.
private func mergeClipRadii(_ parent: RoundedClip, _ child: RoundedClip, _ merged: LogicalRect)
    -> Float4
{
    let childRounded =
        child.radii.0 > 0 || child.radii.1 > 0 || child.radii.2 > 0 || child.radii.3 > 0
    let parentRounded =
        parent.radii.0 > 0 || parent.radii.1 > 0 || parent.radii.2 > 0 || parent.radii.3 > 0
    if childRounded && rectsApproxEqual(child.rect, merged) { return child.radii }
    if parentRounded && rectsApproxEqual(parent.rect, merged) { return parent.radii }
    return (0, 0, 0, 0)
}

private func rectsApproxEqual(_ a: LogicalRect, _ b: LogicalRect) -> Bool {
    let eps = 0.5
    return abs(a.x - b.x) <= eps && abs(a.y - b.y) <= eps && abs(a.width - b.width) <= eps
        && abs(a.height - b.height) <= eps
}

/// Clip a layer's rect against the accumulated clip; nil if fully clipped.
/// Mirrors `clipLayerRect`.
func clipLayerRect(_ clip: ClipState, _ rect: LogicalRect) -> LogicalRect? {
    switch clip {
    case .none: return rect
    case .empty: return nil
    case .rect(let clipRect): return intersectLogicalRects(rect, clipRect.rect)
    }
}

/// The accumulated clip's per-corner radii (`[TL, TR, BR, BL]`), or all-zero.
/// Mirrors `clipRadii`.
func clipRadii(_ clip: ClipState) -> Float4 {
    switch clip {
    case .none, .empty: return (0, 0, 0, 0)
    case .rect(let clipRect): return clipRect.radii
    }
}

/// The accumulated clip's bounding rect, or nil if unbounded/empty. Mirrors
/// `clipRect`.
func clipRect(_ clip: ClipState) -> LogicalRect? {
    switch clip {
    case .none, .empty: return nil
    case .rect(let clipRect): return clipRect.rect
    }
}

/// Logical-x → target-physical-x (target-local, origin at target rect).
func logicalToTargetPhysicalX(_ target: RenderTarget, _ logicalX: Double) -> Double {
    (logicalX - target.logicalRect.x) * target.fractionalScale
}

/// Logical-y → target-physical-y.
func logicalToTargetPhysicalY(_ target: RenderTarget, _ logicalY: Double) -> Double {
    (logicalY - target.logicalRect.y) * target.fractionalScale
}

/// Whether a logical-space rect overlaps this target's output area. Mirrors
/// `logicalRectIntersectsTarget`.
func logicalRectIntersectsTarget(
    _ target: RenderTarget, _ x: Double, _ y: Double, _ width: Double, _ height: Double
) -> Bool {
    rectIntersectionArea(
        LogicalRect(x: x, y: y, width: width, height: height),
        target.logicalRect) > 0
}
