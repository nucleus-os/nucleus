internal import NucleusAppHostProtocols
import NucleusDiagnostics
package import NucleusRenderModel
import NucleusSkiaGraphiteBridge

internal import struct NucleusTypes.OutputPixelRect

// The top-level per-frame renderer. `FrameDriver.renderFrame` builds a FramePlan
// from the retained tree, pre-resolves each texture handle to a GPU image, composites
// the operations onto the persistent output accumulator, executes backdrop bands,
// presents into the scanout surface, and submits through the C++ façade.
// `FrameDemand` is the Graphite-native analog of FrameDemand.collect +
// render_demand.shouldRenderThisVblank — the render-demand predicate the reactor
// uses to decide whether to render a vblank.

#if canImport(Glibc)
import Glibc
#endif

/// Per-frame render demand. `shouldRenderThisVblank` is the render predicate:
/// render when any continuous animation is active, a frame is explicitly due,
/// or new work is plausible since the last sample.
struct FrameDemand {
    var continuousActive: Bool = false
    var frameDue: Bool = false
    var workPlausible: Bool = false

    var shouldRenderThisVblank: Bool {
        continuousActive || frameDue || workPlausible
    }
}

package struct RenderFrameTimings: Sendable, Equatable {
    package var planNs: UInt64 = 0
    package var resourceSummaryNs: UInt64 = 0
    package var resolveNs: UInt64 = 0
    package var accumulatorNs: UInt64 = 0
    package var damageNs: UInt64 = 0
    package var compositeNs: UInt64 = 0
    package var blitNs: UInt64 = 0
    package var frameSnapNs: UInt64 = 0
    package var submitNs: UInt64 = 0
    package var totalNs: UInt64 = 0

    package init() {}
}

package struct RenderFrameTelemetry: Sendable, Equatable {
    package var generation: UInt64 = 0
    package var outputID: UInt64 = 0
    package var frameSerial: UInt64 = 0
    package var operationCount: UInt64 = 0
    package var referencedSurfaceCount: UInt64 = 0
    package var uniqueTextureCount: UInt64 = 0
    package var paintRequestCount: UInt64 = 0
    package var shadowMaterialCount: UInt64 = 0
    package var backdropBlurRegionCount: UInt64 = 0
    package var changedSurfaceCount: UInt64 = 0
    package var damageRectCount: UInt64 = 0
    package var damagePixelCount: UInt64 = 0
    package var fullDamage: Bool = false
    package var paintRepaintCount: UInt64 = 0
    package var partialPaintRepaintCount: UInt64 = 0
    package var fullPaintRepaintCount: UInt64 = 0
    package var shadowRepaintCount: UInt64 = 0
    package var producerDrawCount: UInt64 = 0
    package var producerTexturePassCount: UInt64 = 0
    package var producerInvalidationCount: UInt64 = 0
    package var oldestCommitToRenderNs: UInt64 = 0
    package var clientCommitToRenderNs: [UInt64] = []
    package var acquireTargetNs: UInt64 = 0
    package var targetWrapNs: UInt64 = 0
    package var treeSnapshotNs: UInt64 = 0
    package var recordNs: UInt64 = 0
    package var backendFinalizeNs: UInt64 = 0
    package var backendPresentNs: UInt64 = 0
    package var recordToSubmitNs: UInt64 = 0
    /// Pipelines Graphite compiled while recording the frame, which the
    /// frame's snap waited on.
    package var compiledPipelines: UInt64 = 0
    package var timings = RenderFrameTimings()

    package init() {}
}

func elapsedNanoseconds(
    _ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant
) -> UInt64 {
    let parts = start.duration(to: end).components
    guard parts.seconds >= 0, parts.attoseconds >= 0 else { return 0 }
    return UInt64(parts.seconds) &* 1_000_000_000
        &+ UInt64(parts.attoseconds / 1_000_000_000)
}

struct FrameRenderResult {
    var operationCount: Int
    var opsDrawn: Int
    var backdropDraws: Int
    var presented: Bool
    var submitted: Bool
    var fullDamage: Bool
    var damageRectCount: Int
    var damagePixelCount: UInt64
    var acquireWaitCount: Int
    var acquiredSurfaceIDs: [UInt64]
    var referencedSurfaceIDs: [UInt64]
    var uniqueTextureCount: Int
    var paintRequestCount: Int
    var shadowMaterialCount: Int
    var backdropBlurRegionCount: Int
    /// Must remain false: no Swift callback fires during recording or submission.
    var callbackDuringRecord: Bool
    var submissionResult: nucleus.skia.SubmissionResult?
    var timings: RenderFrameTimings
    var contributions: [FrameContribution] = []
}

