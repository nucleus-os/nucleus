//
// One native execution plan per output: ordered draw/clip/backdrop/external
// commands, immutable resource handles + sampling descriptors, damage
// rectangles, the direct-scanout candidate, requested frame callbacks,
// diagnostic counters, and plan identity. Variable collections reuse capacity
// across frames (`reset` keeps storage).

// MARK: - Resource handles + descriptors

/// Opaque renderer texture handle. Mirrors `composition_plan.PlanTextureHandle`
/// (`enum(u64)`, `invalid = 0`).
package import RenderModel

package struct PlanTextureHandle: Equatable, Hashable {
    package var raw: UInt64 = 0
    static let invalid = PlanTextureHandle(raw: 0)
    package var isValid: Bool { raw != 0 }
    static func fromRaw(_ value: UInt64) -> PlanTextureHandle { PlanTextureHandle(raw: value) }

    package init(raw: UInt64 = 0) {
        self.raw = raw
    }
}

/// Which sampler/pipeline a textured draw uses. Mirrors `TextureQuadRole`.
package enum TextureQuadRole: Hashable {
    case content
    case paint
    case snapshot
    case remoteHost
    case shadow
    case fill
    case shell
    case unknown
}

/// Complete identity of a texture reference in a frame plan. Numeric handles
/// are allocated independently by paint, client-surface, and snapshot owners;
/// the role is therefore part of the identity rather than draw-only metadata.
package struct PlanTextureReference: Equatable, Hashable {
    package var role: TextureQuadRole
    package var handle: PlanTextureHandle

    package init(role: TextureQuadRole, handle: PlanTextureHandle) {
        self.role = role
        self.handle = handle
    }
}

/// Composite blend. Mirrors `BlendMode`.
package enum BlendMode {
    case srcOver
    case src
}

/// Per-corner rounded mask in target-physical pixels. Mirrors `RRectMask`.
package struct RRectMask: Equatable {
    package var rect: PlanRect
    /// `[topLeft, topRight, bottomRight, bottomLeft]`.
    package var radii: Float4 = (0, 0, 0, 0)

    package static func == (lhs: RRectMask, rhs: RRectMask) -> Bool {
        lhs.rect == rhs.rect && float4Equal(lhs.radii, rhs.radii)
    }

    package init(rect: PlanRect, radii: Float4 = (0, 0, 0, 0)) {
        self.rect = rect
        self.radii = radii
    }
}

/// Which foreground-vibrancy chroma-preserving filter a content draw runs.
/// Mirrors `ForegroundVibrancyVariant`.
package enum ForegroundVibrancyVariant: UInt8 {
    case light = 0
    case dark = 1
}

/// Reference from a content draw to an upstream backdrop group. Mirrors
/// `ForegroundVibrancy`.
package struct ForegroundVibrancy {
    package var backdropGroupId: UInt64
    package var variant: ForegroundVibrancyVariant
}

// MARK: - Draw commands

/// A textured draw. Mirrors `TextureQuad`.
package struct TextureQuad {
    package var layerId: UInt64 = 0
    package var zBand: Int32 = 0
    package var role: TextureQuadRole = .unknown
    package var texture: PlanTextureHandle?
    package var dst: PlanRect
    /// When a clip reveals only part of an unsampled paint backing, dst
    /// remains the visible footprint for occlusion and damage.
    package var unclippedPaintDestination: PlanRect?
    package var src: PlanRect
    package var alpha: Float
    package var blendMode: BlendMode = .srcOver
    package var maskRRect: RRectMask?
    package var opaqueRect: PlanRect?
    package var foregroundVibrancy: ForegroundVibrancy?
    /// Layer-local logical paint damage. Nil means a complete texture rebuild.
    package var localPaintDamage: RenderRect?

    package init(
        layerId: UInt64 = 0, zBand: Int32 = 0, role: TextureQuadRole = .unknown,
        texture: PlanTextureHandle? = nil, dst: PlanRect,
        unclippedPaintDestination: PlanRect? = nil, src: PlanRect, alpha: Float,
        blendMode: BlendMode = .srcOver, maskRRect: RRectMask? = nil, opaqueRect: PlanRect? = nil,
        foregroundVibrancy: ForegroundVibrancy? = nil, localPaintDamage: RenderRect? = nil
    ) {
        self.layerId = layerId
        self.zBand = zBand
        self.role = role
        self.texture = texture
        self.dst = dst
        self.unclippedPaintDestination = unclippedPaintDestination
        self.src = src
        self.alpha = alpha
        self.blendMode = blendMode
        self.maskRRect = maskRRect
        self.opaqueRect = opaqueRect
        self.foregroundVibrancy = foregroundVibrancy
        self.localPaintDamage = localPaintDamage
    }
}

