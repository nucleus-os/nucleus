// The per-layer geometric lowering between the retained tree and the plan's
// operations: world matrix, clip, visible rect and combined opacity.

internal import struct NucleusGeometry.Rect
// MARK: - Per-layer geometric lowering

/// The resolved per-layer geometry the rest of lowering consumes. Mirrors
/// `LayerInput`.
struct LayerInput {
    var layerId: UInt64
    /// The layer's presented bounds, its resizing resolved.
    var bounds: Bounds
    var parentMatrix: M44
    var worldMatrix: M44
    var clip: ClipState
    var layerRect: LogicalRect
    var visibleRect: LogicalRect?
    var combinedOpacity: Float
    /// Whether the layer is aligned to its output's pixel grid this frame
    /// (see `PixelGrid`).
    var aligned: Bool { origin != nil }
    /// Where the layer's sublayers measure from, when it is aligned.
    var origin: AlignedOrigin?
    /// The width the layer was given, before alignment moved its edges to
    /// whole pixels.
    var givenWidth: Float = 0
}

/// Resolve a layer's world matrix, accumulated clip, mapped rect, visible rect,
/// and combined opacity. Nil when the layer is fully clipped. Mirrors
/// `lowerLayerInput`.
func lowerLayerInput(
    layerId: UInt64,
    layer: Layer,
    parentMatrix: M44,
    parentOpacity: Float,
    parentClip: ClipState,
    parentFrame: ParentFrame?,
    layerOpacity: Float,
    grid: PixelGrid? = nil,
    origin parentOrigin: AlignedOrigin? = nil,
    atRest: Bool = false,
    compiled: CompiledLayer? = nil, preparedClip: RenderClip? = nil
) -> LayerInput? {
    // Only a layer at rest, translated without scale or rotation, aligns.
    let alignment =
        atRest && parentMatrix.isTranslation
            && (compiled?.translates ?? layer.composedTransform().isTranslation)
        ? grid : nil
    // A client's buffer has the pixels of its size alone, wherever it lies.
    let isSized =
        switch layer.content {
        case .external, .snapshot: true
        case .paint: false
        case .none: layer.model.properties.framesClient
        }
    let sizing = isSized ? alignment : nil
    let geometry: ResolvedLayerGeometry
    if let local = compiled?.local,
        sizing == nil
            || (sizing?.alignedLength(local.bounds.w) == local.bounds.w
                && sizing?.alignedLength(local.bounds.h) == local.bounds.h)
    {
        geometry = local
    } else {
        geometry = resolveLayerGeometry(layer, in: parentFrame, grid: sizing)
    }
    var bounds = geometry.bounds
    var worldMatrix = parentMatrix.concat(geometry.localMatrix)
    var origin: AlignedOrigin?
    if let alignment, worldMatrix.isTranslation {
        var from = parentOrigin ?? alignment.origin(at: parentMatrix)
        from.x += Double(geometry.localMatrix.c3.x)
        from.y += Double(geometry.localMatrix.c3.y)
        if isSized {
            // Its contents round from its own whole pixel.
            from = AlignedOrigin(
                baseX: from.baseX + alignment.aligned(from.x),
                baseY: from.baseY + alignment.aligned(from.y), x: 0, y: 0)
            worldMatrix.c3.x = Float(from.baseX)
            worldMatrix.c3.y = Float(from.baseY)
        } else {
            let across = alignment.alignedSpan(from.x, bounds.w)
            let down = alignment.alignedSpan(from.y, bounds.h)
            bounds = Bounds(w: across.length, h: down.length)
            worldMatrix.c3.x = Float(from.baseX + across.start)
            worldMatrix.c3.y = Float(from.baseY + down.start)
        }
        origin = from
    } else if let parentOrigin {
        // In motion or turned: exactly where it is, not where its parent's
        // rounding would carry it.
        var exact = parentMatrix
        exact.c3.x = Float(parentOrigin.baseX + parentOrigin.x)
        exact.c3.y = Float(parentOrigin.baseY + parentOrigin.y)
        worldMatrix = exact.concat(geometry.localMatrix)
    }
    // Resizing or fractional alignment can change the scale of the authored clip.
    let usePrepared = preparedClip != nil && bounds == layer.effectiveBounds()
    let clip = accumulateClip(
        parentClip, layer, bounds, worldMatrix, prepared: usePrepared ? preparedClip : nil)
    if case .empty = clip { return nil }
    let layerRect = mappedLogicalRect(worldMatrix, bounds)
    return LayerInput(
        layerId: layerId, bounds: bounds,
        parentMatrix: parentMatrix, worldMatrix: worldMatrix, clip: clip,
        layerRect: layerRect, visibleRect: clipLayerRect(clip, layerRect),
        combinedOpacity: parentOpacity * layerOpacity, origin: origin,
        givenWidth: geometry.bounds.w)
}

/// Wayland-surface backdrop source kinds with distinct synthetic ids. Mirrors
/// `SurfaceBackdropKind`.
enum SurfaceBackdropKind: UInt32 {
    case waylandSurface = 0
    case kdeSurface = 1
    case popup = 2
}

/// Distinct nonzero synthetic layer id per (layer, kind, region). Mirrors
/// `surfaceBackdropLayerId`.
func surfaceBackdropLayerId(_ layerId: UInt64, _ kind: SurfaceBackdropKind, _ regionIndex: UInt32)
    -> UInt64
{
    var h = SceneHasher(seed: 0x6616_2c4b_0e1f_91a7)
    h.u64(layerId)
    h.u64(UInt64(kind.rawValue))
    h.u64(UInt64(regionIndex))
    let id = h.final()
    return id == 0 ? 1 : id
}

// MARK: - Hasher

/// FNV-1a-64, seeded per use.
struct SceneHasher {
    private var state: UInt64
    private static let prime: UInt64 = 0x0000_0100_0000_01b3

    init(seed: UInt64) { state = seed }

    mutating func byte(_ b: UInt8) {
        state = (state ^ UInt64(b)) &* SceneHasher.prime
    }
    mutating func u64(_ v: UInt64) {
        var x = v
        for _ in 0..<8 {
            byte(UInt8(x & 0xff))
            x >>= 8
        }
    }
    func final() -> UInt64 { state }
}
