//
// One native execution plan per output: ordered draw/clip/backdrop/external
// commands, immutable resource handles + sampling descriptors, damage
// rectangles, the direct-scanout candidate, requested frame callbacks,
// diagnostic counters, and plan identity. Variable collections reuse capacity
// across frames (`reset` keeps storage).

// MARK: - Resource handles + descriptors

/// Opaque renderer texture handle. Mirrors `composition_plan.PlanTextureHandle`
/// (`enum(u64)`, `invalid = 0`).
package import BitmeadowGraphics

package struct PlanTextureHandle: Equatable, Hashable, Sendable {
    package var raw: UInt64 = 0
    static let invalid = PlanTextureHandle(raw: 0)
    package var isValid: Bool { raw != 0 }
    static func fromRaw(_ value: UInt64) -> PlanTextureHandle { PlanTextureHandle(raw: value) }

    package init(raw: UInt64 = 0) {
        self.raw = raw
    }
}

/// Which sampler/pipeline a textured draw uses. Mirrors `TextureQuadRole`.
package enum TextureQuadRole: Hashable, Sendable {
    case content
    case paint
    case snapshot
    case remoteHost
    case fill
    case shell
    case unknown
}

/// Complete identity of a texture reference in a frame plan. Numeric handles
/// are allocated independently by paint, client-surface, and snapshot owners;
/// the role is therefore part of the identity rather than draw-only metadata.
package struct PlanTextureReference: Equatable, Hashable, Sendable {
    package var role: TextureQuadRole
    package var handle: PlanTextureHandle

    package init(role: TextureQuadRole, handle: PlanTextureHandle) {
        self.role = role
        self.handle = handle
    }
}

/// Composite blend. Mirrors `BlendMode`.
package enum BlendMode: Sendable {
    case srcOver
    case src
}