/// Stable render-owner boundary used only during frame pre-resolution.
///
/// Keeping all resource ownership behind one package interface prevents the
/// recording and submission phases from retaining arbitrary Swift callbacks.
@MainActor
package protocol FrameResourceResolver: AnyObject {
    /// Whether a submission sampling the client surface must wait for its
    /// producer's acquire.
    func hasPendingAcquire(forClientSurfaceID surfaceID: UInt64) -> Bool
    func paintContent(for handle: PaintContentHandle) -> PaintContentStore.Content?
    func paintImage(
        for handle: UInt64,
        outputID: UInt64
    ) -> nucleus.skia.Image?
    func texture(for reference: PlanTextureReference) -> nucleus.skia.Image?
}

/// Owns the per-frame GPU state — the Graphite context + recorder, the texture
/// registry/producer, and per-output accumulators — and renders one frame.
/// Render-thread-confined owner of Graphite context, recorder, surfaces, and
/// cached C++ RAII values; `shutdown` drains work before context teardown.
@safe final class FrameDriver {
    let resourceHost: SwiftResourceHost
    let context: nucleus.skia.GraphiteContext
    let recorder: nucleus.skia.Recorder
    let registry = TextureRegistry()
    let producer: TextureProducer
    private var accumulators: [UInt64: OutputAccumulator] = [:]
    private var previousLayerSnapshots: [UInt64: [LayerAppearance: LayerFrameSnapshot]] = [:]
    private var submittedLayerSnapshots: [UInt64: [LayerAppearance: LayerFrameSnapshot]] = [:]
    /// Owns CPU decode, Graphite upload, resident images, dependency versions,
    /// and the exact outputs waiting on each resource.
    let imageResources: ImageResourceManager
    /// Compiled SkSL programs keyed by runtime-effect handle. Compilation is
    /// the expensive half and is uniform-independent, so it is cached here
    /// while uniforms are re-bound per draw.
    private var compiledEffects: [UInt64: nucleus.skia.RuntimeEffect] = [:]
    /// Made at the first output frame with a color pipeline, and again after
    /// a discarded recording took its uploads.
    private var finalPass: FinalPass?
    private var recording = false
    private(set) var sawCallbackWhileRecording = false

    init?(
        context: nucleus.skia.GraphiteContext,
        resourceHost: SwiftResourceHost,
        wakeSink: any AsyncRenderWakeSink
    ) {
        guard unsafe context.isValid() else { return nil }
        let recorder = unsafe context.makeRecorder()
        guard unsafe recorder.isValid() else { return nil }
        unsafe self.context = unsafe context
        self.resourceHost = resourceHost
        unsafe self.recorder = unsafe recorder
        self.imageResources = unsafe ImageResourceManager(
            recorder: recorder,
            wakeSink: wakeSink)
        self.producer = TextureProducer(registry: registry)
    }

    /// Drop GPU-backed images before the context tears down (lifetime invariant).
    func shutdown() {
        imageResources.shutdown()
        registry.clear()
        compiledEffects.removeAll()
        finalPass = nil
        accumulators.removeAll()
    }

    /// Discard every unsnapped command in the current scope and force persistent
    /// targets to rebuild from accepted state on the next frame.
    func abandonSubmissionScope() {
        _ = unsafe recorder.snapRecording()
        // Its tables were uploaded in the discarded recording.
        finalPass = nil
        for accumulator in accumulators.values {
            accumulator.invalidate()
        }
    }

    /// The image behind a handle, if it has been decoded.
    ///
    /// Decoding is asynchronous, so this returns nil until the result arrives —
    /// a missing image draws nothing for a frame or two rather than blocking the
    /// frame that asked for it. A first-paint wallpaper decode is tens of
    /// milliseconds and would otherwise be a visible hitch.
    ///
    /// The bounds are the handle's identity, not a hint: `ImageStore` dedupes on
    /// `"WxH:path"`, so two handles for one path at different bounds are two
    /// distinct decodes and must stay that way.
    func decodedImage(
        handle: UInt64,
        source: ImageSource,
        outputID: UInt64
    ) -> nucleus.skia.Image? {
        unsafe imageResources.image(
            handle: handle,
            source: source,
            outputID: outputID)
    }

    /// Adopt everything decoded since the last frame. Called at the top of a
    /// frame, which is the only point the cache may be written.
    func drainDecodedImages() {
        imageResources.drainCompletions()
    }

    /// The colors paint content draws: its own commands' colors and the
    /// images it draws, which are known once decoded.
    func paintRange(_ content: PaintContentStore.Content) -> ContentRange {
        content.needsExtendedRange
            || content.imageDependencies.contains { imageResources.isExtendedRange(handle: $0) }
            ? .extended : .standard
    }

