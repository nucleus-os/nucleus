internal import FramePlanning
import NucleusDiagnostics
package import NucleusGraphics
internal import RenderModel

/// How an output shows its frames. Its geometry and colors can change while its
/// binding lasts.
struct OutputTopology: Sendable, Equatable {
    var binding: OutputPresentationLedger.Binding?
    var target: RenderTarget
    var colorPipeline: OutputColorPipeline?
}

/// What a frame was prepared from. It may be recorded only while its core
/// still holds every one of these: a frame of anything else could show what
/// its output may no longer show, or repair less than its output lacks.
struct FrameGenerations: Sendable, Equatable {
    /// The scene revision it draws.
    var scene: UInt64 = 0
    /// The lock composition that says what may be seen.
    var lock: UInt64 = 0
    /// The output as it was, which it is for.
    var topology: OutputTopology?
    /// The decoded images its output draws.
    var images: UInt64 = 0
    /// The content of each client surface it draws. Nil where the core held
    /// none.
    var clients: [UInt64: UInt64?] = [:]
    /// The renderer that prepared it.
    var device: UInt64 = 0
    /// The composition its damage repairs.
    var history: UInt64 = 0

    /// Why a frame of these generations may not be recorded, named by the
    /// generation that moved on.
    enum Staleness: Sendable, Equatable, CaseIterable {
        case device, topology, lock, scene, resources, history
    }

    /// What separates these generations from `current`; nil while they are
    /// the same.
    func staleness(against current: FrameGenerations) -> Staleness? {
        if device != current.device { return .device }
        if topology != current.topology { return .topology }
        if lock != current.lock { return .lock }
        if scene != current.scene { return .scene }
        if images != current.images || clients != current.clients { return .resources }
        if history != current.history { return .history }
        return nil
    }
}

/// What an output's composition holds, which the frame after it builds on.
struct CompositionHistory: Sendable {
    /// Advances whenever what the composition holds, or what is known of it,
    /// changes.
    var generation: UInt64 = 0
    var width: Int32 = 0
    var height: Int32 = 0
    var range = ContentRange.standard
    /// Whether every pixel is of the frame `layers` describes.
    var isIntact = false
    /// The layers of the frame accepted last; nil before the first.
    var layers: [LayerAppearance: DrawnAppearance]?

    /// Whether a frame of this size and range can repair the composition
    /// instead of drawing all of it.
    func preserves(width: UInt32, height: UInt32, range: ContentRange) -> Bool {
        isIntact && Int64(self.width) == Int64(width) && Int64(self.height) == Int64(height)
            && self.range == range
    }
}

/// The scene content a plan's operations name, taken from the scene so that
/// drawing them asks nothing of it again.
struct FrameContent: Sendable {
    var paints: [PaintContentHandle: PaintContentStore.Content] = [:]
    var effects: [UInt64: RuntimeEffectSource] = [:]
}

/// Where a plan's paint content is found while its frame is prepared.
protocol FrameContentSource {
    func paintContent(for handle: PaintContentHandle) -> PaintContentStore.Content?
    func runtimeEffect(for handle: UInt64) -> RuntimeEffectSource?
}

extension SwiftResourceHost: FrameContentSource {
    func paintContent(for handle: PaintContentHandle) -> PaintContentStore.Content? {
        paintContents.content(handle)
    }

    func runtimeEffect(for handle: UInt64) -> RuntimeEffectSource? { runtimeEffects.source(handle) }
}

extension FrameContent {
    /// The content `summary` names, as far as `source` still has it.
    init(_ summary: FrameResourceSummary, from source: some FrameContentSource) {
        for request in summary.paintRequests {
            let handle = PaintContentHandle(raw: request.reference.handle.raw)
            guard paints[handle] == nil, let content = source.paintContent(for: handle) else {
                continue
            }
            paints[handle] = content
            for command in content.commands
            where command.effectHandle != 0 && effects[command.effectHandle] == nil {
                effects[command.effectHandle] = source.runtimeEffect(for: command.effectHandle)
            }
        }
    }
}