/// A solid fill. Mirrors `FillQuad`.
package struct FillQuad {
    package var zBand: Int32 = 0
    package var dst: PlanRect
    package var color: Float4
    package var blendMode: BlendMode = .srcOver
    package var maskRRect: RRectMask?

    package init(
        zBand: Int32 = 0, dst: PlanRect, color: Float4, blendMode: BlendMode = .srcOver,
        maskRRect: RRectMask? = nil
    ) {
        self.zBand = zBand
        self.dst = dst
        self.color = color
        self.blendMode = blendMode
        self.maskRRect = maskRRect
    }
}

/// Vector visual-style draw emitted directly into the ordered command stream.
/// Background, borders, and corner geometry remain independent of content.
package struct VisualStyleQuad {
    package var dst: PlanRect
    package var backgroundColor: Float4
    package var borderWidths: Float4
    package var borderTopColor: Float4
    package var borderRightColor: Float4
    package var borderBottomColor: Float4
    package var borderLeftColor: Float4
    package var cornerRadii: Float4
    package var alpha: Float

    package init(
        dst: PlanRect, backgroundColor: Float4, borderWidths: Float4, borderTopColor: Float4,
        borderRightColor: Float4, borderBottomColor: Float4, borderLeftColor: Float4,
        cornerRadii: Float4, alpha: Float
    ) {
        self.dst = dst
        self.backgroundColor = backgroundColor
        self.borderWidths = borderWidths
        self.borderTopColor = borderTopColor
        self.borderRightColor = borderRightColor
        self.borderBottomColor = borderBottomColor
        self.borderLeftColor = borderLeftColor
        self.cornerRadii = cornerRadii
        self.alpha = alpha
    }
}

package struct ShadowMaterial {
    package var layerId: UInt64
    package var revision: UInt64
    package var rasterWidth: Int32
    package var rasterHeight: Int32
    package var shapeRect: PlanRect
    package var cornerRadii: Float4
    package var blurSigma: Float
    package var color: Float4
}

/// A padded shadow draw. `material` is rasterized before command recording.
package struct ShadowQuad {
    package var zBand: Int32 = 0
    package var texture: PlanTextureHandle?
    package var material: ShadowMaterial? = nil
    package var dst: PlanRect
    package var src: PlanRect
    package var alpha: Float

    package init(
        zBand: Int32 = 0, texture: PlanTextureHandle? = nil, material: ShadowMaterial? = nil,
        dst: PlanRect, src: PlanRect, alpha: Float
    ) {
        self.zBand = zBand
        self.texture = texture
        self.material = material
        self.dst = dst
        self.src = src
        self.alpha = alpha
    }
}

/// One ordered visual operation. Mirrors `Op`.
package enum PlanOp {
    case textureQuad(TextureQuad)
    case fillQuad(FillQuad)
    case visualStyle(VisualStyleQuad)
    case shadowQuad(ShadowQuad)
    case backdrop(ExecSpec)
}

// MARK: - Ordered backdrop commands

/// A fully resolved backdrop execution spec. Mirrors `ExecSpec`.
package struct ExecSpec {
    package var clearBlurSigma: Float?
    /// Keep the input halo even when an opaque sibling covers it later.
    package var sampleRegion: PlanRect {
        guard let sigma = clearBlurSigma else { return region }
        let padding = (3 * sigma).rounded(.up)
        return PlanRect(
            x: region.x - padding, y: region.y - padding,
            w: region.w + 2 * padding, h: region.h + 2 * padding)
    }
    package var layerId: UInt64
    package var zBand: Int32 = 0
    package var groupId: UInt64
    package var blendingMode: BackdropBlendingMode = .behindWindow
    package var region: PlanRect
    package var shape: EffectShape
    package var mask: BackdropMask
    package var tintRgba: Float4 = (0, 0, 0, 0)
    package var tintBlend: Float = 0
    package var alpha: Float = 1
    package var enabled: Bool = true
    package var passes: UInt8 = 3
    package var offset: Float = 3
    package var saturation: Float = 1.5
    package var noise: Float = 0.02
    package var solidFallbackRgba: Float4 = (0, 0, 0, 0)
    package var foregroundVariant: ForegroundVibrancyVariant = .light

    package init(
        clearBlurSigma: Float? = nil,
        layerId: UInt64, zBand: Int32 = 0, groupId: UInt64,
        blendingMode: BackdropBlendingMode = .behindWindow, region: PlanRect, shape: EffectShape,
        mask: BackdropMask, tintRgba: Float4 = (0, 0, 0, 0), tintBlend: Float = 0, alpha: Float = 1,
        enabled: Bool = true, passes: UInt8 = 3, offset: Float = 3, saturation: Float = 1.5,
        noise: Float = 0.02, solidFallbackRgba: Float4 = (0, 0, 0, 0),
        foregroundVariant: ForegroundVibrancyVariant = .light
    ) {
        self.layerId = layerId
        self.zBand = zBand
        self.groupId = groupId
        self.blendingMode = blendingMode
        self.clearBlurSigma = clearBlurSigma
        self.region = region
        self.shape = shape
        self.mask = mask
        self.tintRgba = tintRgba
        self.tintBlend = tintBlend
        self.alpha = alpha
        self.enabled = enabled
        self.passes = passes
        self.offset = offset
        self.saturation = saturation
        self.noise = noise
        self.solidFallbackRgba = solidFallbackRgba
        self.foregroundVariant = foregroundVariant
    }
}

