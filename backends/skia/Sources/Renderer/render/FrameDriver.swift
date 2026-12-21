internal import NucleusGraphics
internal import FramePlanning
internal import NucleusRendering
import NucleusDiagnostics
internal import RenderModel
import SkiaGraphiteBridge
internal import TimeConversion
import Tracy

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
    /// From the start of recording until the frame went to its display.
    package var recordToOfferNs: UInt64 = 0
    /// Pipelines Graphite compiled while recording the frame, which the
    /// frame's snap waited on.
    package var compiledPipelines: UInt64 = 0
    package var timings = RenderFrameTimings()

    package init() {}
}

func elapsedNanoseconds(
    _ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant
) -> UInt64 {
    saturatingNanoseconds(start.duration(to: end))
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

/// Owns the per-frame GPU state — the Graphite context + recorder, the texture
/// registry/producer, and per-output accumulators — and renders one frame.
/// It belongs to its core's owner, with the surfaces and cached C++ RAII
/// values it holds; `shutdown` drains work before context teardown.
///
/// Everything drawn or uploaded through the recorder is recorded, and reaches
/// the GPU only when the recording that carries it is submitted. The driver
/// alone turns what was recorded into a recording, through `submitRecording`
/// or `discardRecording`, and tells every owner of recorded content what
/// became of it: a texture whose recording is discarded was never filled, so
/// its owner forgets it and fills another.
@safe final class FrameDriver {
    var scene = CompiledScene()
    let resourceHost: SwiftResourceHost
    let context: nucleus.skia.GraphiteContext
    /// Records draws, uploads and surfaces. Only the driver snaps it.
    let recorder: nucleus.skia.Recorder
    let registry = TextureRegistry()
    /// Snapshot textures of `registry` that nothing shows any more. They
    /// belong to this driver: one that retires after the context was
    /// replaced names nothing in the next driver's registry.
    let retiredSnapshots = RetiredTextures()
    let producer: TextureProducer
    private var accumulators: [UInt64: OutputAccumulator] = [:]
    /// The outputs whose accumulators were drawn into since the last
    /// recording was settled.
    private var unsubmittedAccumulators: Set<UInt64> = []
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
    /// The pointer image composed into frames and drawn over captures.
    private var cursorTexture: CursorTexture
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
            decodeQueue: ImageDecodeQueue(wakeSink: wakeSink))
        self.producer = TextureProducer(registry: registry)
        self.cursorTexture = unsafe CursorTexture(recorder: recorder)
    }

    /// Drop GPU-backed images before the context tears down (lifetime invariant).
    func shutdown() {
        imageResources.shutdown()
        registry.clear()
        compiledEffects.removeAll()
        finalPass = nil
        cursorTexture.discard()
        accumulators.removeAll()
    }

    /// Draw `cursor` over a copy of `source` scaled into `surface`, in the
    /// recording being made; see `CursorTexture.draw`.
    func drawCursor(
        _ cursor: OutputCursor, onto surface: nucleus.skia.Surface, source: FrameCopyRegion?,
        sourceWidth: Int32, sourceHeight: Int32
    ) -> Bool {
        unsafe cursorTexture.draw(
            cursor, onto: surface, source: source,
            sourceWidth: sourceWidth, sourceHeight: sourceHeight)
    }

    // MARK: - Recordings

    /// Make everything recorded since the last recording into one and give
    /// it to `submit`. Returns what `submit` returned, or nil when the
    /// recorder had no valid recording to give it. The recording counts as
    /// submitted when that result is ok; otherwise it is discarded.
    func submitRecording(
        _ submit: (nucleus.skia.Recording) -> nucleus.skia.SubmissionResult
    ) -> nucleus.skia.SubmissionResult? {
        let recording = unsafe recorder.snapRecording()
        guard unsafe recording.isValid() else {
            settleRecording(submitted: false)
            return nil
        }
        let result = unsafe submit(recording)
        settleRecording(submitted: result.isOk())
        return result
    }

    /// Drop everything recorded since the last recording: it draws into a
    /// target that will not be shown, or it could not be completed.
    func discardRecording() {
        _ = unsafe recorder.snapRecording()
        settleRecording(submitted: false)
    }

    /// Tell each owner of recorded content what became of the recording
    /// that carried it. A submitted recording fills its textures. A
    /// discarded one fills none, so what it was to fill is forgotten and
    /// made again: decoded images are uploaded again, paint and shadows are
    /// rasterized again, the final pass and the pointer are rebuilt, and
    /// the accumulators it drew into are redrawn in full.
    private func settleRecording(submitted: Bool) {
        if submitted {
            imageResources.recordingSubmitted()
            producer.recordingSubmitted()
        } else {
            imageResources.recordingDiscarded()
            producer.recordingDiscarded()
            finalPass = nil
            cursorTexture.discard()
            for output in unsubmittedAccumulators {
                accumulators[output]?.invalidate()
            }
        }
        unsubmittedAccumulators.removeAll(keepingCapacity: true)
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

    /// Resolve a paint command's effect handle to a compiled program, compiling
    /// and caching on first use. Mirrors `resolvePaintImage`.
    func resolvePaintEffect(_ handle: UInt64) -> nucleus.skia.RuntimeEffect? {
        guard let source = resourceHost.runtimeEffects.source(handle) else { return nil }
        return compiledEffect(handle: handle, source: source)
    }

    func compiledEffect(handle: UInt64, source: RuntimeEffectSource) -> nucleus.skia.RuntimeEffect?
    {
        if let existing = compiledEffects[handle] {
            return existing.isValid() ? existing : nil
        }
        let compile = Trace.beginZone("renderer.runtime_effect_compile")
        defer { compile.end() }
        let sourceBytes = Array(source.sksl.utf8)
        let effect = nucleus.skia.makeRuntimeEffect(sourceBytes.span)
        compiledEffects[handle] = effect
        guard effect.isValid() else { return nil }
        return effect
    }

    /// Drop a compiled-program cache entry after the render owner drains its
    /// source store's eviction queue. No-op for an unknown handle.
    func evictCompiledEffect(_ handle: UInt64) {
        compiledEffects[handle] = nil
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
        producer.dropShadows(outputID: output)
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
        let damage = FrameDamage.plan(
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

    private func resolveTextures(
        summary: FrameResourceSummary, target: RenderTarget, resolver: any FrameResourceResolver
    ) -> (
        textures: [PlanTextureReference: nucleus.skia.Image], shadows: [UInt64: nucleus.skia.Image]
    ) {
        unsafe FrameTexturePass(recorder: recorder, producer: producer).resolve(
            summary: summary, target: target, resolver: resolver,
            dependencies: imageResources.dependencies, paintRange: paintRange,
            resolvePaintEffect: resolvePaintEffect)
    }

    /// What one output's frame composes: the tree, the output, and the
    /// composition filters that apply to it.
    struct FramePlanRequest {
        var snapshot: RenderSnapshot
        var damage: [UInt64: DamageState]? = nil
        var target: RenderTarget
        var frame: FrameInfo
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
    /// known once decoded. `provideClientContent` gets the client surfaces
    /// the plan reads before their images are looked at.
    func planFrame(
        _ request: FramePlanRequest,
        resolver: any FrameResourceResolver,
        provideClientContent: ([UInt64]) -> Void = { _ in }
    ) -> PlannedFrame {
        let clock = ContinuousClock()
        let started = clock.now
        let output = request.target.outputId
        let updated = scene.update(request.snapshot, paints: resourceHost.paintContents)
        if Trace.enabled { Trace.plot("swift.renderer.scene.compiled", UInt64(updated)) }
        let mutations = resourceHost.images.takeMutations()
        imageResources.apply(mutations)
        for id in scene.affected(by: mutations) { producer.evictPaint(layerId: id) }
        let plan = scene.buildFramePlan(
            damage: request.damage,
            target: request.target,
            frame: request.frame,
            rootContexts: request.snapshot.rootContexts[output] ?? [compositorContextId],
            rootLayerIDs: request.snapshot.rootLayers[output],
            lockContexts: request.snapshot.allowedContexts(on: output),
            sampleTime: { saturatingNanoseconds(started.duration(to: clock.now)) }
        )
        provideClientContent(plan.resourceSummary.clientSurfaceIDs)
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
    func renderOffscreen(
        _ plan: FramePlan, target: RenderTarget, resolver: any FrameResourceResolver
    ) -> (image: nucleus.skia.Image, acquiredSurfaceIDs: [UInt64])? {
        let summary = plan.resourceSummary
        let acquired = summary.clientSurfaceIDs.filter {
            resolver.hasPendingAcquire(forClientSurfaceID: $0)
        }
        let (resolved, shadows) = unsafe resolveTextures(
            summary: summary, target: target, resolver: resolver)
        let surface = unsafe recorder.makeOffscreenSurface(
            Int32(clamping: target.pixelSize.width), Int32(clamping: target.pixelSize.height),
            .standard)
        guard unsafe surface.isValid() else { return nil }
        let canvas = unsafe surface.getCanvas()
        var transparent = nucleus.skia.Color()
        transparent.a = 0
        unsafe canvas.clear(transparent)
        _ = unsafe FramePlanRenderer.composite(
            ops: plan.ops, onto: surface,
            resolveTexture: { unsafe resolved[$0] },
            resolveShadow: { unsafe shadows[$0] })
        return unsafe (surface.imageView(), acquired)
    }

    /// Render a planned frame into `scanout`. The stable resolver is
    /// consulted only before recording; recording consumes the resolved snapshot
    /// without calling back into Swift ownership. `submit` receives the snapped
    /// recording and the client surfaces whose pending acquires it must wait on,
    /// and submits it under the target's contract.
    /// Returns nil if the accumulator could not be prepared. A frame that is
    /// not submitted, for any reason, has discarded what it recorded by the
    /// time this returns.
    func renderFrame(
        _ planned: PlannedFrame,
        scanout: nucleus.skia.Surface,
        resolver: any FrameResourceResolver,
        cursor: CursorComposition = .init(),
        finalPassTarget: FinalPassHistory.Target? = nil,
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
        let (resolved, resolvedShadows) = unsafe resolveTextures(
            summary: summary, target: target, resolver: resolver)
        timings.resolveNs = elapsedNanoseconds(phaseStart, clock.now)

        phaseStart = clock.now
        guard
            let accumulator = ensureAccumulator(
                output: target.outputId,
                width: Int32(target.pixelSize.width),
                height: Int32(target.pixelSize.height),
                range: planned.compositionRange)
        else {
            discardRecording()
            return nil
        }
        unsubmittedAccumulators.insert(target.outputId)
        timings.accumulatorNs = elapsedNanoseconds(phaseStart, clock.now)

        phaseStart = clock.now
        let previous = previousLayerSnapshots[target.outputId]
        let damage = plan.prepareDamage(
            previous: previous, preservesContents: !accumulator.needsFullRedraw,
            cursorDamage: cursor.damage)
        timings.damageNs = elapsedNanoseconds(phaseStart, clock.now)

        recording = true
        defer { recording = false }

        phaseStart = clock.now
        let shouldComposite = damage.full || damage.bounds != nil
        let contributions = plan.contributions.compactMap { view -> FrameContribution? in
            let reference = PlanTextureReference(
                role: .content, handle: PlanTextureHandle(raw: view.clientSurfaceID))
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
        var background = nucleus.skia.Color()
        background.a = 1
        let (drawn, backdropDraws) = unsafe accumulator.composite(
            plan: plan, damage: damage, background: background,
            textures: resolved, shadows: resolvedShadows)
        timings.compositeNs = elapsedNanoseconds(phaseStart, clock.now)

        // Present the composited accumulator into the scanout surface,
        // through the output's final pass when it has one.
        phaseStart = clock.now
        let presented: Bool
        let repair = finalPassTarget?.begin(
            pipeline: planned.colorPipeline,
            damage: damage.full
                ? nil
                : damage.bounds.map {
                    Region(
                        RegionRect(
                            x: $0.x, y: $0.y, width: Int32($0.width), height: Int32($0.height)))
                } ?? Region())
        if let colorPipeline = planned.colorPipeline {
            if Trace.enabled {
                let pixels =
                    repair.map { UInt64($0.width) * UInt64($0.height) }
                    ?? UInt64(target.pixelSize.width) * UInt64(target.pixelSize.height)
                Trace.plot("swift.nucleus.renderer.final_pass_pixels", pixels)
            }
            // Blend in working space before color conversion. The retained
            // accumulator must stay cursor-free for later frames and copies.
            let input: nucleus.skia.Image
            if let image = cursor.image {
                let composite = unsafe recorder.makeOffscreenSurface(
                    Int32(target.pixelSize.width), Int32(target.pixelSize.height),
                    planned.compositionRange.surfaceRange)
                guard unsafe composite.isValid(), unsafe accumulator.present(onto: composite),
                    unsafe drawCursor(
                        image, onto: composite, source: nil,
                        sourceWidth: composite.width(), sourceHeight: composite.height())
                else {
                    discardRecording()
                    return nil
                }
                unsafe input = composite.imageView()
            } else {
                unsafe input = accumulator.presentationImage()
            }
            if finalPass == nil { finalPass = unsafe FinalPass(recorder: recorder) }
            presented =
                unsafe finalPass?.draw(
                    input, onto: scanout, outputID: target.outputId,
                    pipeline: colorPipeline, repair: repair) ?? false
        } else {
            presented = unsafe accumulator.present(onto: scanout)
            if presented, let image = cursor.image {
                guard
                    unsafe drawCursor(
                        image, onto: scanout, source: nil,
                        sourceWidth: scanout.width(), sourceHeight: scanout.height())
                else {
                    discardRecording()
                    return nil
                }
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
            discardRecording()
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
        settleRecording(submitted: submitted)
        if presented && submitted {
            finalPassTarget?.submitted()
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
}