    func imageResourceRevision(outputID: UInt64) -> UInt64 {
        imageResources.outputRevision(outputID)
    }

    func imageResidency(handle: UInt64) -> RenderImageResidency {
        imageResources.residency(for: handle)
    }

    func imageFailure(handle: UInt64) -> ImageDecodeFailure? {
        imageResources.failure(for: handle)
    }

    func retryDecodedImage(_ handle: UInt64) {
        imageResources.retry(handle: handle)
    }

    func replaceDecodedImage(
        _ handle: UInt64,
        with source: ImageSource
    ) {
        imageResources.replace(handle: handle, with: source)
    }

    /// Resolve a paint command's effect handle to a compiled program, compiling
    /// and caching on first use. Mirrors `resolvePaintImage`.
    func resolvePaintEffect(_ handle: UInt64) -> nucleus.skia.RuntimeEffect? {
        guard let source = resourceHost.runtimeEffects.source(handle) else { return nil }
        return compiledEffect(handle: handle, source: source)
    }

    func compiledEffect(handle: UInt64, source: RuntimeEffectSource) -> nucleus.skia.RuntimeEffect?
    {
        if let existing = compiledEffects[handle], existing.isValid() {
            return existing
        }
        let sourceBytes = Array(source.sksl.utf8)
        let effect = nucleus.skia.makeRuntimeEffect(sourceBytes.span)
        guard effect.isValid() else { return nil }
        compiledEffects[handle] = effect
        return effect
    }

    /// Drop a compiled-program cache entry after the render owner drains its
    /// source store's eviction queue. No-op for an unknown handle.
    func evictCompiledEffect(_ handle: UInt64) {
        compiledEffects[handle] = nil
    }

    /// Drop a decoded-image cache entry after the render owner drains its
    /// source store's eviction queue, so the decoded GPU image does not outlive
    /// its source. No-op for an unknown handle.
    func evictDecodedImage(_ handle: UInt64) {
        imageResources.evict(handle)
    }

    /// Reclaim producer cache textures for layers no longer in the retained tree.
    func collectProducerGarbage(liveLayerIds: Set<UInt64>) {
        producer.retainOnly(liveLayerIds: liveLayerIds)
    }

    func takeProducerWorkStats() -> ProducerWorkStats {
        producer.drainStats()
    }

    /// Poll Graphite's internal submission completion and return the newest
    /// frame serial whose GPU-finished callback has run. This never waits.
    func pollCompletedSubmissionSerial() -> UInt64 {
        unsafe context.pollCompletedSubmissionSerial()
    }

    func takeCompletedSubmissionGpuElapsedNs(_ submissionSerial: UInt64) -> UInt64? {
        let elapsed = unsafe context.takeCompletedSubmissionGpuElapsedNs(submissionSerial)
        return elapsed == 0 ? nil : elapsed
    }

    /// Drop a detached output's persistent accumulator surface (a full output-sized
    /// GPU render target), so it does not leak for the process lifetime when an
    /// output is removed. No-op for an unknown output.
    func dropAccumulator(output: UInt64) {
        accumulators[output] = nil
        finalPass?.forget(output)
        previousLayerSnapshots[output] = nil
        submittedLayerSnapshots[output] = nil
    }

    /// Make the last GPU-submitted frame authoritative only after its presentation
    /// backend accepted the image. A failed atomic/WSI present must leave damage
    /// comparison anchored to the last image accepted for presentation.
    func commitSubmittedSnapshot(output: UInt64) {
        guard let submitted = submittedLayerSnapshots.removeValue(forKey: output) else { return }
        previousLayerSnapshots[output] = submitted
    }

    func discardSubmittedSnapshot(output: UInt64) {
        submittedLayerSnapshots[output] = nil
        // A rejected image may have overwritten the persistent accumulator.
        // Comparing the next plan to the accepted snapshot alone could
        // otherwise prove a false no-op when the client undoes the change.
        accumulators[output]?.invalidate()
    }

    /// Whether `planned` draws exactly what its output last presented: the
    /// accumulator holds a frame of its size and colors, and no layer the
    /// frame draws changed. Such a frame is neither recorded nor presented.
    func drawsNothingNew(_ planned: PlannedFrame) -> Bool {
        let output = planned.target.outputId
        let width = planned.target.pixelSize.width
        let height = planned.target.pixelSize.height
        guard !planned.plan.frame.fullDamage,
            let accumulator = accumulators[output],
            accumulator.holds(
                width: Int32(width), height: Int32(height), range: planned.compositionRange)
        else { return false }
        let damage = Self.planFrameDamage(
            plan: planned.plan, previous: previousLayerSnapshots[output],
            forceFull: false, width: width, height: height)
        return damage.bounds == nil && !damage.full
    }

