// The per-layer geometric lowering between the retained tree and the plan's
// operations: world matrix, clip, visible rect and combined opacity.

internal import RenderModel

internal import struct NucleusGeometry.Rect
// MARK: - Per-layer geometric lowering

/// The resolved per-layer geometry the rest of lowering consumes. Mirrors
/// `LayerInput`.
struct LayerInput {
    var layerId: UInt64
    var layer: Layer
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
    var aligned: Bool = false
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
    atRest: Bool = false,
    compiled: CompiledLayer? = nil, preparedClip: RenderClip? = nil
) -> LayerInput? {
    // Only a layer at rest, translated without scale or rotation, aligns.
    let alignment =
        atRest && parentMatrix.isTranslation
            && (compiled?.translates ?? layer.composedTransform().isTranslation)
        ? grid : nil
    // A client's buffer has the pixels of its size alone, wherever it lies. A
    // painting is drawn for the pixels between its edges.
    let painted = if case .paint = layer.presentedContent() { true } else { false }
    let sizing = painted ? nil : alignment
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
    var aligned = false
    if let alignment, worldMatrix.isTranslation {
        if painted {
            bounds = alignment.alignedSize(bounds, x: worldMatrix.c3.x, y: worldMatrix.c3.y)
        }
        worldMatrix.c3.x = alignment.alignedX(worldMatrix.c3.x)
        worldMatrix.c3.y = alignment.alignedY(worldMatrix.c3.y)
        aligned = true
    }
    // Resizing or fractional alignment can change the scale of the authored clip.
    let usePrepared = preparedClip != nil && bounds == layer.effectiveBounds()
    let clip = accumulateClip(
        parentClip, layer, bounds, worldMatrix, prepared: usePrepared ? preparedClip : nil)
    if case .empty = clip { return nil }
    let layerRect = mappedLogicalRect(worldMatrix, bounds)
    return LayerInput(
        layerId: layerId, layer: layer, bounds: bounds,
        parentMatrix: parentMatrix, worldMatrix: worldMatrix, clip: clip,
        layerRect: layerRect, visibleRect: clipLayerRect(clip, layerRect),
        combinedOpacity: parentOpacity * layerOpacity, aligned: aligned)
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