// MARK: - Frame metadata + plan identity

/// Output + target metadata for one frame. Mirrors `FrameInfo`, plus the plan
/// identity the FramePlan superset carries.
package struct FrameInfo {
    package var outputId: UInt64 = 0
    package var width: UInt32 = 0
    package var height: UInt32 = 0
    package var scale: Float = 1
    package var frameSerial: UInt64 = 0
    package var fullDamage: Bool = false
    package var damageBounds: PlanRect?
    /// FramePlan identity: a per-construction serial + the output-scale
    /// generation (changes when pixel size / scale changes).
    package var planSerial: UInt64 = 0
    package var scaleGeneration: UInt64 = 0

    package init(
        outputId: UInt64 = 0, width: UInt32 = 0, height: UInt32 = 0, scale: Float = 1,
        frameSerial: UInt64 = 0, fullDamage: Bool = false, damageBounds: PlanRect? = nil,
        planSerial: UInt64 = 0, scaleGeneration: UInt64 = 0
    ) {
        self.outputId = outputId
        self.width = width
        self.height = height
        self.scale = scale
        self.frameSerial = frameSerial
        self.fullDamage = fullDamage
        self.damageBounds = damageBounds
        self.planSerial = planSerial
        self.scaleGeneration = scaleGeneration
    }
}

/// The direct-scanout candidate for this frame: the root surface eligible to
/// scan out the primary plane, or a disqualification. Mirrors the scanout slot
/// `ScanoutBlockReason` code (0 = eligible).
struct DirectScanoutPlan {
    var candidateLayerId: UInt64
    var eligible: Bool
    var disqualificationReason: UInt32 = 0
}

/// Aggregate counters describing the emitted plan. Diagnostic only.
struct PlanCounters: Equatable {
    var textureQuads: UInt64 = 0
    var fillQuads: UInt64 = 0
    var shadowQuads: UInt64 = 0
    var backdropDraws: UInt64 = 0
    var damageRects: UInt64 = 0
}

/// A context can be hosted more than once on the same output. Compare
/// each appearance in traversal order, including added or removed views.
package struct LayerAppearance: Hashable {
    package let layer: UInt64
    package var index: Int = 0
}

package struct LayerFrameSnapshot: Equatable {
    package var rect: PhysicalRect
    package var visualSignature: UInt64
    package var compositeSignature: UInt64 = 0
    /// Per-frame structural and content invalidation are excluded from
    /// equality. Each damages the frame that carries it once, without making
    /// the following frame look changed merely because RetainedTreeStore
    /// cleared its flags.
    package var structural: Bool
    package var contentDamaged: Bool = false
    /// Output-physical projection of a safe layer-local paint invalidation.
    package var localizedContentDamage: PhysicalRect? = nil

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rect == rhs.rect
            && lhs.visualSignature == rhs.visualSignature
            && lhs.compositeSignature == rhs.compositeSignature
    }
}

package struct FramePaintRequest {
    package var layerID: UInt64
    package var reference: PlanTextureReference
    package var localDamage: RenderRect?
}