    /// Take `planned`, which draws nothing new, as its output's presented
    /// frame: the next frame's damage compares against its layers.
    func adoptUnchangedFrame(_ planned: PlannedFrame) {
        previousLayerSnapshots[planned.target.outputId] = planned.plan.layerSnapshots
    }

    /// The output's persistent composited accumulator, for screencopy/screenshot
    /// readback. nil until the output has recorded a frame.
    func accumulator(for output: UInt64) -> OutputAccumulator? {
        accumulators[output]
    }

    private func ensureAccumulator(
        output: UInt64, width: Int32, height: Int32, range: ContentRange
    ) -> OutputAccumulator? {
        if let existing = accumulators[output] {
            return unsafe existing.ensure(
                recorder: recorder, width: width, height: height, range: range)
                ? existing : nil
        }
        guard
            let created = unsafe OutputAccumulator.create(
                recorder: recorder, outputId: output, width: width, height: height,
                range: range)
        else { return nil }
        accumulators[output] = created
        return created
    }

    @MainActor
    private func producePaintTextures(
        summary: FrameResourceSummary,
        target: RenderTarget,
        outputID: UInt64,
        resolver: any FrameResourceResolver
    ) -> [PlanTextureReference: nucleus.skia.Image] {
        var resolved: [PlanTextureReference: nucleus.skia.Image] = unsafe [:]
        var resolvedPaintImages: [UInt64: nucleus.skia.Image] = unsafe [:]
        var attemptedPaintImages: Set<UInt64> = []
        for request in summary.paintRequests {
            let handle = request.reference.handle
            guard
                let content = resolver.paintContent(
                    for: PaintContentHandle(raw: handle.raw))
            else {
                continue
            }

            let paintImages = unsafe Self.resolvePaintImages(
                content.imageDependencies,
                outputID: outputID,
                resolver: resolver,
                attempted: &attemptedPaintImages,
                resolved: &resolvedPaintImages)

            var imageDependencies = imageResources.dependencies(for: content.imageDependencies)
            if unsafe paintImages.values.contains(where: { unsafe $0.hasGainmap() }) {
                imageDependencies.headroom = target.headroom
            }
            let produced = unsafe producer.producePaintCommands(
                recorder: recorder,
                layerId: request.layerID,
                revision: handle.raw,
                imageDependencies: imageDependencies,
                commands: content.commands,
                payload: content.payload,
                authoredWidth: content.width,
                authoredHeight: content.height,
                contentWidth: pixelExtent(content.width * Float(target.fractionalScale)),
                contentHeight: pixelExtent(content.height * Float(target.fractionalScale)),
                range: paintRange(content),
                localDamage: request.localDamage,
                resolveImage: { unsafe paintImages[$0] },
                resolveEffect: resolvePaintEffect)
            if let produced,
                let image = unsafe registry.resolve(.renderer(produced))
            {
                unsafe resolved[request.reference] = unsafe image
            }
        }
        return unsafe resolved
    }

    @MainActor
    static func resolvePaintImages(
        _ handles: [UInt64],
        outputID: UInt64,
        resolver: any FrameResourceResolver,
        attempted: inout Set<UInt64>,
        resolved: inout [UInt64: nucleus.skia.Image]
    ) -> [UInt64: nucleus.skia.Image] {
        var images: [UInt64: nucleus.skia.Image] = unsafe [:]
        unsafe images.reserveCapacity(handles.count)
        for handle in handles {
            if attempted.insert(handle).inserted,
                let image = unsafe resolver.paintImage(
                    for: handle,
                    outputID: outputID)
            {
                unsafe resolved[handle] = unsafe image
            }
            if let image = unsafe resolved[handle] {
                unsafe images[handle] = unsafe image
            }
        }
        return unsafe images
    }

    private func produceShadowTextures(
        summary: FrameResourceSummary
    ) -> [UInt64: nucleus.skia.Image] {
        var resolved: [UInt64: nucleus.skia.Image] = unsafe [:]
        for material in summary.shadowMaterials {
            var color = nucleus.skia.Color()
            color.r = material.color.0
            color.g = material.color.1
            color.b = material.color.2
            color.a = material.color.3
            let decoration = ShadowDecoration(
                width: material.rasterWidth, height: material.rasterHeight,
                shapeRect: material.shapeRect, cornerRadii: material.cornerRadii,
                blurSigma: material.blurSigma, color: color)
            guard
                let handle = unsafe producer.produceShadow(
                    recorder: recorder, layerId: material.layerId,
                    revision: material.revision, shadow: decoration),
                let image = unsafe registry.resolve(.renderer(handle))
            else { continue }
            unsafe resolved[material.layerId] = unsafe image
        }
        return unsafe resolved
    }

