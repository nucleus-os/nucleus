package import FramePlanning
package import NucleusGraphics
package import RenderModel
import TimeConversion

/// The output a frame is for and how it shows one. Its geometry and colors can
/// change while its binding lasts.
package struct FrameOutput: Sendable, Equatable {
    package var binding: OutputPresentationLedger.Binding?
    package var target: RenderTarget
    package var colorPipeline: OutputColorPipeline?

    package init(
        binding: OutputPresentationLedger.Binding? = nil, target: RenderTarget,
        colorPipeline: OutputColorPipeline? = nil
    ) {
        self.binding = binding
        self.target = target
        self.colorPipeline = colorPipeline
    }
}

/// What a frame was prepared from. Except for the scene, it may be recorded
/// only while its core still holds every one of these: a frame of anything
/// else could show what its output may no longer show, or repair less than
/// its output lacks.
package struct FrameGenerations: Sendable, Equatable {
    /// The scene revision it draws. The core's may be later: what changed
    /// since is damage for the output's next frame.
    package var scene: UInt64
    /// The lock composition that says what may be seen.
    package var lock: UInt64
    /// Its output as it was.
    package var output: FrameOutput?
    /// The decoded images its output draws.
    package var images: UInt64
    /// The content of each client surface it draws. Nil where the core held
    /// none.
    package var clients: [UInt64: UInt64?]
    /// The renderer that prepared it.
    package var device: UInt64
    /// The composition its damage repairs.
    package var history: UInt64

    package init(
        scene: UInt64 = 0, lock: UInt64 = 0, output: FrameOutput? = nil, images: UInt64 = 0,
        clients: [UInt64: UInt64?] = [:], device: UInt64 = 0, history: UInt64 = 0
    ) {
        self.scene = scene
        self.lock = lock
        self.output = output
        self.images = images
        self.clients = clients
        self.device = device
        self.history = history
    }

    /// Why a frame of these generations may not be recorded, named by the
    /// generation that moved on.
    package enum Staleness: Sendable, Equatable, CaseIterable {
        case device, output, lock, resources, history
    }

    /// What separates these generations from `current`; nil while they are
    /// the same.
    package func staleness(against current: FrameGenerations) -> Staleness? {
        if device != current.device { return .device }
        if output != current.output { return .output }
        if lock != current.lock { return .lock }
        if images != current.images || clients != current.clients { return .resources }
        if history != current.history { return .history }
        return nil
    }
}

/// What an output's composition holds, which the frame after it builds on.
package struct CompositionHistory: Sendable {
    /// Advances whenever what the composition holds, or what is known of it,
    /// changes.
    package var generation: UInt64
    /// The size and colors it was drawn in; nil before the first frame.
    package var format: CompositionFormat?
    /// Whether every pixel is of the frame `layers` describes.
    package var isIntact = false
    /// Whether an image of the output's own holds the composition. Without
    /// one, the frames were drawn into the display's images.
    package var isKept = false
    /// Whether that image stays for frames that could do without it, because
    /// a recent one could not.
    package var isHeld = false
    /// Only accepted drawings become predecessors. Keep ordinary damage
    /// history when the plan cannot be reused.
    enum Drawing: Sendable {
        case layers([LayerAppearance: DrawnAppearance])
        indirect case retained(FramePlan)

        init(_ plan: FramePlan) {
            self = plan.reusable ? .retained(plan) : .layers(plan.drawn)
        }
    }
    var drawing: Drawing?
    var previous: FramePlan? {
        guard case .retained(let plan) = drawing else { return nil }
        return plan
    }
    package var layers: [LayerAppearance: DrawnAppearance]? {
        get {
            if case .layers(let values) = drawing { return values }
            return previous?.drawn
        }
        set { drawing = newValue.map(Drawing.layers) }
    }
    /// What that frame left filtered for its materials.
    package var filtered = FilteredSources()

    package init(generation: UInt64 = 0) { self.generation = generation }

    /// Whether a frame of `size` whose colors it holds can repair the
    /// composition instead of drawing all of it.
    func preserves(_ size: PixelSize) -> Bool {
        guard isIntact, let format else { return false }
        return Int64(format.width) == Int64(size.width)
            && Int64(format.height) == Int64(size.height)
    }
}