/// Ordered, deduplicated resource dependencies for the final operation stream.
///
/// The private sets are construction-only indexes. Consumers use the arrays so
/// acquire waits and resource resolution follow deterministic presentation
/// order without rebuilding sets from `FramePlan.ops`.
package struct FrameResourceSummary {
    package private(set) var clientSurfaceIDs: [UInt64] = []
    package private(set) var textureReferences: [PlanTextureReference] = []
    package private(set) var paintRequests: [FramePaintRequest] = []
    package private(set) var shadowMaterials: [ShadowMaterial] = []
    package private(set) var backdropBlurRegions: [PlanRect] = []

    private var clientSurfaceSet: Set<UInt64> = []
    private var textureReferenceSet: Set<PlanTextureReference> = []
    private var paintReferenceSet: Set<PlanTextureReference> = []
    private var shadowLayerSet: Set<UInt64> = []

    mutating func reset() {
        clientSurfaceIDs.removeAll(keepingCapacity: true)
        textureReferences.removeAll(keepingCapacity: true)
        paintRequests.removeAll(keepingCapacity: true)
        shadowMaterials.removeAll(keepingCapacity: true)
        backdropBlurRegions.removeAll(keepingCapacity: true)
        clientSurfaceSet.removeAll(keepingCapacity: true)
        textureReferenceSet.removeAll(keepingCapacity: true)
        paintReferenceSet.removeAll(keepingCapacity: true)
        shadowLayerSet.removeAll(keepingCapacity: true)
    }

    mutating func record(_ op: PlanOp) {
        switch op {
        case .textureQuad(let quad):
            guard let handle = quad.texture else { return }
            let reference = PlanTextureReference(role: quad.role, handle: handle)
            if textureReferenceSet.insert(reference).inserted {
                textureReferences.append(reference)
            }
            if quad.role == .content,
                clientSurfaceSet.insert(handle.raw).inserted
            {
                clientSurfaceIDs.append(handle.raw)
            }
            if quad.role == .paint,
                paintReferenceSet.insert(reference).inserted
            {
                paintRequests.append(
                    FramePaintRequest(
                        layerID: quad.layerId,
                        reference: reference,
                        localDamage: quad.localPaintDamage))
            }
        case .shadowQuad(let quad):
            if let handle = quad.texture {
                let reference = PlanTextureReference(
                    role: .shadow,
                    handle: handle)
                if textureReferenceSet.insert(reference).inserted {
                    textureReferences.append(reference)
                }
            }
            if let material = quad.material,
                shadowLayerSet.insert(material.layerId).inserted
            {
                shadowMaterials.append(material)
            }
        case .backdrop(let spec):
            backdropBlurRegions.append(spec.sampleRegion)
        case .fillQuad, .visualStyle:
            break
        }
    }
}

// MARK: - The plan