    @MainActor
    static func resolveGenericTextures(
        summary: FrameResourceSummary,
        resolver: any FrameResourceResolver,
        into resolved: inout [PlanTextureReference: nucleus.skia.Image]
    ) {
        for reference in summary.textureReferences
        where unsafe resolved[reference] == nil {
            if reference.role == .paint { continue }
            if let image = unsafe resolver.texture(for: reference) {
                unsafe resolved[reference] = unsafe image
            }
        }
    }

    private func pixelExtent(_ value: Float) -> Int32 {
        if !value.isFinite || value <= 1 { return 1 }
        let rounded = value.rounded(.up)
        if rounded >= Float(Int32.max) { return Int32.max }
        return Int32(rounded)
    }

    /// The scanout surface is borrowed only for the synchronous recording and
    /// submission performed by `renderFrame`.
    /// What one output's frame composes: the tree, the output, and the
    /// composition filters that apply to it.
    struct FramePlanRequest {
        var tree: LayerTree
        var damage: [UInt64: DamageState]? = nil
        var target: RenderTarget
        var frame: FrameInfo
        var rootContexts: [ContextID] = [compositorContextId]
        var rootLayerIDs: [UInt64]? = nil
        var lockContexts: Set<ContextID>? = nil
        /// What the output's final pass converts with; nil presents the
        /// composition as it is.
        var colorPipeline: OutputColorPipeline? = nil
    }

    /// A frame planned before its target is acquired, so the presentation
    /// backend can prepare a target that holds the frame's colors.
    struct PlannedFrame {
        let target: RenderTarget
        let plan: FramePlan
        /// The colors the frame draws: extended when anything in it lies
        /// beyond sRGB.
        let contentRange: ContentRange
        /// What the output's final pass converts with; nil presents the
        /// composition as it is.
        var colorPipeline: OutputColorPipeline? = nil
        let planNs: UInt64

        /// The range the output composes in: half-float extended sRGB for an
        /// output its final pass converts, which carries every color and the
        /// headroom its dither needs; otherwise the frame's own colors.
        var compositionRange: ContentRange {
            colorPipeline == nil ? contentRange : .extended
        }
    }

    /// Plan one output's frame and find the range of colors it draws: a
    /// layer's own colors, paint content and the images it draws, which are
    /// known once decoded.
    @MainActor
    func planFrame(
        _ request: FramePlanRequest,
        resolver: any FrameResourceResolver
    ) -> PlannedFrame {
        let clock = ContinuousClock()
        let started = clock.now
        let plan = PresentationWalk.buildFramePlan(
            tree: request.tree,
            damage: request.damage,
            target: request.target,
            frame: request.frame,
            rootContexts: request.rootContexts,
            rootLayerIDs: request.rootLayerIDs,
            lockContexts: request.lockContexts
        )
        let extended =
            plan.needsExtendedRange
            || plan.resourceSummary.clientSurfaceIDs.contains {
                registry.isExtendedRange(.clientSurface($0))
            }
            || plan.resourceSummary.paintRequests.contains { paint in
                guard
                    let content = resolver.paintContent(
                        for: PaintContentHandle(raw: paint.reference.handle.raw))
                else { return false }
                return paintRange(content) == .extended
            }
        return PlannedFrame(
            target: request.target, plan: plan,
            contentRange: extended ? .extended : .standard,
            colorPipeline: request.colorPipeline,
            planNs: elapsedNanoseconds(started, clock.now))
    }

    /// Draw `plan` into an offscreen image the size of `target`, over
    /// transparency, resolving its resources as a frame does. Returns the
    /// image and the client surfaces whose pending acquires its submission
    /// must wait on; nil when no surface could be made.
    @MainActor
    func renderOffscreen(
        _ plan: FramePlan, target: RenderTarget, resolver: any FrameResourceResolver
    ) -> (image: nucleus.skia.Image, acquiredSurfaceIDs: [UInt64])? {
        let summary = plan.resourceSummary
        let acquired = summary.clientSurfaceIDs.filter {
            resolver.hasPendingAcquire(forClientSurfaceID: $0)
        }
        var resolved = unsafe producePaintTextures(
            summary: summary, target: target, outputID: target.outputId, resolver: resolver)
        let shadows = unsafe produceShadowTextures(summary: summary)
        unsafe Self.resolveGenericTextures(summary: summary, resolver: resolver, into: &resolved)
        let surface = unsafe recorder.makeOffscreenSurface(
            Int32(clamping: target.pixelSize.width), Int32(clamping: target.pixelSize.height),
            .standard)
        guard unsafe surface.isValid() else { return nil }
        let canvas = unsafe surface.getCanvas()
        var transparent = nucleus.skia.Color()
        transparent.a = 0
        unsafe canvas.clear(transparent)
        _ = unsafe FramePlanRenderer.composite(
            ops: plan.ops, onto: canvas,
            snapshot: { unsafe surface.snapshotImage() },
            resolveTexture: { unsafe resolved[$0] },
            resolveShadow: { unsafe shadows[$0] })
        return unsafe (surface.snapshotImage(), acquired)
    }