/// What one output's frame composes: the tree, the output, and what the
/// output still has to repair.
package struct FramePlanRequest: Sendable {
    package var snapshot: RenderSnapshot
    package var damage: [UInt64: DamageState]?
    package var target: RenderTarget
    package var frame: FrameInfo
    package var publicationNs: UInt64
    /// The contexts and layers to enter the tree by, whatever the output
    /// shows of it and may show while locked; nil enters it as the output
    /// does.
    package var roots: (contexts: [ContextID], layers: [UInt64])?
    /// What the output's composition holds.
    package var history: CompositionHistory
    /// The pointer drawn over the composition.
    package var cursor: CursorComposition
    /// The pictures, by handle, that the renderer cannot draw among the
    /// operations around a painting.
    package var drawnApart: Set<UInt64>

    package init(
        snapshot: RenderSnapshot, damage: [UInt64: DamageState]? = nil, target: RenderTarget,
        frame: FrameInfo, publicationNs: UInt64 = 0,
        roots: (contexts: [ContextID], layers: [UInt64])? = nil,
        history: CompositionHistory = CompositionHistory(),
        cursor: CursorComposition = CursorComposition(), drawnApart: Set<UInt64> = []
    ) {
        self.drawnApart = drawnApart
        self.snapshot = snapshot
        self.damage = damage
        self.target = target
        self.frame = frame
        self.publicationNs = publicationNs
        self.roots = roots
        self.history = history
        self.cursor = cursor
    }
}

/// The scene content a plan's operations name, taken from the scene so that
/// drawing them asks nothing of it again.
package struct FrameContent: Sendable {
    package private(set) var resourceLookups = 0
    package var paints: FramePaints = [:]
    package var effects: [UInt64: RuntimeEffectSource] = [:]

    package init() {}
}

/// Where a plan's paint content is found while its frame is prepared.
package protocol FrameContentSource {
    /// The registry that compiled these descriptions, if this source uses it.
    var paintRegistry: PaintContentStore? { get }
    func paintContent(for handle: PaintContentHandle) -> PaintContentStore.Content?
    func runtimeEffect(for handle: UInt64) -> RuntimeEffectSource?
}

extension SwiftResourceHost: FrameContentSource {
    package var paintRegistry: PaintContentStore? { paintContents }

    package func paintContent(for handle: PaintContentHandle) -> PaintContentStore.Content? {
        paintContents.content(handle)
    }

    package func runtimeEffect(for handle: UInt64) -> RuntimeEffectSource? {
        runtimeEffects.source(handle)
    }
}

extension FrameContent {
    /// The content `summary` names, as far as `source` still has it, for a
    /// renderer that draws the pictures of `apart` only into textures.
    package init(
        _ summary: FrameResourceSummary, from source: some FrameContentSource,
        compiled: FramePaints? = nil,
        drawnApart apart: Set<UInt64> = []
    ) {
        self.init()
        if let compiled {
            paints = compiled
        } else {
            for request in summary.paintRequests {
                let handle = PaintContentHandle(raw: request.reference.handle.raw)
                resourceLookups += 1
                if let registry = source.paintRegistry {
                    paints.bind(handle, to: registry.registration(handle))
                } else {
                    paints[handle] = source.paintContent(for: handle)
                }
            }
        }
        for (handle, content) in paints.dynamic {
            if content.direct != nil && !apart.isDisjoint(with: content.imageDependencies) {
                paints[handle] = content.keepingTexture(for: apart)
            }
            for effect in content.effectHandles where effects[effect] == nil {
                resourceLookups += 1
                effects[effect] = source.runtimeEffect(for: effect)
            }
        }
    }
}