/// Per-corner rounded mask in target-physical pixels. Mirrors `RRectMask`.
package struct RRectMask: Equatable, Sendable {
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
package enum ForegroundVibrancyVariant: UInt8, Sendable {
    case light = 0
    case dark = 1
}

/// Reference from a content draw to an upstream backdrop group. Mirrors
/// `ForegroundVibrancy`.
package struct ForegroundVibrancy: Equatable, Sendable {
    package var backdropGroupId: UInt64
    package var variant: ForegroundVibrancyVariant
}

// MARK: - Draw commands

/// Where a layer's painting differs from its earlier `paintings`: outside
/// `rect`, a layer-local logical rectangle, each has the pixels it needs.
package struct PaintDamage: Equatable, Sendable {
    package let rect: RenderRect
    package let paintings: [PaintContentHandle]

    package init(rect: RenderRect, paintings: [PaintContentHandle]) {
        self.rect = rect
        self.paintings = paintings
    }

    /// Nil when `damage` leaves no pixel of an earlier painting proven.
    init?(_ damage: DamageState) {
        guard let rect = damage.localContentRect, !damage.paintings.isEmpty else { return nil }
        self.init(rect: rect, paintings: damage.paintings)
    }
}

/// A textured draw. Mirrors `TextureQuad`.
package struct TextureQuad: Equatable, Sendable {
    package var layerId: UInt64 = 0
    package var zBand: Int32 = 0
    package var role: TextureQuadRole = .unknown
    package var texture: PlanTextureHandle?
    package var dst: PlanRect
    /// When a clip reveals only part of an unsampled paint backing, dst
    /// remains the visible footprint for occlusion and damage.
    package var unclippedPaintDestination: PlanRect?
    /// The painted layer's own width in points. Ink that the layer places
    /// by an anchor aligns within it, and the whole pixels of the
    /// destination no longer hold it.
    package var paintWidth: Float = 0
    /// In the texture's own pixels, whichever way up they are. Nil for all of
    /// the texture, whose size the plan does not know.
    package var src: PlanRect?
    /// What the client did to the picture `src` holds; drawing undoes it.
    package var transform = BufferTransform.none
    package var alpha: Float
    package var blendMode: BlendMode = .srcOver
    package var maskRRect: RRectMask?
    package var opaqueRect: PlanRect?
    package var foregroundVibrancy: ForegroundVibrancy?

    package init(
        layerId: UInt64 = 0, zBand: Int32 = 0, role: TextureQuadRole = .unknown,
        texture: PlanTextureHandle? = nil, dst: PlanRect,
        unclippedPaintDestination: PlanRect? = nil, paintWidth: Float = 0, src: PlanRect?,
        transform: BufferTransform = .none, alpha: Float,
        blendMode: BlendMode = .srcOver, maskRRect: RRectMask? = nil, opaqueRect: PlanRect? = nil,
        foregroundVibrancy: ForegroundVibrancy? = nil
    ) {
        self.layerId = layerId
        self.zBand = zBand
        self.role = role
        self.texture = texture
        self.dst = dst
        self.unclippedPaintDestination = unclippedPaintDestination
        self.paintWidth = paintWidth
        self.src = src
        self.transform = transform
        self.alpha = alpha
        self.blendMode = blendMode
        self.maskRRect = maskRRect
        self.opaqueRect = opaqueRect
        self.foregroundVibrancy = foregroundVibrancy
    }
}

/// A solid fill. Mirrors `FillQuad`.
package struct FillQuad: Sendable {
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
package struct VisualStyleQuad: Sendable {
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

/// A rounded rectangle blurred by a Gaussian. Each pixel's coverage follows
/// from the shape alone and is worked out where it is drawn, so no image of a
/// shadow is ever made, kept or resized.
package struct ShadowQuad: Sendable {
    /// The shape that casts it, in target pixels.
    package var shape: PlanRect
    /// In the layer's own pixels, from the top left clockwise.
    package var cornerRadii: Float4
    /// The Gaussian's deviation, in the layer's own pixels. Positive.
    package var blurSigma: Float
    /// Target pixels to one of the layer's, which its transform can stretch
    /// along one axis more than along the other.
    package var scale: SIMD2<Float>
    package var color: Float4
    package var alpha: Float

    package init(
        shape: PlanRect, cornerRadii: Float4 = (0, 0, 0, 0), blurSigma: Float,
        scale: SIMD2<Float> = SIMD2(1, 1), color: Float4, alpha: Float = 1
    ) {
        self.shape = shape
        self.cornerRadii = cornerRadii
        self.blurSigma = blurSigma
        self.scale = scale
        self.color = color
        self.alpha = alpha
    }
}

extension ShadowQuad {
    /// All it draws. A Gaussian past three deviations is less than half of
    /// what eight bits resolve.
    package var dst: PlanRect {
        let reach = 3 * blurSigma * scale
        return PlanRect(
            x: shape.x - reach.x, y: shape.y - reach.y, w: shape.w + 2 * reach.x,
            h: shape.h + 2 * reach.y)
    }

    /// The deviation in target pixels. A pixel shows the average over its own
    /// square, which blurs by as much as a Gaussian whose variance is a twelfth.
    package var deviation: SIMD2<Float> {
        let sigma = blurSigma * scale
        return (sigma * sigma + 1 / 12).squareRoot()
    }

    /// The whole pixels that have one color, because every edge of the shape
    /// is beyond the blur's reach. Nil when there are too few of them to draw
    /// apart from the rest.
    package var flatMiddle: RegionRect? {
        // Four deviations, since a step here would show within the shape.
        let radius = max(cornerRadii.0, cornerRadii.1, cornerRadii.2, cornerRadii.3)
        let inset = 4 * deviation + radius * scale
        guard shape.w > 2 * inset.x, shape.h > 2 * inset.y,
            let pixels = RegionRect(
                x0: (shape.x + inset.x).rounded(.up), y0: (shape.y + inset.y).rounded(.up),
                x1: (shape.x + shape.w - inset.x).rounded(.down),
                y1: (shape.y + shape.h - inset.y).rounded(.down)),
            Int64(pixels.width) * Int64(pixels.height) >= 256 * 256
        else { return nil }
        return pixels
    }
}

/// One ordered visual operation. Mirrors `Op`.
/// Shared by the walk, repair and encoder. Keep these payloads free of
/// references so copying a command never has to manage a resource lifetime.
package enum PlanOp: Sendable {
    case textureQuad(TextureQuad)
    case fillQuad(FillQuad)
    case visualStyle(VisualStyleQuad)
    case shadowQuad(ShadowQuad)
    case backdrop(ExecSpec)
}

// MARK: - Ordered backdrop commands

/// A fully resolved backdrop execution spec. Mirrors `ExecSpec`.
package struct ExecSpec: Sendable {
    /// The sigma of a clear blur, in target pixels; nil for a material.
    package var clearBlurSigma: Float?
    package var layerId: UInt64
    package var zBand: Int32 = 0
    package var groupId: UInt64
    /// Whether a material samples what lies behind the window it is part of, or
    /// all that is drawn before it. One in no window, and a clear blur, always
    /// do the latter.
    package var blendingMode: BackdropBlendingMode = .behindWindow
    package var region: PlanRect
    package var shape: EffectShape
    package var mask: BackdropMask
    package var tintRgba: Float4 = (0, 0, 0, 0)
    package var tintBlend: Float = 0
    package var alpha: Float = 1
    package var enabled: Bool = true
    /// How the material blurs, in target pixels. A clear blur uses
    /// `clearBlurSigma` instead.
    package var blur: DualKawase
    package var saturation: Float = 1.5
    package var noise: Float = 0.02
    package var solidFallbackRgba: Float4 = (0, 0, 0, 0)
    package var foregroundVariant: ForegroundVibrancyVariant = .light

    /// How a material blurs where a pixel shows a point, unless its target says
    /// otherwise: the one place that sets the strength. A level about doubles
    /// how far it blurs, and the offset tunes that in between. `scaled(by:)`
    /// has it blur equally at every scale, and every renderer takes the result
    /// as data.
    package static let materialBlur = DualKawase(levels: 3, offset: 3)

    package init(
        clearBlurSigma: Float? = nil,
        layerId: UInt64, zBand: Int32 = 0, groupId: UInt64,
        blendingMode: BackdropBlendingMode = .behindWindow, region: PlanRect, shape: EffectShape,
        mask: BackdropMask, tintRgba: Float4 = (0, 0, 0, 0), tintBlend: Float = 0, alpha: Float = 1,
        enabled: Bool = true, blur: DualKawase = ExecSpec.materialBlur,
        saturation: Float = 1.5, noise: Float = 0.02, solidFallbackRgba: Float4 = (0, 0, 0, 0),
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
        self.blur = blur
        self.saturation = saturation
        self.noise = noise
        self.solidFallbackRgba = solidFallbackRgba
        self.foregroundVariant = foregroundVariant
    }
}

// MARK: - Frame metadata

/// Output and target metadata for one frame.
package struct FrameInfo: Sendable {
    package var outputId: UInt64 = 0
    package var width: UInt32 = 0
    package var height: UInt32 = 0
    package var scale: Float = 1
    package var frameSerial: UInt64 = 0
    package var fullDamage: Bool = false

    package init(
        outputId: UInt64 = 0, width: UInt32 = 0, height: UInt32 = 0, scale: Float = 1,
        frameSerial: UInt64 = 0, fullDamage: Bool = false
    ) {
        self.outputId = outputId
        self.width = width
        self.height = height
        self.scale = scale
        self.frameSerial = frameSerial
        self.fullDamage = fullDamage
    }

    func excludes(_ area: RegionRect) -> Bool {
        width > 0 && height > 0
            && (Int64(area.x) >= Int64(width) || Int64(area.y) >= Int64(height)
                || Int64(area.x) + Int64(area.width) <= 0
                || Int64(area.y) + Int64(area.height) <= 0)
    }
}

/// Counts of the commands kept. In a retained plan each texture names
/// one layer with a painting, even when several use the same painting.
struct PlanCounters: Equatable, Sendable {
    var textureQuads: UInt64 = 0
    var fillQuads: UInt64 = 0
    var shadowQuads: UInt64 = 0
    var backdropDraws: UInt64 = 0
}

/// A context can be hosted more than once on the same output. Compare
/// each appearance in traversal order, including added or removed views.
package struct LayerAppearance: Hashable, Sendable {
    package let layer: UInt64
    package var index: Int

    package init(layer: UInt64, index: Int = 0) {
        self.layer = layer
        self.index = index
    }
}

/// What one appearance of a layer drew: the record a later frame compares its
/// own against to learn what changed.
package struct DrawnAppearance: Equatable, Sendable {
    /// The pixels its operations can reach.
    package var coverage: RegionRect
    /// Its operations, exactly as lowered for the target. Where a parent put
    /// the layer, and how it was clipped, is part of them.
    package var drawing: UInt64
    /// Its operations but for which paint they draw.
    package var composition: UInt64
    /// Its place among the frame's appearances.
    package var order: Int
    /// The root of the window it is part of.
    package var window: LayerAppearance?
    /// What its content changed since the target last showed it. This belongs
    /// to the frame that carries it, so it is no part of equality: the frame
    /// after, which carries none, is not a change.
    package var content = ContentChange.none
    /// The pixels its content can reach, without its shadow; nil when it has
    /// none.
    package var contentArea: RegionRect?

    package enum ContentChange: Sendable, Equatable {
        case none
        /// Within these rectangles of the target.
        case within([RegionRect])
        case all
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.coverage == rhs.coverage && lhs.drawing == rhs.drawing
            && lhs.composition == rhs.composition && lhs.order == rhs.order
            && lhs.window == rhs.window
    }
}

package struct FramePaintRequest: Sendable {
    package var layerID: UInt64
    package var reference: PlanTextureReference
    package var localDamage: PaintDamage?
    /// The part of the painting the output shows, as fractions of its size;
    /// nil for all of it.
    package var shown: PlanRect?
    /// The most whole pixels a quad shows the painting over; nil where each
    /// lies between pixels.
    package var extent: PixelSize?
    /// The decoded images the painting's commands draw. Only a composition
    /// given the painting knows them.
    package var images: [UInt64] = []
    /// The immutable layout of a single text command, only when every
    /// appearance admits the same pixel-for-pixel sampling.
    package var glyphLayout: UInt64?
    /// Where each cell places the painting's ink; nil where it fills them.
    package var anchor: PlacedAnchor?
    package var requiresRecording = false

    /// What operations sample of it.
    package var content: FrameComposition.Content { .texture(reference) }

    /// What drawing it samples in turn.
    package var samples: [FrameComposition.Content] {
        images.map(FrameComposition.Content.image)
    }
}

extension TextureQuad {
    var allowsGlyphs: Bool {
        alpha == 1 && blendMode == .srcOver && transform == .none && src == nil
            && maskRRect == nil && foregroundVibrancy == nil && opaqueRect == nil
    }

    /// The size of the painting where it lies on whole pixels.
    var paintExtent: PixelSize? {
        guard src == nil, let pixels = mapping.destination.wholePixels else { return nil }
        return PixelSize(width: UInt32(pixels.width), height: UInt32(pixels.height))
    }

    /// The part of its painting that the quad shows on `output`, as fractions
    /// of the painting's size. Nil for all of it, which a quad that names its
    /// own source always takes.
    func shownPainting(on output: RegionRect) -> PlanRect? {
        let whole = mapping.destination
        guard src == nil, whole.w > 0, whole.h > 0 else { return nil }
        let left = max(dst.x, Float(output.x))
        let top = max(dst.y, Float(output.y))
        let right = min(dst.x + dst.w, Float(output.x) + Float(output.width))
        let bottom = min(dst.y + dst.h, Float(output.y) + Float(output.height))
        guard right > left, bottom > top else { return nil }
        return PlanRect(
            x: (left - whole.x) / whole.w, y: (top - whole.y) / whole.h,
            w: (right - left) / whole.w, h: (bottom - top) / whole.h)
    }
}

/// What a backdrop reads: every operation drawn before it, or before its
/// window, and none after, in the pixels its filter samples. Damage,
/// visibility, composition and the storage a copy takes all follow from this
/// one record.
package struct BackdropDependency: Equatable, Sendable {
    /// The backdrop's own place in the operation stream.
    package let operation: Int
    /// The first operation it does not sample. It is its own place unless it
    /// samples what lies behind its window.
    package let source: Int
    package let reads: RegionRect
    /// The filter writes here, and samples a wider halo.
    package let writes: RegionRect
    /// How a material blurs where a pixel is one of the output's; nil for a
    /// clear blur.
    package let blur: DualKawase?
    /// How a clear blur does; nil for a material.
    package let clear: GaussianBlur?
    /// The pixels among those it writes that it replaces. Nothing beneath them
    /// is drawn unless the filter samples it.
    package let replaces: RegionRect?

    package init(
        operation: Int, source: Int? = nil, reads: RegionRect, writes: RegionRect,
        blur: DualKawase? = nil, clear: GaussianBlur? = nil, replaces: RegionRect? = nil
    ) {
        precondition(blur == nil || clear == nil, "two blurs in one")
        self.operation = operation
        self.source = source ?? operation
        self.reads = reads
        self.writes = writes
        self.blur = blur
        self.clear = clear
        self.replaces = replaces
    }

    /// What `spec` takes on `output`, whose first pixel is (0, 0) and past whose
    /// edges its outermost pixels go on. Nil where it changes nothing there.
    /// `source` is the first operation a material does not sample; nil for its
    /// own place. A clear blur samples what it is drawn over.
    package init?(
        _ spec: ExecSpec, at operation: Int, from source: Int? = nil, in output: RegionRect
    ) {
        guard spec.enabled, spec.alpha > 0, spec.region.w > 0, spec.region.h > 0,
            let writes = spec.region.outwardRect?.intersection(output)
        else { return nil }
        precondition(output.x == 0 && output.y == 0, "an output that begins elsewhere")
        guard let sigma = spec.clearBlurSigma else {
            let (width, height) = (output.width, output.height)
            let filtered = spec.blur.filtered(under: writes, width: width, height: height)
            self.init(
                operation: operation, source: source,
                reads: spec.blur.pyramid(filtering: filtered, width: width, height: height).reads,
                writes: writes, blur: spec.blur,
                replaces: spec.replacedArea?.intersection(output))
            return
        }
        guard let clear = GaussianBlur(sigma: Double(sigma)) else { return nil }
        // The steps together read about three deviations around the shape.
        let padding = (3 * sigma).rounded(.up)
        let halo = PlanRect(
            x: spec.region.x - padding, y: spec.region.y - padding,
            w: spec.region.w + 2 * padding, h: spec.region.h + 2 * padding
        ).outwardRect
        guard let reads = halo?.intersection(output) else { return nil }
        self.init(
            operation: operation, reads: reads.union(clear.reads(for: writes, of: output)),
            writes: writes, clear: clear)
    }

    /// The operations whose result it samples.
    package var prefix: Range<Int> { 0..<source }

    /// Whether both filter the same scene alike, so either's samples are the
    /// other's as well.
    func shares(with other: BackdropDependency) -> Bool {
        source == other.source && blur != nil && blur == other.blur
    }
}

/// Ordered, deduplicated resource dependencies for the final operation stream.
///
/// The private sets are construction-only indexes. Consumers use the arrays so
/// acquire waits and resource resolution follow deterministic presentation
/// order without rebuilding sets from `FramePlan.ops`.
package struct FrameResourceSummary: Sendable {
    package private(set) var clientSurfaceIDs: [UInt64] = []
    private var textures: [PlanTextureReference] = []
    private var paints: [FramePaintRequest] = []
    private var retained: PlanOperations?

    /// Only the current frame can reuse a layer's previous paint. Several
    /// layers can show the same paint but have different predecessors.
    /// Keep this history out of the ordered geometry shared across frames.
    var paintDamage: [UInt64: PaintDamage] = [:]

    /// A retained plan already owns the ordered uses. Only a restricted
    /// output or an explicit inspection needs their first-use projection.
    package var textureReferences: [PlanTextureReference] {
        retained == nil ? textures : paintRequests.map(\.reference)
    }
    package var paintRequests: [FramePaintRequest] {
        guard let retained else { return paints }
        var result: [FramePaintRequest] = []
        var seen = Set<PlanTextureHandle>()
        retained.visitPaints { quad, handle in
            guard seen.insert(handle).inserted else { return }
            result.append(
                FramePaintRequest(
                    layerID: quad.layerId, reference: .init(role: .paint, handle: handle),
                    localDamage: paintDamage[quad.layerId]))
        }
        return result
    }
    package var hasOtherTextures: Bool { textures.count != paints.count }
    /// The backdrops that draw, in drawing order, each with what it samples.
    package private(set) var backdrops: [BackdropDependency] = []

    private var clientSurfaceSet: Set<UInt64> = []
    private var textureReferenceSet: Set<PlanTextureReference> = []
    /// The first operation of each window.
    private var windowStarts: [LayerAppearance: Int] = [:]

    mutating func seal(_ operations: PlanOperations) {
        retained = operations
        textures = []
        paints = []
        windowStarts = [:]
        textureReferenceSet = []
    }

    /// Only a filter sampling the entire prefix has an unchanged source
    /// boundary relative to its own operation after a visibility change.
    mutating func rebaseFilters(from old: PlanOperations, to new: PlanOperations) -> Bool {
        for index in backdrops.indices {
            let dependency = backdrops[index]
            let position = dependency.operation
            guard let owner = old.owner(at: position),
                case .backdrop(let spec) = old[position], spec.blendingMode == .withinWindow
            else { return false }
            let offset = position - old.range(of: owner).lowerBound
            backdrops[index] = BackdropDependency(
                operation: new.range(of: owner).lowerBound + offset,
                reads: dependency.reads, writes: dependency.writes,
                blur: dependency.blur, clear: dependency.clear, replaces: dependency.replaces)
        }
        return true
    }

    /// Rebuild first uses after culling. Layer-local damage still belongs
    /// to this frame, even if the first use of a shared painting changed.
    mutating func resetUses() {
        windowStarts.removeAll(keepingCapacity: true)
        clientSurfaceIDs.removeAll(keepingCapacity: true)
        textures.removeAll(keepingCapacity: true)
        paints.removeAll(keepingCapacity: true)
        retained = nil
        backdrops.removeAll(keepingCapacity: true)
        clientSurfaceSet.removeAll(keepingCapacity: true)
        textureReferenceSet.removeAll(keepingCapacity: true)
    }

    /// Whether a material that `window` draws next and blurs by `blur` can
    /// sample what lies behind the window. All that do share one filter, taken
    /// before the window draws. So one cannot when another material that the
    /// window drew by now filtered something else.
    func canSample(behind window: LayerAppearance, by blur: DualKawase) -> Bool {
        guard let start = windowStarts[window] else { return true }
        return backdrops.reversed().prefix { $0.operation >= start }
            .allSatisfy { $0.blur == nil || $0.source == start && $0.blur == blur }
    }

    /// Record what `op`, the operation at `index` of the stream, reads. It is
    /// drawn by a layer of `window`. `output` holds all the pixels there are.
    mutating func record(
        _ op: PlanOp, at index: Int, of window: LayerAppearance?, in output: RegionRect
    ) {
        if let window, windowStarts[window] == nil { windowStarts[window] = index }
        switch op {
        case .textureQuad(let quad):
            guard let handle = quad.texture else { return }
            let reference = PlanTextureReference(role: quad.role, handle: handle)
            guard textureReferenceSet.insert(reference).inserted else { return }
            textures.append(reference)
            if quad.role == .content,
                clientSurfaceSet.insert(handle.raw).inserted
            {
                clientSurfaceIDs.append(handle.raw)
            }
            if quad.role == .paint {
                paints.append(
                    FramePaintRequest(
                        layerID: quad.layerId,
                        reference: reference,
                        localDamage: paintDamage[quad.layerId]))
            }
        case .backdrop(let spec):
            let source =
                spec.blendingMode == .behindWindow ? window.flatMap { windowStarts[$0] } : nil
            if let dependency = BackdropDependency(spec, at: index, from: source, in: output) {
                backdrops.append(dependency)
            }
        case .fillQuad, .visualStyle, .shadowQuad:
            break
        }
    }
}

// MARK: - The plan

/// What one output's frame draws. A walk builds it, and a finished plan is a
/// value: no later work on the scene or another frame changes it.
package struct FramePlan: Sendable {
    /// Work to produce this version. The operation count describes the
    /// whole display list even when preparation touched only part of it.
    package struct Work: Equatable, Sendable {
        package init() {}
        package internal(set) var reused = false
        package internal(set) var visited = 0
        package internal(set) var lowered = 0
        package internal(set) var coverageChecks = 0
        var occluded = false
        package internal(set) var copied = 0
        package internal(set) var rebound = 0
    }
    package internal(set) var work = Work()
    package internal(set) var frame = FrameInfo()
    package internal(set) var ops = PlanOperations()
    var ancestors = 0
    /// Who drew each operation, as an index into `appearances`; nil for one
    /// appended for no layer.
    var owners: [Int?] = []
    private func owner(at index: Int) -> Int? {
        retained == nil ? owners[index] : ops.owner(at: index)
    }
    var appearances:
        [(
            id: LayerAppearance, window: LayerAppearance?, content: DrawnAppearance.ContentChange
        )] = []
    /// During the walk this gives the preceding occurrence of a repeated
    /// layer. With unique layers it is already the retained placement index.
    private(set) var lastAppearance: [UInt64: Int] = [:]
    /// The root of the window that appearances begun next are part of.
    private(set) var window: LayerAppearance?
    /// Only plans without retained order need a dictionary of drawings.
    private var base: [LayerAppearance: DrawnAppearance] = [:]
    var retained: RetainedPlan?
    /// Flatten only for an independent comparison or a cold reconstruction.
    package var drawn: [LayerAppearance: DrawnAppearance] {
        guard retained != nil else { return base }
        var all: [LayerAppearance: DrawnAppearance] = [:]
        for owner in appearances.indices { all[appearances[owner].id] = drawing(at: owner) }
        return all
    }
    func drawing(_ id: LayerAppearance) -> DrawnAppearance? {
        guard let retained else { return base[id] }
        guard id.index == 0, let owner = retained.positions[id.layer] else { return nil }
        return drawing(at: owner)
    }
    func drawing(at owner: Int) -> DrawnAppearance? {
        guard let retained, var value = retained[owner] else { return nil }
        guard retained.predecessor != nil else { return value }
        let id = appearances[owner].id
        if value.contentArea != nil {
            value.drawing = value.composition ^ DrawingHasher.paintKey(ops.paint(id.layer).raw)
        }
        // The previous frame's content damage was consumed on acceptance.
        if !retained.changed.contains(owner) {
            value.content = retained.rebound.contains(owner) ? .all : .none
        }
        return value
    }
    package internal(set) var resourceSummary = FrameResourceSummary()
    /// An image can appear in several draws, each with its own path to
    /// the display. Keep the operation alongside its visible contribution.
    package struct ClientDraw: Sendable, Equatable {
        package fileprivate(set) var operation: Int
        package let view: FrameContribution
    }
    package private(set) var clientDraws: [ClientDraw] = []
    package internal(set) var resourceSummaryConstructionNs: UInt64 = 0

    /// The longest stationary bottom stack. Stop at the first operation
    /// whose pixels depend on anything outside this key. A backdrop is part of
    /// it with all that it samples. One above the split reads the restored
    /// prefix, which then holds nothing that it does not sample: where the
    /// glass of a window is above, so is all of the window.
    package func stationaryPrefix(
        since previous: [LayerAppearance: DrawnAppearance]
    ) -> FrameComposition.Prefix? {
        stationaryPrefix(limit: ops.count) { previous[$0] }
    }

    func stationaryPrefix(limit: Int, previous: (LayerAppearance) -> DrawnAppearance?)
        -> FrameComposition.Prefix?
    {
        /// Whether the operation at `index` draws what it did, from content
        /// that the key names.
        func isStationary(_ index: Int) -> Bool {
            guard let owner = owner(at: index), case let id = appearances[owner].id,
                let layer = drawing(id), layer == previous(id), layer.content == .none
            else { return false }
            // The material that vibrancy refers to is drawn before it, so it is
            // part of the stack as well.
            guard case .textureQuad(let quad) = ops[index] else { return true }
            return (quad.role == .content || quad.role == .paint) && quad.texture?.isValid == true
        }
        guard let end = ops.indices.prefix(limit).first(where: { !isStationary($0) })
        else { return nil }
        return stationaryPrefix(endingAt: end)
    }

    func stationaryPrefix(endingAt end: Int) -> FrameComposition.Prefix {
        var prefix = FrameComposition.Prefix()
        prefix.end = end
        // From the last on, since what one leaves out can be another.
        for backdrop in resourceSummary.backdrops.reversed() where backdrop.operation >= prefix.end
        {
            prefix.end = min(prefix.end, backdrop.source)
        }
        prefix.backdrops = resourceSummary.backdrops.filter { $0.operation < prefix.end }
        var last: Int?
        for index in 0..<prefix.end {
            if case .textureQuad(let quad) = ops[index], let handle = quad.texture {
                if quad.role == .paint {
                    // How a layer draws leaves out which painting it draws.
                    prefix.paintings.append(PaintContentHandle(raw: handle.raw))
                } else {
                    prefix.clients.insert(handle.raw)
                }
            }
            guard let owner = owner(at: index), owner != last else { continue }
            let id = appearances[owner].id
            prefix.layers.append(id)
            prefix.drawings.append(drawing(id)?.drawing ?? 0)
            last = owner
        }
        return prefix
    }

    var counters = PlanCounters()
    /// Whether an emitted color lies beyond sRGB.
    package private(set) var needsExtendedRange = false

    package init(_ frame: FrameInfo = FrameInfo()) {
        self.frame = frame
    }

    /// The order is now fixed. Release walk-only state before retaining it.
    mutating func seal(bindings: ContentBindings) {
        base = [:]
        lastAppearance = [:]
        work.copied += ops.indexForRepair(owners: owners, appearances: appearances.count)
        ops.bindings = bindings
        resourceSummary.seal(ops)
        owners = []
    }

    /// All the output's pixels.
    var bounds: RegionRect {
        RegionRect(
            x: 0, y: 0, width: Int32(clamping: frame.width), height: Int32(clamping: frame.height))
    }

    /// Record that the frame emits a color beyond sRGB.
    mutating func noteExtendedRange() {
        needsExtendedRange = true
    }

    /// What a target must redraw to show this plan, where it holds the frame
    /// `previous` describes. A target that does not preserve its contents has
    /// no previous pixels, even if the same revision was submitted to the
    /// preceding one.
    /// `kept` is what the target still has of the materials' blurs.
    package func damage(
        since previous: [LayerAppearance: DrawnAppearance]?, preservesContents: Bool,
        kept: FilteredSources = FilteredSources(), cursorDamage: [FrameCopyRegion] = []
    ) -> FrameDamage {
        // A fresh destination needs no materialized appearance dictionary.
        guard preservesContents, !frame.fullDamage, let previous else {
            return FrameDamage.Changes(bounds: bounds).whole
        }
        return FrameDamage.plan(
            drawn: drawn, previous: previous, backdrops: placedBackdrops, kept: kept,
            forceFull: false,
            width: frame.width, height: frame.height, cursorDamage: cursorDamage)
    }

    /// The backdrops that draw, in drawing order as `resourceSummary` has them,
    /// and where each stands among the layers. One of no layer lies above them
    /// all.
    package var placedBackdrops: [PlacedBackdrop] {
        var counts: [LayerAppearance: Int] = [:]
        return resourceSummary.backdrops.map { backdrop in
            let owner = owner(at: backdrop.operation)
            let layer = owner.map { appearances[$0].id } ?? LayerAppearance(layer: 0)
            let index = counts[layer, default: 0]
            counts[layer] = index + 1
            var window: (id: LayerAppearance, order: Int)?
            if backdrop.source < backdrop.operation, let owner,
                let id = appearances[owner].window
            {
                // Its first layer that has pixels is as good as the first.
                let first = (backdrop.source...backdrop.operation).lazy.map { self.owner(at: $0) }
                    .compactMap { $0.flatMap { drawing(appearances[$0].id)?.order } }.first
                window = (id, first ?? .max)
            }
            return PlacedBackdrop(
                id: BackdropID(layer: layer, index: index), order: drawing(layer)?.order ?? .max,
                behind: window,
                coversOwnLayer: backdrop.operation > 0
                    && self.owner(at: backdrop.operation - 1) == owner,
                filter: backdrop.blur.map { .material($0) } ?? .clear(reads: backdrop.reads),
                writes: backdrop.writes, replaces: backdrop.replaces)
        }
    }

    /// Attribute the operations that follow to an appearance of `layerID`.
    mutating func beginAppearance(
        of layerID: UInt64, content: DrawnAppearance.ContentChange = .none
    ) {
        let prior = lastAppearance.updateValue(appearances.count, forKey: layerID)
        let index = prior.map { appearances[$0].id.index + 1 } ?? 0
        appearances.append((LayerAppearance(layer: layerID, index: index), window, content))
    }

    /// Have the appearances that follow be part of the window whose root,
    /// `layerID`, appears next.
    mutating func beginWindow(of layerID: UInt64) {
        let index = lastAppearance[layerID].map { appearances[$0].id.index + 1 } ?? 0
        window = LayerAppearance(layer: layerID, index: index)
    }

    /// Go on with `outer`, the window around one that is complete.
    mutating func endWindow(in outer: LayerAppearance?) { window = outer }

    private mutating func append(_ op: PlanOp) {
        resourceSummary.record(op, at: ops.count, of: appearances.last?.window, in: bounds)
        ops.append(op)
        owners.append(appearances.isEmpty ? nil : appearances.count - 1)
    }

    /// The materials that sample what lies behind their window.
    var behindWindow: Set<Int> {
        Set(resourceSummary.backdrops.lazy.filter { $0.source < $0.operation }.map(\.operation))
    }

    /// Record drawings for a plan without a retained index.
    mutating func recordAppearances() {
        base.removeAll(keepingCapacity: true)
        let behind = behindWindow
        var start = 0
        while start < ops.count {
            let owner = owners[start]
            var end = start + 1
            while end < ops.count, owners[end] == owner { end += 1 }
            defer { start = end }
            guard let owner else { continue }
            base[appearances[owner].id] = drawing(
                of: owner, commands: start..<end, order: owner, behind: behind)
        }
    }

    func drawing(of owner: Int, commands: Range<Int>, order: Int, behind: Set<Int>)
        -> DrawnAppearance?
    {
        var coverage: RegionRect?
        var contentArea: RegionRect?
        var composition = DrawingHasher()
        for index in commands {
            let op = ops[index]
            if let footprint = op.footprint {
                coverage = coverage.map { $0.union(footprint) } ?? footprint
                if case .textureQuad = op {
                    contentArea = contentArea.map { $0.union(footprint) } ?? footprint
                }
            }
            composition.combine(op, samplesBehindWindow: behind.contains(index))
        }
        guard let coverage else { return nil }
        return DrawnAppearance(
            coverage: coverage, drawing: composition.drawing, composition: composition.state,
            order: order, window: appearances[owner].window,
            content: appearances[owner].content, contentArea: contentArea)
    }

    /// Finish a one-shot walk. A retained walk instead records drawings
    /// directly in placement order after the same cull.
    mutating func cullOccludedOps(sampleTime: (() -> UInt64)? = nil) {
        discardHiddenOperations(sampleTime: sampleTime)
        recordAppearances()
    }

    /// Remove draws that fall wholly outside the output or whose complete pixel
    /// footprint is hidden by opaque draws above them, so the plan's resources
    /// name only what the frame shows. Coverage uses inward-rounded opaque
    /// rectangles and outward-rounded candidate rectangles, so fractional
    /// geometry never causes false culling.
    mutating func discardHiddenOperations(sampleTime: (() -> UInt64)?) {
        work.lowered += ops.count
        work.coverageChecks += ops.count
        var opaque = Region()
        var backdropInputs = Region()
        var filters = resourceSummary.backdrops[...]
        /// What the backdrops kept so far sample, below the operation each
        /// starts from.
        var sampling: [(source: Int, reads: RegionRect)] = []
        let output = Region(self.bounds)
        clientDraws.removeAll(keepingCapacity: true)
        // Keep the emitted stream and its summary unless a draw actually
        // disappears. Record omissions in reverse scene order.
        var omitted: [Int] = []
        for index in ops.indices.reversed() {
            let op = ops[index]
            sampling.removeAll {
                guard index < $0.source else { return false }
                backdropInputs.formUnion($0.reads)
                return true
            }
            var filter: BackdropDependency?
            if filters.last?.operation == index { filter = filters.removeLast() }
            let bounds = op.footprint
            if let bounds {
                if frame.excludes(bounds) {
                    omitted.append(index)
                    continue
                }
                var footprint: Region {
                    output.isEmpty ? Region(bounds) : Region(bounds).intersection(output)
                }
                let readsBackdrop =
                    !backdropInputs.isEmpty
                    && !footprint.intersection(backdropInputs).isEmpty
                if !readsBackdrop && opaque.contains(bounds) {
                    work.occluded = true
                    omitted.append(index)
                    continue
                }
                if case .textureQuad(let quad) = op, quad.role == .content,
                    let handle = quad.texture, handle.isValid
                {
                    let dst = quad.dst
                    let view = FrameContribution(
                        clientSurfaceID: handle.raw, layerID: quad.layerId,
                        source: quad.src.map { RenderRect(x: $0.x, y: $0.y, w: $0.w, h: $0.h) },
                        destination: RenderRect(x: dst.x, y: dst.y, w: dst.w, h: dst.h),
                        visible: footprint.subtracting(opaque), backdropInput: readsBackdrop,
                        path: .sampled)
                    clientDraws.append(ClientDraw(operation: index, view: view))
                }
                // A live prefix is sampled before later opaque draws.
                // Preserve all potential taps until an earlier opaque
                // draw proves they cannot reach this filter.
                if let filter { sampling.append((filter.source, filter.reads)) }
            }
            if let rect = op.opaqueArea {
                opaque.formUnion(rect)
                if !backdropInputs.isEmpty { backdropInputs.subtract(rect) }
            }
        }
        clientDraws.reverse()
        guard !omitted.isEmpty else { return }
        var client = 0
        var kept: [PlanOp] = []
        kept.reserveCapacity(ops.count - omitted.count)
        var keptOwners: [Int?] = []
        keptOwners.reserveCapacity(ops.count - omitted.count)
        for index in ops.indices {
            if omitted.last == index {
                omitted.removeLast()
                continue
            }
            if client < clientDraws.count && clientDraws[client].operation == index {
                clientDraws[client].operation = kept.count
                client += 1
            }
            kept.append(ops[index])
            keptOwners.append(owners[index])
        }
        work.copied += kept.count * 2
        ops = PlanOperations(kept)
        owners = keptOwners
        counters.textureQuads = 0
        counters.fillQuads = 0
        counters.shadowQuads = 0
        counters.backdropDraws = 0
        resourceSummary.resetUses()
        let summaryStart = sampleTime?()
        for (index, op) in ops.enumerated() {
            resourceSummary.record(
                op, at: index, of: owners[index].flatMap { appearances[$0].window },
                in: self.bounds)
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

    package mutating func appendTextureQuad(_ quad: TextureQuad, localDamage: PaintDamage? = nil) {
        if let localDamage { resourceSummary.paintDamage[quad.layerId] = localDamage }
        append(.textureQuad(quad))
        counters.textureQuads += 1
    }

    mutating func appendFillQuad(_ quad: FillQuad) {
        append(.fillQuad(quad))
        counters.fillQuads += 1
    }

    mutating func appendVisualStyle(_ quad: VisualStyleQuad) {
        append(.visualStyle(quad))
        counters.fillQuads += 1
    }

    mutating func appendShadowQuad(_ quad: ShadowQuad) {
        append(.shadowQuad(quad))
        counters.shadowQuads += 1
    }

    /// Append a backdrop at its exact scene position. Backdrops are ordered
    /// commands, never a side list executed after unrelated foreground content.
    ///
    /// Whether it samples what lies behind its window is settled here, before
    /// anything is left out for being hidden, so that hiding one pane never
    /// changes what another shows.
    mutating func appendBackdropExecSpec(_ draw: ExecSpec) {
        var draw = draw
        if let window = appearances.last?.window,
            !resourceSummary.canSample(behind: window, by: draw.blur)
        {
            draw.blendingMode = .withinWindow
        }
        append(.backdrop(draw))
        counters.backdropDraws += 1
    }

    func backdropDrawCount() -> Int {
        Int(counters.backdropDraws)
    }

}

extension PlanOp {
    /// Every pixel the operation can draw; nil when it draws none.
    package var footprint: RegionRect? {
        switch self {
        case .textureQuad(let quad): quad.dst.outwardRect
        case .fillQuad(let quad): quad.dst.outwardRect
        case .visualStyle(let quad): quad.dst.outwardRect
        case .shadowQuad(let quad): quad.dst.outwardRect
        case .backdrop(let spec): spec.region.outwardRect
        }
    }

    /// The whole pixels the operation covers with nothing showing through.
    package var opaqueArea: RegionRect? {
        switch self {
        case .textureQuad(let quad): quad.alpha == 1 ? quad.opaqueRect?.inwardRect : nil
        case .fillQuad(let quad):
            quad.color.3 == 1 ? quad.dst.opaqueArea(within: quad.maskRRect) : nil
        case .visualStyle(let quad):
            quad.alpha == 1 && quad.backgroundColor.3 == 1
                ? quad.dst.opaqueArea(
                    within: RRectMask(rect: quad.dst, radii: quad.cornerRadii)) : nil
        case .shadowQuad, .backdrop: nil
        }
    }

    /// The same of an operation that shows `painting`, which the plan does not
    /// hold.
    func opaqueArea(showing painting: PaintContentStore.Registration?) -> RegionRect? {
        guard let painting, painting.content.isOpaque, case .textureQuad(let quad) = self,
            quad.alpha == 1, quad.blendMode == .srcOver, quad.src == nil,
            quad.foregroundVibrancy == nil, let whole = quad.dst.exactPixels
        else { return opaqueArea }
        guard let mask = quad.maskRRect, mask.cuts(quad.dst) else {
            return whole.isWorthHiding ? whole : nil
        }
        return quad.dst.opaqueArea(within: mask)
    }

    package func reaches(_ region: Region) -> Bool {
        guard let footprint else { return false }
        return region.rectangles.contains { $0.intersection(footprint) != nil }
    }
}

extension ExecSpec {
    /// The whole pixels that a material replaces, which are those within its
    /// shape. What lies beneath them shows only through the blur. Nil for a
    /// clear blur, for one that fades, and for one too small to be worth it.
    package var replacedArea: RegionRect? {
        guard clearBlurSigma == nil, alpha >= 1 else { return nil }
        let mask =
            switch shape {
            case .rect(let rect):
                RRectMask(
                    rect: PlanRect(x: rect.0, y: rect.1, w: rect.2, h: rect.3),
                    radii: (0, 0, 0, 0))
            case .rrect(let rect, let radii):
                RRectMask(
                    rect: PlanRect(x: rect.0, y: rect.1, w: rect.2, h: rect.3), radii: radii)
            }
        return region.opaqueArea(within: mask)
    }
}

extension PlanRect {
    /// The whole pixels that an opaque color over the rectangle hides. Where
    /// `mask` cuts it, they are those of its middle, if that is worth it.
    fileprivate func opaqueArea(within mask: RRectMask?) -> RegionRect? {
        guard let mask, mask.cuts(self) else { return inwardRect }
        return mask.middle(of: self)?.inwardRect.flatMap { $0.isWorthHiding ? $0 : nil }
    }

    /// The whole pixels the rectangle touches; nil when it is empty or not
    /// representable.
    package var outwardRect: RegionRect? {
        RegionRect(
            x0: x.rounded(.down), y0: y.rounded(.down), x1: (x + w).rounded(.up),
            y1: (y + h).rounded(.up))
    }

    /// The whole pixels the rectangle covers in full; nil when there are none.
    package var inwardRect: RegionRect? {
        RegionRect(
            x0: x.rounded(.up), y0: y.rounded(.up), x1: (x + w).rounded(.down),
            y1: (y + h).rounded(.down))
    }

    /// The whole pixels whose centers the rectangle holds; nil when it holds
    /// none.
    package var centeredRect: RegionRect? {
        func edge(_ value: Float) -> Float { (value + 0.5).rounded(.down) }
        return RegionRect(x0: edge(x), y0: edge(y), x1: edge(x + w), y1: edge(y + h))
    }

    /// The pixels the rectangle covers exactly, but for float error; nil when
    /// an edge lies inside one.
    package var wholePixels: RegionRect? {
        let edges = SIMD4(x, y, x + w, y + h)
        let whole = edges.rounded(.toNearestOrAwayFromZero)
        guard (whole - edges).max() < 0.01, (edges - whole).max() < 0.01 else { return nil }
        return RegionRect(x0: whole.x, y0: whole.y, x1: whole.z, y1: whole.w)
    }

    /// The pixels the rectangle covers without even float error.
    package var exactPixels: RegionRect? {
        wholePixels.flatMap { PlanRect($0) == self ? $0 : nil }
    }

    /// Put each edge that float error left beside a whole output pixel on it.
    /// The others stay where they are. An edge in a buffer's pixels is never
    /// settled so: there the same distance can be all that shows.
    package mutating func settleEdges() {
        func settled(_ edge: Float) -> Float {
            let whole = edge.rounded()
            return abs(whole - edge) < 0.01 ? whole : edge
        }
        let right = settled(x + w)
        let bottom = settled(y + h)
        x = settled(x)
        y = settled(y)
        w = right - x
        h = bottom - y
    }
}

extension RegionRect {
    /// Whether so many pixels of a painting are worth drawing without blending,
    /// leaving out what lies beneath them or going around where nothing is
    /// drawn. Fewer are drawn as they are, along with their neighbors.
    package var isWorthHiding: Bool { pixelCount >= Self.leastWorthHiding }
    static let leastWorthHiding: UInt64 = 64 * 64

    fileprivate init?(x0: Float, y0: Float, x1: Float, y1: Float) {
        let (dx0, dy0, dx1, dy1) = (Double(x0), Double(y0), Double(x1), Double(y1))
        let width = dx1 - dx0
        let height = dy1 - dy0
        guard dx0.isFinite, dy0.isFinite, dx1.isFinite, dy1.isFinite,
            width > 0, height > 0,
            dx0 >= Double(Int32.min), dy0 >= Double(Int32.min),
            dx1 <= Double(Int32.max), dy1 <= Double(Int32.max),
            width <= Double(Int32.max), height <= Double(Int32.max)
        else { return nil }
        self.init(x: Int32(dx0), y: Int32(dy0), width: Int32(width), height: Int32(height))
    }
}