    /// Render a planned frame into `scanout`. The stable resolver is
    /// consulted only before recording; recording consumes the resolved snapshot
    /// without calling back into Swift ownership. `submit` receives the snapped
    /// recording and the client surfaces whose pending acquires it must wait on,
    /// and submits it under the target's contract.
    /// Returns nil if the accumulator could not be prepared.
    @MainActor
    func renderFrame(
        _ planned: PlannedFrame,
        scanout: nucleus.skia.Surface,
        resolver: any FrameResourceResolver,
        cursor: CursorComposition = .init(),
        copying: ((nucleus.skia.Image, _ damage: [FrameCopyRegion]?) -> Void)? = nil,
        submit: (
            _ recording: nucleus.skia.Recording,
            _ acquiredSurfaceIDs: [UInt64]
        ) -> nucleus.skia.SubmissionResult
    ) -> FrameRenderResult? {
        let clock = ContinuousClock()
        let totalStart = clock.now
        var phaseStart = totalStart
        let plan = planned.plan
        let target = planned.target
        var timings = RenderFrameTimings()
        timings.planNs = planned.planNs
        timings.resourceSummaryNs = plan.resourceSummaryConstructionNs

        phaseStart = clock.now
        let summary = plan.resourceSummary
        // Resolve the complete summary before recording. Ordered unique
        // references guarantee that missing resources are attempted only once.
        var resolved = unsafe producePaintTextures(
            summary: summary,
            target: target,
            outputID: target.outputId,
            resolver: resolver)
        let resolvedShadows = unsafe produceShadowTextures(summary: summary)
        unsafe Self.resolveGenericTextures(
            summary: summary,
            resolver: resolver,
            into: &resolved)
        timings.resolveNs = elapsedNanoseconds(phaseStart, clock.now)

        phaseStart = clock.now
        guard
            let accumulator = ensureAccumulator(
                output: target.outputId,
                width: Int32(target.pixelSize.width),
                height: Int32(target.pixelSize.height),
                range: planned.compositionRange)
        else {
            return nil
        }
        timings.accumulatorNs = elapsedNanoseconds(phaseStart, clock.now)

        phaseStart = clock.now
        let previous = previousLayerSnapshots[target.outputId]
        let damage = Self.planFrameDamage(
            plan: plan, previous: previous,
            forceFull: plan.frame.fullDamage || accumulator.needsFullRedraw,
            width: target.pixelSize.width,
            height: target.pixelSize.height, cursorDamage: cursor.damage)
        plan.frame.fullDamage = damage.full
        plan.frame.damageBounds = damage.bounds.map(planRectFromDamageRect)
        for rect in damage.rects { plan.appendDamageRect(planRectFromDamageRect(rect)) }
        timings.damageNs = elapsedNanoseconds(phaseStart, clock.now)

        recording = true
        defer { recording = false }

        phaseStart = clock.now
        let canvas = unsafe accumulator.canvas
        let shouldComposite = damage.full || damage.bounds != nil
        let contributions = plan.contributions.compactMap { view -> FrameContribution? in
            let reference = PlanTextureReference(
                role: .content, handle: TextureHandle(raw: view.clientSurfaceID))
            guard unsafe resolved[reference] != nil else { return nil }
            var result = view
            if !shouldComposite { result.path = .retained }
            return result
        }
        // Only the ordered resource set needs deduplication. Each
        // appearance survives independently for visibility and timing.
        let sampled = Set(contributions.filter { $0.path == .sampled }.map(\.clientSurfaceID))
        let referencedSurfaceIDs = summary.clientSurfaceIDs.filter { sampled.contains($0) }
        let acquiredSurfaceIDs = referencedSurfaceIDs.filter {
            resolver.hasPendingAcquire(forClientSurfaceID: $0)
        }
        if let bounds = damage.bounds, !damage.full {
            unsafe canvas.save()
            unsafe canvas.clipRect(
                FramePlanRenderer.rectF(planRectFromDamageRect(bounds)),
                false)
        }
        if shouldComposite {
            var bg = nucleus.skia.Color()
            bg.a = 1  // opaque black
            unsafe canvas.clear(bg)
        }

        // Execute one ordered command stream. A backdrop snapshots exactly the
        // content preceding it, then later chrome/content naturally draws above.
        let (drawn, backdropDraws) = unsafe FramePlanRenderer.composite(
            ops: shouldComposite ? plan.ops : [], onto: canvas,
            snapshot: { unsafe accumulator.snapshotImage() },
            resolveTexture: { unsafe resolved[$0] },
            resolveShadow: { layerId in unsafe resolvedShadows[layerId] })
        if damage.full { accumulator.markRedrawn() }
        if damage.bounds != nil, !damage.full { unsafe canvas.restore() }
        timings.compositeNs = elapsedNanoseconds(phaseStart, clock.now)

        // Present the composited accumulator into the scanout surface,
        // through the output's final pass when it has one.
        phaseStart = clock.now
        let presented: Bool
        if let colorPipeline = planned.colorPipeline {
            // Blend in working space before color conversion. The retained
            // accumulator must stay cursor-free for later frames and copies.
            var input = unsafe accumulator.snapshotImage()
            if let image = cursor.image {
                let composite = unsafe recorder.makeOffscreenSurface(
                    Int32(target.pixelSize.width), Int32(target.pixelSize.height),
                    planned.compositionRange.surfaceRange)
                guard unsafe composite.isValid(), unsafe accumulator.present(onto: composite),
                    unsafe image.overlay.draw(
                        onto: composite, recorder: recorder,
                        source: nil, sourceWidth: composite.width(),
                        sourceHeight: composite.height())
                else { return nil }
                unsafe input = composite.snapshotImage()
            }
            if finalPass == nil { finalPass = unsafe FinalPass(recorder: recorder) }
            presented =
                unsafe finalPass?.draw(
                    input, onto: scanout, outputID: target.outputId,
                    pipeline: colorPipeline) ?? false
        } else {
            presented = unsafe accumulator.present(onto: scanout)
            if presented, let image = cursor.image {
                guard
                    unsafe image.overlay.draw(
                        onto: scanout, recorder: recorder, source: nil,
                        sourceWidth: scanout.width(), sourceHeight: scanout.height())
                else { return nil }
            }
        }
        // Copies of the composed frame draw in the same recording, knowing
        // what the frame changed.
        if presented, let copying = unsafe copying {
            let changed: [FrameCopyRegion]? =
                damage.full
                ? nil
                : damage.rects.map {
                    FrameCopyRegion(
                        x: $0.x, y: $0.y, width: Int32(clamping: $0.width),
                        height: Int32(clamping: $0.height))
                }
            unsafe copying(accumulator.snapshotImage(), changed)
        }
        timings.blitNs = elapsedNanoseconds(phaseStart, clock.now)
        guard presented else {
            timings.totalNs = elapsedNanoseconds(totalStart, clock.now)
            return FrameRenderResult(
                operationCount: plan.ops.count,
                opsDrawn: drawn, backdropDraws: backdropDraws,
                presented: false, submitted: false,
                fullDamage: damage.full, damageRectCount: damage.rects.count,
                damagePixelCount: damage.bounds.map {
                    UInt64($0.width) * UInt64($0.height)
                } ?? 0,
                acquireWaitCount: acquiredSurfaceIDs.count,
                acquiredSurfaceIDs: acquiredSurfaceIDs,
                referencedSurfaceIDs: referencedSurfaceIDs,
                uniqueTextureCount: summary.textureReferences.count,
                paintRequestCount: summary.paintRequests.count,
                shadowMaterialCount: summary.shadowMaterials.count,
                backdropBlurRegionCount: summary.backdropBlurRegions.count,
                callbackDuringRecord: sawCallbackWhileRecording,
                submissionResult: nil,
                timings: timings)
        }

        // Submission is pure C++ beneath the backend — no Swift callback fires
        // from Graphite. The backend submits under the target's contract: a
        // swapchain presents, DRM signals the fence KMS waits on, and an
        // offscreen target signals nothing.
        phaseStart = clock.now
        let recordingHandle = unsafe recorder.snapRecording()
        timings.frameSnapNs = elapsedNanoseconds(phaseStart, clock.now)
        phaseStart = clock.now
        let submissionResult = unsafe submit(recordingHandle, acquiredSurfaceIDs)
        timings.submitNs = elapsedNanoseconds(phaseStart, clock.now)

        let submitted = submissionResult.isOk()
        if presented && submitted {
            submittedLayerSnapshots[target.outputId] = plan.layerSnapshots
        }
        timings.totalNs = elapsedNanoseconds(totalStart, clock.now)
        return FrameRenderResult(
            operationCount: plan.ops.count,
            opsDrawn: drawn, backdropDraws: backdropDraws, presented: presented,
            submitted: submitted,
            fullDamage: damage.full, damageRectCount: damage.rects.count,
            damagePixelCount: damage.bounds.map {
                UInt64($0.width) * UInt64($0.height)
            } ?? 0,
            acquireWaitCount: acquiredSurfaceIDs.count,
            acquiredSurfaceIDs: acquiredSurfaceIDs,
            referencedSurfaceIDs: referencedSurfaceIDs,
            uniqueTextureCount: summary.textureReferences.count,
            paintRequestCount: summary.paintRequests.count,
            shadowMaterialCount: summary.shadowMaterials.count,
            backdropBlurRegionCount: summary.backdropBlurRegions.count,
            callbackDuringRecord: sawCallbackWhileRecording,
            submissionResult: submissionResult,
            timings: timings, contributions: contributions)
    }