/// One output's next frame: everything decided about it before its target is
/// acquired. It holds no GPU object, and nothing done to the scene, another
/// output or a client changes it. Recording it draws exactly what it says,
/// or refuses it because its generations have moved on.
package struct PreparedFrame: Sendable {
    package let target: RenderTarget
    package let generations: FrameGenerations
    package let plan: FramePlan
    package let content: FrameContent
    /// Keeps the scene's content alive while the frame may draw it, and names
    /// its images.
    package let lease: SnapshotLease?
    /// The colors the frame draws, extended when anything in it lies beyond
    /// sRGB. Its target must hold them.
    package let contentRange: ContentRange
    /// What the output's final pass converts the composition with; nil
    /// presents the composition as it is, or leaves it to the display.
    package let colorPipeline: OutputColorPipeline?
    /// Whether the frame is drawn into the display's image itself, with no
    /// composition kept. That image may lack more than `damage` and
    /// `composition` say; its own history tells.
    package let isDirect: Bool
    /// Whether the frame needs the composition kept, whatever holds it now.
    package let needsComposition: Bool
    /// The client whose buffer the display shows, where the frame draws only
    /// what covers it.
    package internal(set) var cover: ClientCover? = nil
    /// What the composition lacks to show the frame.
    package let damage: FrameDamage
    /// The passes that bring the composition up to the frame.
    package let composition: FrameComposition
    /// A stationary stack worth retaining if the device can supply its image.
    package internal(set) var prefix: FrameComposition.Prefix? = nil
    /// The pointer drawn over the composition.
    package let cursor: CursorComposition
    /// The waiting copies the frame may serve.
    package let copies: [UInt64]
    /// When the frame is meant to be seen, which its animations were sampled
    /// at; nil where its publisher aims at no time.
    package let presentationNs: UInt64?
    package let publicationNs: UInt64
    package let planNs: UInt64
    package let damageNs: UInt64
    package let preparedAt: ContinuousClock.Instant

    package var outputID: UInt64 { target.outputId }

    /// Whether the output's final pass converts the frame.
    package var convertsThroughFinalPass: Bool { colorPipeline != nil }

    /// The range the output composes in; see `compositionRange(of:through:)`.
    package var compositionRange: ContentRange {
        Self.compositionRange(of: contentRange, through: colorPipeline)
    }

    /// The image that would hold the frame's composition.
    package var compositionFormat: CompositionFormat {
        CompositionFormat(
            width: Int32(clamping: target.pixelSize.width),
            height: Int32(clamping: target.pixelSize.height), range: compositionRange)
    }

    /// The image that would hold what is filtered for the frame's materials.
    package var filteredFormat: CompositionFormat {
        let size = DualKawase.halfSize(of: composition.output)
        return CompositionFormat(width: size.width, height: size.height, range: compositionRange)
    }

    /// The range an output composes `contentRange` in: half-float extended
    /// sRGB where its final pass converts it, which carries every color and
    /// the headroom its dither needs; otherwise the frame's own colors.
    static func compositionRange(
        of contentRange: ContentRange, through pipeline: OutputColorPipeline?
    ) -> ContentRange {
        pipeline == nil ? contentRange : .extended
    }

    /// The frame drawing only what covers its client, whatever any image
    /// holds.
    package func drawing(_ cover: ClientCover) -> PreparedFrame {
        let size = target.pixelSize
        return PreparedFrame(
            target: target, generations: generations, plan: plan, content: content, lease: lease,
            contentRange: contentRange, colorPipeline: colorPipeline,
            isDirect: !needsComposition, needsComposition: needsComposition, cover: cover,
            damage: FrameDamage(
                repair: cover.composed, presented: cover.area.map { Region($0) } ?? Region(),
                full: false),
            composition: FrameComposition(
                plan,
                output: RegionRect(
                    x: 0, y: 0, width: Int32(clamping: size.width),
                    height: Int32(clamping: size.height)),
                repair: cover.composed, paints: content.paints),
            cursor: cursor, copies: [], presentationNs: presentationNs,
            publicationNs: publicationNs, planNs: planNs, damageNs: damageNs,
            preparedAt: preparedAt)
    }

    /// Whether the output already shows exactly what the frame draws.
    package var drawsNothingNew: Bool { !damage.full && damage.presented.isEmpty }

    /// The pixels recording composes again.
    package var damagePixelCount: UInt64 { damage.repair.pixelCount }

    /// The composition clears to opaque black. Source-over, including
    /// masked textures and shadows, preserves that alpha. A replacement
    /// blend or backdrop can invalidate it. The final pass writes alpha one.
    package var isOpaque: Bool {
        convertsThroughFinalPass || plan.ops.preservesOpacity
    }
}