/// One output's next frame: everything decided about it before its target is
/// acquired. It holds no GPU object, and nothing done to the scene, another
/// output or a client changes it. Recording it draws exactly what it says,
/// or refuses it because its generations have moved on.
package struct PreparedFrame: Sendable {
    let target: RenderTarget
    let generations: FrameGenerations
    let plan: FramePlan
    let content: FrameContent
    /// Keeps the scene's content alive while the frame may draw it, and names
    /// its images.
    let lease: SnapshotLease?
    /// The colors the frame draws, extended when anything in it lies beyond
    /// sRGB. Its target must hold them.
    package let contentRange: ContentRange
    /// What the output's final pass converts the composition with; nil
    /// presents the composition as it is, or leaves it to the display.
    let colorPipeline: OutputColorPipeline?
    /// What the composition lacks to show the frame.
    let damage: FrameDamage
    /// The passes that bring the composition up to the frame.
    let composition: FrameComposition
    /// The pointer drawn over the composition.
    let cursor: CursorComposition
    /// The waiting copies the frame may serve.
    let copies: [UInt64]
    /// When the frame is meant to be seen, which its animations were sampled
    /// at; nil where its publisher aims at no time.
    let presentationNs: UInt64?
    let publicationNs: UInt64
    let planNs: UInt64
    let damageNs: UInt64
    let preparedAt: ContinuousClock.Instant

    package var outputID: UInt64 { target.outputId }

    /// Whether the output's final pass converts the frame.
    package var convertsThroughFinalPass: Bool { colorPipeline != nil }

    /// The range the output composes in; see `compositionRange(of:through:)`.
    var compositionRange: ContentRange {
        Self.compositionRange(of: contentRange, through: colorPipeline)
    }

    /// The range an output composes `contentRange` in: half-float extended
    /// sRGB where its final pass converts it, which carries every color and
    /// the headroom its dither needs; otherwise the frame's own colors.
    static func compositionRange(
        of contentRange: ContentRange, through pipeline: OutputColorPipeline?
    ) -> ContentRange {
        pipeline == nil ? contentRange : .extended
    }

    /// Whether the output already shows exactly what the frame draws.
    var drawsNothingNew: Bool { !damage.full && damage.presented.isEmpty }

    /// The pixels recording composes again.
    var damagePixelCount: UInt64 {
        damage.repair.rectangles.reduce(0) { $0 + UInt64($1.width) * UInt64($1.height) }
    }

    /// The accumulator clears to opaque black. Source-over, including
    /// masked textures and shadows, preserves that alpha. A replacement
    /// blend or backdrop can invalidate it. The final pass writes alpha one.
    package var isOpaque: Bool {
        convertsThroughFinalPass
            || plan.ops.allSatisfy { op in
                switch op {
                case .textureQuad(let quad): quad.blendMode == .srcOver
                case .fillQuad(let quad): quad.blendMode == .srcOver || quad.color.3 == 1
                case .visualStyle, .shadowQuad: true
                case .backdrop: false
                }
            }
    }
}

/// A frame whose operations are known, waiting for what its renderer holds of
/// the content they name. Preparation is these two steps, neither of which
/// asks anything of the renderer: the walk that makes a draft, and
/// `prepared(with:)`. Between them the renderer brings in the content the
/// draft names.
struct FrameDraft: Sendable {
    let target: RenderTarget
    let plan: FramePlan
    let content: FrameContent
    let lease: SnapshotLease?
    let presentationNs: UInt64?
    let publicationNs: UInt64
    let planNs: UInt64

    /// What the renderer adds to a draft.
    struct Facts: Sendable {
        var generations: FrameGenerations
        /// The colors the draft's content holds, once decoded and imported.
        var contentRange: ContentRange
        /// See `PreparedFrame.colorPipeline`.
        var colorPipeline: OutputColorPipeline?
        var history: CompositionHistory
        var cursor = CursorComposition()
        var copies: [UInt64] = []
    }

    func prepared(with facts: Facts) -> PreparedFrame {
        let clock = ContinuousClock()
        let started = clock.now
        let size = target.pixelSize
        let range = PreparedFrame.compositionRange(
            of: facts.contentRange, through: facts.colorPipeline)
        let damage = plan.damage(
            since: facts.history.layers,
            preservesContents: facts.history.preserves(
                width: size.width, height: size.height, range: range),
            cursorDamage: facts.cursor.damage)
        let composition = FrameComposition(
            plan,
            output: RegionRect(
                x: 0, y: 0, width: Int32(clamping: size.width), height: Int32(clamping: size.height)
            ), repair: damage.full ? nil : damage.repair)
        let finished = clock.now
        var generations = facts.generations
        generations.history = facts.history.generation
        return PreparedFrame(
            target: target, generations: generations, plan: plan, content: content, lease: lease,
            contentRange: facts.contentRange, colorPipeline: facts.colorPipeline, damage: damage,
            composition: composition, cursor: facts.cursor, copies: facts.copies,
            presentationNs: presentationNs,
            publicationNs: publicationNs, planNs: planNs,
            damageNs: elapsedNanoseconds(started, finished), preparedAt: finished)
    }
}