/// One reusable per-output frame plan. Mirrors `CompositionPlan` and extends it
/// with scanout candidate, frame callbacks, counters, and identity. Variable
/// collections retain capacity across `reset` for steady-state reuse.
package final class FramePlan {
    package private(set) var frame = FrameInfo()
    package private(set) var ops: [PlanOp] = []
    private(set) var damageRects: [PlanRect] = []
    private(set) var sourceDamageRects: [PlanRect] = []
    package private(set) var layerSnapshots: [LayerAppearance: LayerFrameSnapshot] = [:]
    private var appearances: [UInt64: Int] = [:]
    package private(set) var resourceSummary = FrameResourceSummary()
    package private(set) var contributions: [FrameContribution] = []
    package private(set) var resourceSummaryConstructionNs: UInt64 = 0

    // FramePlan superset.
    var directScanout: DirectScanoutPlan?
    private(set) var frameCallbacks: [UInt64] = []
    var counters = PlanCounters()
    /// Whether an emitted color lies beyond sRGB.
    package private(set) var needsExtendedRange = false

    /// Reset for a new frame, retaining all storage capacity. Mirrors `reset`.
    func reset(_ frame: FrameInfo) {
        ops.removeAll(keepingCapacity: true)
        damageRects.removeAll(keepingCapacity: true)
        sourceDamageRects.removeAll(keepingCapacity: true)
        layerSnapshots.removeAll(keepingCapacity: true)
        appearances.removeAll(keepingCapacity: true)
        contributions.removeAll(keepingCapacity: true)
        resourceSummary.reset()
        resourceSummaryConstructionNs = 0
        frameCallbacks.removeAll(keepingCapacity: true)
        directScanout = nil
        counters = PlanCounters()
        needsExtendedRange = false
        self.frame = frame
    }

    /// Record that the frame emits a color beyond sRGB.
    func noteExtendedRange() {
        needsExtendedRange = true
    }

    /// A transient target has no previous pixels, even if the same
    /// revision was submitted to the preceding target.
    package func prepareDamage(
        previous: [LayerAppearance: LayerFrameSnapshot]?, preservesContents: Bool,
        cursorDamage: [FrameCopyRegion] = []
    ) -> FrameDamage {
        let damage = FrameDamage.plan(
            plan: self, previous: previous, forceFull: frame.fullDamage || !preservesContents,
            width: frame.width, height: frame.height, cursorDamage: cursorDamage)
        frame.fullDamage = damage.full
        frame.damageBounds = damage.bounds.map(planRectFromDamageRect)
        for rect in damage.rects { appendDamageRect(planRectFromDamageRect(rect)) }
        return damage
    }

    func appendDamageRect(_ rect: PlanRect) {
        if rect.w <= 0 || rect.h <= 0 { return }
        damageRects.append(rect)
        counters.damageRects += 1
    }

    func appendSourceDamageRect(_ rect: PlanRect) {
        if rect.w <= 0 || rect.h <= 0 { return }
        sourceDamageRects.append(rect)
    }

    func recordLayerSnapshot(_ layerID: UInt64, _ snapshot: LayerFrameSnapshot) {
        let appearance = LayerAppearance(layer: layerID, index: appearances[layerID, default: 0])
        appearances[layerID] = appearance.index + 1
        layerSnapshots[appearance] = snapshot
    }

    /// Remove draws that fall wholly outside the output or whose complete pixel
    /// footprint is hidden by opaque draws above them, so the plan's resources
    /// name only what the frame shows. Coverage uses inward-rounded opaque
    /// rectangles and outward-rounded candidate rectangles, so fractional
    /// geometry never causes false culling.
    func cullOccludedOps(sampleTime: (() -> UInt64)? = nil) {
        var opaque = Region()
        var backdropInputs = Region()
        let output = Region(
            RegionRect(
                x: 0, y: 0, width: Int32(clamping: frame.width),
                height: Int32(clamping: frame.height)))
        contributions.removeAll(keepingCapacity: true)
        var kept: [PlanOp] = []
        kept.reserveCapacity(ops.count)
        let frameWidth = Int64(frame.width)
        let frameHeight = Int64(frame.height)
        for op in ops.reversed() {
            let bounds = Self.bounds(of: op).flatMap(Self.outwardRect)
            if let bounds, frameWidth > 0, frameHeight > 0,
                Int64(bounds.x) >= frameWidth || Int64(bounds.y) >= frameHeight
                    || Int64(bounds.x) + Int64(bounds.width) <= 0
                    || Int64(bounds.y) + Int64(bounds.height) <= 0
            {
                continue
            }
            if let bounds {
                let footprint =
                    output.isEmpty ? Region(bounds) : Region(bounds).intersection(output)
                let readsBackdrop =
                    !backdropInputs.isEmpty
                    && !footprint.intersection(backdropInputs).isEmpty
                if !readsBackdrop && opaque.contains(bounds) { continue }
                if case .textureQuad(let quad) = op, quad.role == .content,
                    let handle = quad.texture, handle.isValid
                {
                    let src = quad.src
                    let dst = quad.dst
                    contributions.append(
                        FrameContribution(
                            clientSurfaceID: handle.raw, layerID: quad.layerId,
                            source: src.w > 0 && src.h > 0
                                ? RenderRect(x: src.x, y: src.y, w: src.w, h: src.h) : nil,
                            destination: RenderRect(x: dst.x, y: dst.y, w: dst.w, h: dst.h),
                            visible: footprint.subtracting(opaque), backdropInput: readsBackdrop,
                            path: .sampled))
                }
                if case .backdrop(let effect) = op, effect.enabled {
                    // A live prefix is sampled before later opaque draws.
                    // Preserve all potential taps until an earlier opaque
                    // draw proves they cannot reach this filter.
                    if let taps = Self.outwardRect(effect.sampleRegion) {
                        backdropInputs.formUnion(Region(taps))
                    }
                }
            }
            kept.append(op)
            if let rect = Self.opaqueRect(of: op).flatMap(Self.inwardRect) {
                opaque.formUnion(rect)
                if !backdropInputs.isEmpty { backdropInputs.subtract(rect) }
            }
        }
        contributions.reverse()
        ops = kept.reversed()
        counters.textureQuads = 0
        counters.fillQuads = 0
        counters.shadowQuads = 0
        counters.backdropDraws = 0
        resourceSummary.reset()
        let summaryStart = sampleTime?()
        for op in ops {
            resourceSummary.record(op)
            switch op {
            case .textureQuad: counters.textureQuads += 1
            case .fillQuad: counters.fillQuads += 1
            case .visualStyle: counters.fillQuads += 1
            case .shadowQuad: counters.shadowQuads += 1
            case .backdrop: counters.backdropDraws += 1
            }
        }
        if let summaryStart, let sampleTime {
            resourceSummaryConstructionNs = sampleTime() - summaryStart
        }
    }

    private static func bounds(of op: PlanOp) -> PlanRect? {
        switch op {
        case .textureQuad(let quad): return quad.dst
        case .fillQuad(let quad): return quad.dst
        case .visualStyle(let quad): return quad.dst
        case .shadowQuad(let quad): return quad.dst
        case .backdrop(let spec): return spec.region
        }
    }

    private static func opaqueRect(of op: PlanOp) -> PlanRect? {
        switch op {
        case .textureQuad(let quad): return quad.opaqueRect
        case .fillQuad(let quad):
            return quad.color.3 >= 0.999 && quad.blendMode == .src && quad.maskRRect == nil
                ? quad.dst : nil
        case .visualStyle(let quad):
            let square =
                quad.cornerRadii.0 == 0 && quad.cornerRadii.1 == 0
                && quad.cornerRadii.2 == 0 && quad.cornerRadii.3 == 0
            return quad.alpha >= 0.999 && quad.backgroundColor.3 >= 0.999 && square
                ? quad.dst : nil
        case .shadowQuad, .backdrop: return nil
        }
    }

    private static func outwardRect(_ rect: PlanRect) -> RegionRect? {
        let x0 = rect.x.rounded(.down)
        let y0 = rect.y.rounded(.down)
        let x1 = (rect.x + rect.w).rounded(.up)
        let y1 = (rect.y + rect.h).rounded(.up)
        return integerRect(x0: x0, y0: y0, x1: x1, y1: y1)
    }

    private static func inwardRect(_ rect: PlanRect) -> RegionRect? {
        let x0 = rect.x.rounded(.up)
        let y0 = rect.y.rounded(.up)
        let x1 = (rect.x + rect.w).rounded(.down)
        let y1 = (rect.y + rect.h).rounded(.down)
        return integerRect(x0: x0, y0: y0, x1: x1, y1: y1)
    }

    private static func integerRect(x0: Float, y0: Float, x1: Float, y1: Float) -> RegionRect? {
        let dx0 = Double(x0)
        let dy0 = Double(y0)
        let dx1 = Double(x1)
        let dy1 = Double(y1)
        let width = dx1 - dx0
        let height = dy1 - dy0
        guard dx0.isFinite, dy0.isFinite, dx1.isFinite, dy1.isFinite,
            width > 0, height > 0,
            dx0 >= Double(Int32.min), dy0 >= Double(Int32.min),
            dx1 <= Double(Int32.max), dy1 <= Double(Int32.max),
            width <= Double(Int32.max), height <= Double(Int32.max)
        else { return nil }
        return RegionRect(
            x: Int32(dx0), y: Int32(dy0),
            width: Int32(width), height: Int32(height))
    }

    func appendTextureQuad(_ quad: TextureQuad) {
        let op = PlanOp.textureQuad(quad)
        ops.append(op)
        resourceSummary.record(op)
        counters.textureQuads += 1
    }

    func appendFillQuad(_ quad: FillQuad) {
        ops.append(.fillQuad(quad))
        counters.fillQuads += 1
    }

    func appendVisualStyle(_ quad: VisualStyleQuad) {
        ops.append(.visualStyle(quad))
        counters.fillQuads += 1
    }

    func appendShadowQuad(_ quad: ShadowQuad) {
        let op = PlanOp.shadowQuad(quad)
        ops.append(op)
        resourceSummary.record(op)
        counters.shadowQuads += 1
    }

    /// Append a backdrop at its exact scene position. Backdrops are ordered
    /// commands, never a side list executed after unrelated foreground content.
    func appendBackdropExecSpec(_ draw: ExecSpec) {
        let op = PlanOp.backdrop(draw)
        ops.append(op)
        resourceSummary.record(op)
        counters.backdropDraws += 1
    }

    func backdropDrawCount() -> Int {
        Int(counters.backdropDraws)
    }

    func appendFrameCallback(_ surfaceId: UInt64) {
        frameCallbacks.append(surfaceId)
    }

}