/// A frame prepared as far as it can be without its renderer: what it draws,
/// what its composition lacks of that and the passes that bring it up. It
/// comes from values alone, so any thread makes it and it can be thrown away.
/// The renderer then brings in the content the draft names and finishes it.
package struct FrameDraft: Sendable {
    /// What a composition lacks to show the frame, and the passes that draw
    /// it.
    package struct Repair: Sendable {
        package let damage: FrameDamage
        package let composition: FrameComposition
        /// The stationary stack beneath what the repair changes.
        package let prefix: FrameComposition.Prefix?

        /// Over what `request`'s composition holds, or over nothing where it
        /// does not hold the frame's pixels.
        init(
            _ plan: FramePlan, content: FrameContent, of request: FramePlanRequest,
            preservesContents: Bool
        ) {
            let size = request.target.pixelSize
            if let previous = request.history.previous {
                damage = plan.damage(
                    from: previous, preservesContents: preservesContents,
                    kept: request.history.filtered, cursorDamage: request.cursor.damage)
            } else {
                damage = plan.damage(
                    since: request.history.layers, preservesContents: preservesContents,
                    kept: request.history.filtered, cursorDamage: request.cursor.damage)
            }
            composition = FrameComposition(
                plan,
                output: RegionRect(
                    x: 0, y: 0, width: Int32(clamping: size.width),
                    height: Int32(clamping: size.height)),
                repair: damage.full ? nil : damage.repair, usable: damage.usable,
                paints: content.paints)
            if damage.full {
                prefix = nil
            } else if let previous = request.history.previous {
                prefix = plan.stationaryPrefix(from: previous, candidates: composition.candidates)
            } else {
                prefix = request.history.layers.flatMap { plan.stationaryPrefix(since: $0) }
            }
        }
    }

    let request: FramePlanRequest
    package let plan: FramePlan
    package let content: FrameContent
    /// The frame's repair where its colors fit the range the composition
    /// has.
    package let repair: Repair
    let planNs: UInt64
    let damageNs: UInt64

    package var target: RenderTarget { request.target }
    /// The pictures it draws into textures only.
    package var drawnApart: Set<UInt64> { request.drawnApart }

    /// Walk `scene`, the request's own, for one output's frame, take the
    /// content it names from `source` and decide what to repair.
    package init(
        _ request: FramePlanRequest, scene: CompiledView, content source: some FrameContentSource
    ) {
        let clock = ContinuousClock()
        let started = clock.now
        let output = request.target.outputId
        let plan = scene.plan(
            for: request.snapshot, previous: request.history.previous,
            damage: request.damage,
            target: request.target,
            frame: request.frame,
            rootContexts: request.roots?.contexts ?? request.snapshot.rootContexts[output]
                ?? [compositorContextId],
            rootLayerIDs: request.roots?.layers ?? request.snapshot.rootLayers[output],
            lockContexts: request.roots == nil
                ? request.snapshot.allowedContexts(on: output) : nil,
            retain: request.roots == nil,
            sampleTime: { saturatingNanoseconds(started.duration(to: clock.now)) }
        )
        self.init(
            request, plan: plan,
            content: FrameContent(
                plan.resourceSummary, from: source,
                compiled: source.paintRegistry.flatMap {
                    scene.paintings(for: plan, from: $0)
                }, drawnApart: request.drawnApart),
            planNs: elapsedNanoseconds(started, clock.now))
    }

    package init(
        _ request: FramePlanRequest, plan: FramePlan, content: FrameContent, planNs: UInt64
    ) {
        let clock = ContinuousClock()
        let started = clock.now
        self.request = request
        self.plan = plan
        self.content = content
        self.planNs = planNs
        repair = Repair(
            plan, content: content, of: request,
            preservesContents: request.history.preserves(request.target.pixelSize))
        damageNs = elapsedNanoseconds(started, clock.now)
    }

    /// What the renderer adds to a draft.
    package struct Facts: Sendable {
        package var generations: FrameGenerations
        /// The colors the draft's content holds, once decoded and imported.
        package var contentRange: ContentRange
        /// See `PreparedFrame.colorPipeline`.
        package var colorPipeline: OutputColorPipeline?
        package var copies: [UInt64]
        /// Whether the display's images keep their contents and hold
        /// `contentRange`'s colors, so that a frame can be drawn into them.
        package var targetHoldsComposition: Bool

        package init(
            generations: FrameGenerations, contentRange: ContentRange,
            colorPipeline: OutputColorPipeline? = nil, copies: [UInt64] = [],
            targetHoldsComposition: Bool = false
        ) {
            self.generations = generations
            self.contentRange = contentRange
            self.colorPipeline = colorPipeline
            self.copies = copies
            self.targetHoldsComposition = targetHoldsComposition
        }
    }

    package func prepared(with facts: Facts) -> PreparedFrame {
        let range = PreparedFrame.compositionRange(
            of: facts.contentRange, through: facts.colorPipeline)
        // A conversion, a copy and a backdrop all read the composition, which
        // the display's image cannot give them.
        let needsComposition =
            facts.colorPipeline != nil || !facts.copies.isEmpty || !facts.targetHoldsComposition
            || plan.ops.hasBackdrop
        let isDirect = !needsComposition && !request.history.isHeld
        // Colors the composition's range does not hold, or no longer needs,
        // have it drawn whole, and so has an image that did not get the
        // frames before. The draft already draws whole what is not intact.
        let history = request.history
        let repair =
            !history.isIntact
                || range == history.format?.range && (isDirect || history.isKept)
            ? repair : Repair(plan, content: content, of: request, preservesContents: false)
        var generations = facts.generations
        generations.history = request.history.generation
        return PreparedFrame(
            target: target, generations: generations, plan: plan, content: content,
            lease: request.snapshot.lease, contentRange: facts.contentRange,
            colorPipeline: facts.colorPipeline, isDirect: isDirect,
            needsComposition: needsComposition, damage: repair.damage,
            composition: repair.composition, prefix: isDirect ? nil : repair.prefix,
            cursor: request.cursor, copies: facts.copies,
            presentationNs: request.snapshot.presentationNs,
            publicationNs: request.publicationNs, planNs: planNs, damageNs: damageNs,
            preparedAt: ContinuousClock().now)
    }
}