    struct FrameDamage {
        var rects: [PhysicalRect]
        var bounds: PhysicalRect?
        var full: Bool
    }

    static func planFrameDamage(
        plan: FramePlan, previous: [LayerAppearance: LayerFrameSnapshot]?,
        forceFull: Bool, width: UInt32, height: UInt32, cursorDamage: [FrameCopyRegion] = []
    ) -> FrameDamage {
        let fullRect = PhysicalRect(x: 0, y: 0, width: width, height: height)
        guard !forceFull, let previous else {
            return FrameDamage(rects: [fullRect], bounds: fullRect, full: true)
        }
        let accumulator = DamageAccumulator()
        let allIDs = Set(previous.keys).union(plan.layerSnapshots.keys)
        var structural = false
        for id in allIDs {
            let old = previous[id]
            let new = plan.layerSnapshots[id]
            // A structural change damages the frame that makes it: the
            // previous frame's already drew its own.
            structural = structural || new?.structural == true
            // A Wayland surface deliberately retains one stable texture handle
            // across buffer generations. Its geometry/signature can therefore be
            // unchanged while the sampled pixels are new; the render-model content
            // damage bit is the authoritative invalidation for that commit.
            if old != new || new?.contentDamaged == true {
                let canUseLocalizedContentDamage =
                    old?.rect == new?.rect
                    && old?.compositeSignature == new?.compositeSignature
                    && old?.structural == false
                    && new?.structural == false
                    && new?.contentDamaged == true
                if canUseLocalizedContentDamage,
                    let localized = new?.localizedContentDamage
                {
                    accumulator.addRect(localized)
                } else {
                    if let old { accumulator.addRect(old.rect) }
                    if let new { accumulator.addRect(new.rect) }
                }
            }
        }
        if structural {
            for snapshot in previous.values { accumulator.addRect(snapshot.rect) }
            for snapshot in plan.layerSnapshots.values { accumulator.addRect(snapshot.rect) }
        }
        let blurRegions: [PhysicalRect] = plan.resourceSummary.backdropBlurRegions.map {
            let rect = $0
            return PhysicalRect(
                x: Int32(rect.x.rounded(.down)), y: Int32(rect.y.rounded(.down)),
                width: UInt32(max(0, (rect.x + rect.w).rounded(.up) - rect.x.rounded(.down))),
                height: UInt32(max(0, (rect.y + rect.h).rounded(.up) - rect.y.rounded(.down))))
        }
        reconcileBackdropBlurDamage(accumulator, blurRegions)
        // A cursor is above the backdrops. Its motion cannot change a
        // blur input, even where the image overlaps the blur region.
        for rect in cursorDamage {
            accumulator.addRect(
                PhysicalRect(
                    x: rect.x, y: rect.y,
                    width: UInt32(clamping: rect.width), height: UInt32(clamping: rect.height)))
        }
        let rects = accumulator.rects.compactMap { clampDamageRectToTarget($0, width, height) }
        let bounds = DamageAccumulatorBounds.bounds(rects)
        let full = bounds.map { damageBoundsCoverTarget($0, width, height) } ?? false
        return FrameDamage(
            rects: full ? [fullRect] : rects, bounds: full ? fullRect : bounds, full: full)
    }
}

private enum DamageAccumulatorBounds {
    static func bounds(_ rects: [PhysicalRect]) -> PhysicalRect? {
        guard let first = rects.first else { return nil }
        var left = Int64(first.x)
        var top = Int64(first.y)
        var right = left + Int64(first.width)
        var bottom = top + Int64(first.height)
        for rect in rects.dropFirst() {
            left = min(left, Int64(rect.x))
            top = min(top, Int64(rect.y))
            right = max(right, Int64(rect.x) + Int64(rect.width))
            bottom = max(bottom, Int64(rect.y) + Int64(rect.height))
        }
        return PhysicalRect(
            x: Int32(left), y: Int32(top),
            width: UInt32(right - left), height: UInt32(bottom - top))
    }
}
