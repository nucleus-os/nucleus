internal import NucleusGraphics
internal import FramePlanning
internal import NucleusRendering
import NucleusDiagnostics
internal import RenderModel
import SkiaGraphiteBridge
internal import TimeConversion
import Tracy

// One output's frame, in three steps. Preparation decides everything on the CPU:
// a draft walks the scene and plans what to repair of what the output's
// composition holds, and `FrameDraft.prepared` settles its colors. `encode` turns a prepared frame
// into a recording for one target: it resolves each texture, composites onto the
// output's accumulator and converts into the target. `submit` gives the recording
// to the GPU through the C++ façade.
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

/// One render pass of a frame's submission: the area it covered and how long
/// the GPU spent on it once the pass before it was done.
package struct RenderPassTime: Sendable, Equatable {
    package let context: UInt64
    package let recording: UInt64
    package let serial: UInt64
    package let pass: UInt32
    package let resource: UInt64
    package var width: UInt32
    package var height: UInt32
    package var elapsedNs: UInt64
}

/// Surface lifetimes bound to the frame's destinations when observing
/// Vulkan passes. Zero means no binding. Copies have independent owners.
package struct FrameAttachments: Sendable, Equatable {
    package var composition: UInt64 = 0
    package var target: UInt64 = 0
    package var pointerBlend: UInt64 = 0
    package var retained: UInt64 = 0
}

package struct RenderFrameTelemetry: Sendable, Equatable {
    package var attachments: FrameAttachments?
    package var vulkanContextID: UInt64 = 0
    package var outputID: UInt64 = 0
    package var frameSerial: UInt64 = 0
    /// The operations of the whole plan, and those the frame drew.
    package var operationCount: UInt64 = 0
    package var drawnOperationCount: UInt64 = 0
    package var clearPixels: UInt64 = 0
    package var drawPixels: UInt64 = 0
    package var skippedDrawPixels: UInt64 = 0
    package var groupReadPixels: UInt64 = 0
    package var groupWritePixels: UInt64 = 0
    package var groupBytes: UInt64 = 0
    /// The passes that composed the frame and took it to its target and
    /// copies, and their logical intermediate coverage in bytes.
    package var passCount: UInt64 = 0
    package var intermediateBytes: UInt64 = 0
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
    /// Paintings drawn where they are shown, with no texture of their own.
    package var paintInPlaceCount: UInt64 = 0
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

/// A frame drawn into its target, which no GPU has been given yet. The driver
/// submits it with `submit` or drops it with `discardRecording`, before it
/// encodes another.
@safe struct EncodedFrame {
    let recording: nucleus.skia.Recording
    /// The client surfaces whose acquire the submission must wait on.
    let acquiredSurfaceIDs: [UInt64]
    let referencedSurfaceIDs: [UInt64]
    let contributions: [FrameContribution]
    let opsDrawn: Int
    let backdropDraws: Int
    var timings: RenderFrameTimings
    fileprivate let outputID: UInt64
    fileprivate let layers: [LayerAppearance: DrawnAppearance]
    /// What differs from the frame before; nil when all of it may.
    let changed: Region?
    /// What was written into the target; nil when it was drawn whole.
    let written: Region?
    fileprivate let finalPassTarget: FinalPassHistory.Target?
    /// How the scene was drawn, over what the image it was drawn into lacked.
    let scene: FrameGraph.Scene
    /// Every pass of the recording.
    let graph: FrameGraph
    /// The copies whose passes could not all be drawn. What the recording
    /// holds of them is worth nothing.
    let failedCopies: Set<UInt64>
    let attachments: FrameAttachments?
}

/// The destination of a copy, what is drawn into it, and the pointer over
/// that.
@safe struct FrameCopyTarget {
    let copy: FrameGraph.Copy
    let surface: nucleus.skia.Surface
    let cursor: OutputCursor?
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
    private let timesPasses: Bool
    /// Records draws, uploads and surfaces. Only the driver snaps it.
    let recorder: nucleus.skia.Recorder
    let registry = TextureRegistry()
    /// Snapshot textures of `registry` that nothing shows any more. They
    /// belong to this driver: one that retires after the context was
    /// replaced names nothing in the next driver's registry.
    let retiredSnapshots = RetiredTextures()
    let producer: TextureProducer
    private var accumulators: [UInt64: OutputAccumulator] = [:]
    let retainedGroup = RetainedGroup()
    /// What the display's images hold together, for each output whose frames
    /// are drawn into them. None of these has an accumulator.
    private var directStates: [UInt64: AccumulatorState] = [:]
    /// The outputs whose composition was drawn into since the last recording
    /// was settled.
    private var unsubmittedCompositions: Set<UInt64> = []
    private var previousLayerSnapshots: [UInt64: [LayerAppearance: DrawnAppearance]] = [:]
    private var submittedLayerSnapshots: [UInt64: [LayerAppearance: DrawnAppearance]] = [:]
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
    /// What was last known to change about each output's composition, by a
    /// count no two changes share.
    private var historyGenerations: [UInt64: UInt64] = [:]
    private var historyChanges: UInt64 = 0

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
        // Pass timestamps change the command stream. Ordinary system traces
        // and Tracy captures leave it alone, including after device recovery.
        #if canImport(Glibc)
        if Trace.enabled, let requested = unsafe getenv("NUCLEUS_TRACE_PASSES"),
            unsafe String(cString: requested) == "1"
        {
            timesPasses = unsafe context.timeRenderPasses()
        } else {
            timesPasses = false
        }
        #else
        timesPasses = false
        #endif
    }

    /// Drop GPU-backed images before the context tears down (lifetime invariant).
    func shutdown() {
        imageResources.shutdown()
        registry.clear()
        compiledEffects.removeAll()
        finalPass = nil
        cursorTexture.discard()
        accumulators.removeAll()
        retainedGroup.discard()
        directStates.removeAll()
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
        retainedGroup.settle(submitted: submitted)
        if submitted {
            imageResources.recordingSubmitted()
            producer.recordingSubmitted()
        } else {
            imageResources.recordingDiscarded()
            producer.recordingDiscarded()
            finalPass = nil
            cursorTexture.discard()
            for output in unsubmittedCompositions {
                accumulators[output]?.invalidate()
                directStates[output]?.invalidate()
                noteHistoryChange(output)
            }
        }
        unsubmittedCompositions.removeAll(keepingCapacity: true)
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

    /// The passes the GPU drew for a completed submission, in order; empty
    /// unless pass timing was enabled. Read them before its elapsed time.
    func completedSubmissionPassTimes(_ submissionSerial: UInt64) -> [RenderPassTime] {
        guard timesPasses else { return [] }
        // The bridge times no submission of more passes than this.
        var times = [nucleus.skia.RenderPassTime](repeating: .init(), count: 64)
        var destination = times.mutableSpan
        let count = unsafe context.completedSubmissionPassTimes(submissionSerial, &destination)
        return times.prefix(Int(count)).map {
            RenderPassTime(
                context: $0.context, recording: $0.recording, serial: $0.serial, pass: $0.pass,
                resource: $0.resource, width: $0.width, height: $0.height, elapsedNs: $0.elapsedNs)
        }
    }

    func takeCompletedSubmissionGpuElapsedNs(_ submissionSerial: UInt64) -> UInt64? {
        let elapsed = unsafe context.takeCompletedSubmissionGpuElapsedNs(submissionSerial)
        return elapsed == 0 ? nil : elapsed
    }

    /// Drop a detached output's persistent accumulator surface (a full output-sized
    /// GPU render target), so it does not leak for the process lifetime when an
    /// output is removed. No-op for an unknown output.
    func dropAccumulator(output: UInt64) {
        retainedGroup.discard(output: output)
        producer.dropOutput(output)
        accumulators[output] = nil
        directStates[output] = nil
        finalPass?.forget(output)
        previousLayerSnapshots[output] = nil
        submittedLayerSnapshots[output] = nil
        historyGenerations[output] = nil
    }

    /// Make the last GPU-submitted frame authoritative only after its presentation
    /// backend accepted the image. A failed atomic/WSI present must leave damage
    /// comparison anchored to the last image accepted for presentation.
    func commitSubmittedSnapshot(output: UInt64) {
        guard let submitted = submittedLayerSnapshots.removeValue(forKey: output) else { return }
        previousLayerSnapshots[output] = submitted
        noteHistoryChange(output)
    }

    func discardSubmittedSnapshot(output: UInt64) {
        retainedGroup.discard(output: output)
        submittedLayerSnapshots[output] = nil
        // A rejected image may have overwritten the composition.
        // Comparing the next plan to the accepted snapshot alone could
        // otherwise prove a false no-op when the client undoes the change.
        accumulators[output]?.invalidate()
        directStates[output]?.invalidate()
        noteHistoryChange(output)
    }

    private func noteHistoryChange(_ output: UInt64) {
        historyChanges &+= 1
        historyGenerations[output] = historyChanges
    }

    func historyGeneration(output: UInt64) -> UInt64 { historyGenerations[output] ?? 0 }

    /// What `output`'s composition holds for its next frame to build on.
    func compositionHistory(output: UInt64) -> CompositionHistory {
        var history = CompositionHistory(generation: historyGeneration(output: output))
        history.layers = previousLayerSnapshots[output]
        history.isKept = accumulators[output] != nil
        history.isHeld = accumulators[output]?.isHeld ?? false
        if let state = accumulators[output]?.state ?? directStates[output] {
            history.width = state.width
            history.height = state.height
            history.range = state.range
            history.isIntact = !state.needsFullRedraw
        }
        return history
    }

    /// Take `frame`, which draws nothing new, as its output's presented
    /// frame: the next frame's damage compares against its layers.
    func adoptUnchangedFrame(_ frame: PreparedFrame) {
        previousLayerSnapshots[frame.outputID] = frame.plan.drawn
        noteHistoryChange(frame.outputID)
    }

    /// The output's persistent composited accumulator, for screencopy/screenshot
    /// readback. nil until the output has recorded a frame.
    func accumulator(for output: UInt64) -> OutputAccumulator? {
        accumulators[output]
    }

    /// Whether `output`'s last frame was drawn into the display's image.
    func drawsDirectly(_ output: UInt64) -> Bool { directStates[output] != nil }

    /// Have `frame` drawn into the display's image, and let go of the image
    /// the output kept. Returns false when the frame repairs what the images
    /// no longer hold.
    private func beginDirect(_ frame: PreparedFrame) -> Bool {
        let output = frame.outputID
        let width = Int32(clamping: frame.target.pixelSize.width)
        let height = Int32(clamping: frame.target.pixelSize.height)
        var state =
            directStates[output] ?? accumulators[output]?.state
            ?? AccumulatorState(width: width, height: height, range: frame.compositionRange)
        _ = state.resize(width: width, height: height)
        _ = state.reformat(frame.compositionRange)
        guard frame.damage.full || !state.needsFullRedraw else { return false }
        if frame.damage.full { state.markRedrawn() }
        accumulators[output] = nil
        directStates[output] = state
        return true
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
        directStates[output] = nil
        return created
    }

    private func resolveTextures(
        _ composition: FrameComposition, of plan: FramePlan, content: FrameContent,
        target: RenderTarget, resolver: any FrameResourceResolver
    ) -> FrameResources {
        unsafe FrameTexturePass(recorder: recorder, producer: producer).resolve(
            composition, of: plan, paints: content.paints, target: target, resolver: resolver,
            dependencies: imageResources.dependencies, paintRange: paintRange,
            resolvePaintEffect: { handle in
                content.effects[handle].flatMap { compiledEffect(handle: handle, source: $0) }
            })
    }

    // MARK: - Preparation

    /// What one output's frame composes: the tree, the output, and what the
    /// output still has to repair.
    struct FramePlanRequest: Sendable {
        var snapshot: RenderSnapshot
        var damage: [UInt64: DamageState]? = nil
        var target: RenderTarget
        var frame: FrameInfo
        var publicationNs: UInt64 = 0
        /// The contexts and layers to enter the tree by, whatever the output
        /// shows of it and may show while locked; nil enters it as the output
        /// does.
        var roots: (contexts: [ContextID], layers: [UInt64])? = nil
        /// What the output's composition holds.
        var history = CompositionHistory()
        /// The pointer drawn over the composition.
        var cursor = CursorComposition()
    }

    /// Bring the compiled scene and the images it draws up to `snapshot`,
    /// before any frame of it is drafted.
    func synchronize(with snapshot: RenderSnapshot) {
        let updated = scene.update(snapshot, paints: resourceHost.paintContents)
        if Trace.enabled { Trace.plot("swift.renderer.scene.compiled", UInt64(updated)) }
        let mutations = resourceHost.images.takeMutations()
        imageResources.apply(mutations)
        for id in scene.affected(by: mutations) { producer.evictPaint(layerId: id) }
    }

    /// The colors `draft` draws: a layer's own colors, its client surfaces,
    /// its paint content and the images that draws, which are known once
    /// decoded.
    func contentRange(of draft: FrameDraft) -> ContentRange {
        let extended =
            draft.plan.needsExtendedRange
            || draft.plan.resourceSummary.clientSurfaceIDs.contains {
                registry.isExtendedRange(.clientSurface($0))
            }
            || draft.content.paints.values.contains { paintRange($0) == .extended }
        return extended ? .extended : .standard
    }

    /// The generation of each client surface's content, as a frame of
    /// `clientSurfaceIDs` would sample it now.
    func clientGenerations(_ clientSurfaceIDs: some Sequence<UInt64>) -> [UInt64: UInt64?] {
        clientSurfaceIDs.reduce(into: [:]) {
            $0.updateValue(registry.contentRevision(.clientSurface($1)), forKey: $1)
        }
    }

    // MARK: - Recording

    /// Draw `draft` over transparency into an image of its own the size of its
    /// target, resolving its resources as a frame does, and `copies` from
    /// that. Returns the copies that could not be drawn and the client
    /// surfaces whose pending acquires the submission must wait on; nil when
    /// no image could be made.
    func drawOffscreen(
        _ draft: FrameDraft, resolver: any FrameResourceResolver, copies: [FrameCopyTarget]
    ) -> (failedCopies: Set<UInt64>, acquiredSurfaceIDs: [UInt64])? {
        // Drafted without a history, it composes everything.
        let composition = draft.repair.composition
        let graph = FrameGraph(composition, of: draft.plan, for: copies.map(\.copy))
        let resources = resolveTextures(
            composition, of: draft.plan, content: draft.content, target: draft.target,
            resolver: resolver)
        let surface = unsafe recorder.makeOffscreenSurface(
            composition.output.width, composition.output.height, .standard)
        guard unsafe surface.isValid() else { return nil }
        var transparent = nucleus.skia.Color()
        transparent.a = 0
        var copying = CopyWork(copies)
        for pass in graph.passes {
            if case .scene(let part) = pass.work {
                _ = unsafe FramePlanRenderer.draw(
                    part, of: composition, in: draft.plan, onto: surface, background: transparent,
                    resources: resources)
            } else {
                unsafe serve(pass, from: surface.imageView(), with: &copying)
            }
        }
        return (
            copying.failed,
            graph.clientSurfaceIDs.filter { resolver.hasPendingAcquire(forClientSurfaceID: $0) }
        )
    }

    /// Draw `copies` of `image`, which is what an output already shows.
    /// Returns those that could not be drawn.
    func draw(
        _ copies: [FrameCopyTarget], of shown: FrameGraph.Shown, from image: nucleus.skia.Image
    ) -> Set<UInt64> {
        var copying = CopyWork(copies)
        for pass in FrameGraph(copies.map(\.copy), of: shown).passes {
            unsafe serve(pass, from: image, with: &copying)
        }
        return copying.failed
    }

    /// The copies a recording draws, by name, and those it could not.
    @safe private struct CopyWork {
        let targets: [UInt64: FrameCopyTarget]
        var failed: Set<UInt64> = []

        init(_ copies: [FrameCopyTarget]) {
            targets = copies.reduce(into: [:]) { $0[$1.copy.id] = $1 }
        }
    }

    /// Record a pass that draws a copy of `image`. One that fails costs its
    /// copy the passes after it, and no other copy anything.
    private func serve(
        _ pass: FrameGraph.Pass, from image: nucleus.skia.Image, with copying: inout CopyWork
    ) {
        guard case .copy(let id) = pass.write.version.resource, let target = copying.targets[id]
        else { preconditionFailure("no copy takes \(pass.work)") }
        if copying.failed.contains(id) { return }
        let source = target.copy.source
        let surface = unsafe target.surface
        let drawn = unsafe clipped(surface, to: pass.write.region) {
            switch pass.work {
            case .copy, .scale:
                let whole = RegionRect(
                    x: 0, y: 0, width: unsafe image.width(), height: unsafe image.height())
                return unsafe FramePlanRenderer.present(
                    image,
                    source: source == whole ? nil : FramePlanRenderer.rectF(PlanRect(source)),
                    onto: surface)
            case .blendPointer:
                guard let cursor = target.cursor else { return false }
                return unsafe cursorTexture.draw(cursor, onto: surface, showing: source)
            default: preconditionFailure("no pass does \(pass.work) into a copy")
            }
        }
        if !drawn { copying.failed.insert(id) }
    }

    /// Run `body` once for each part of `region`, with `surface` drawing
    /// inside that alone. Returns whether it drew every time.
    private func clipped(
        _ surface: nucleus.skia.Surface, to region: Region, _ body: () -> Bool
    ) -> Bool {
        let whole = RegionRect(
            x: 0, y: 0, width: unsafe surface.width(), height: unsafe surface.height())
        return region.rectangles.allSatisfy { rect in
            if rect == whole { return body() }
            return unsafe FramePlanRenderer.clipped(surface.getCanvas(), to: rect, body)
        }
    }

    /// Draw `frame` into `scanout`, a surface over the target acquired for it,
    /// and `copies` of it into theirs. `resolver` finds the textures its
    /// content names among those the renderer holds, all before anything is
    /// drawn.
    ///
    /// Returns nil, having discarded what it recorded, when the frame cannot
    /// be drawn, or was prepared for more than the composition still holds. A
    /// copy that cannot be drawn never costs the frame.
    func encode(
        _ frame: PreparedFrame,
        into scanout: nucleus.skia.Surface,
        resolver: any FrameResourceResolver,
        finalPassTarget: FinalPassHistory.Target? = nil,
        copies: [FrameCopyTarget] = []
    ) -> EncodedFrame? {
        precondition(copies.isEmpty || !frame.isDirect, "a frame with copies keeps a composition")
        let clock = ContinuousClock()
        let started = clock.now
        var phaseStart = started
        let plan = frame.plan
        let target = frame.target
        let damage = frame.damage
        var timings = RenderFrameTimings()
        timings.planNs = frame.planNs
        timings.damageNs = frame.damageNs
        timings.resourceSummaryNs = plan.resourceSummaryConstructionNs

        // Settle what each image lacks before anything is made for it. From
        // here on, the frame follows from what it was prepared from and from
        // the images it was given.
        var accumulator: OutputAccumulator?
        if !frame.isDirect {
            guard
                let kept = ensureAccumulator(
                    output: target.outputId,
                    width: Int32(target.pixelSize.width),
                    height: Int32(target.pixelSize.height),
                    range: frame.compositionRange),
                damage.full || frame.cover != nil || !kept.needsFullRedraw
            else {
                discardRecording()
                return nil
            }
            unsubmittedCompositions.insert(target.outputId)
            kept.noteFrame(needed: frame.needsComposition)
            accumulator = kept
        } else if frame.cover == nil {
            guard beginDirect(frame) else {
                discardRecording()
                return nil
            }
            unsubmittedCompositions.insert(target.outputId)
        }
        // The display's image lacks what changed since it was last drawn
        // into, which can be more than the last frame lacks.
        let repair: Region?
        var scene = FrameGraph.Scene.replayed(frame.composition)
        if frame.cover != nil {
            // Neither image is asked for anything it held, and neither holds
            // a whole frame afterwards.
            repair = finalPassTarget?.beginCover(damage.presented) ?? damage.presented
        } else {
            repair = finalPassTarget?.begin(
                pipeline: frame.colorPipeline, damage: damage.full ? nil : damage.presented)
            if frame.isDirect {
                scene = .replayed(
                    frame.composition.repairing(repair, of: plan, paints: frame.content.paints))
            }
        }
        timings.accumulatorNs = elapsedNanoseconds(phaseStart, clock.now)

        // Resolve everything each pass samples before drawing.
        phaseStart = clock.now
        let retained = unsafe retainedGroup.prepare(frame, recorder: recorder, resolver: resolver)
        var inputs = FrameResources()
        if let (work, _) = retained {
            inputs = resolveTextures(
                work.materialize, of: plan, content: frame.content, target: target,
                resolver: resolver)
            // Missing imports and failed producers can recover on the next
            // frame. Never bake their absence into the retained image.
            if inputs.supplies(work.materialize) {
                scene = .retained(work)
            } else {
                retainedGroup.discard()
            }
        }
        let composition = scene.composition
        let resources = resolveTextures(
            composition, of: plan, content: frame.content, target: target, resolver: resolver)
        timings.resolveNs = elapsedNanoseconds(phaseStart, clock.now)

        phaseStart = clock.now
        let graph = FrameGraph(
            .init(
                scene, range: frame.compositionRange,
                route: frame.isDirect
                    ? .direct
                    : .composed(
                        repair: repair, converts: frame.colorPipeline != nil,
                        copies: copies.map(\.copy)),
                target: RegionRect(
                    x: 0, y: 0, width: unsafe scanout.width(), height: unsafe scanout.height()),
                pointer: frame.cursor.image.map {
                    RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                }, isCover: frame.cover != nil),
            of: plan)
        let contributions = plan.clientDraws.compactMap { draw -> FrameContribution? in
            let view = draw.view
            let reference = PlanTextureReference(
                role: .content, handle: PlanTextureHandle(raw: view.clientSurfaceID))
            if composition.clientOperations.contains(draw.operation),
                unsafe resources.textures[reference] != nil
            {
                return view
            }
            if scene.group?.materialize.clientOperations.contains(draw.operation) == true,
                unsafe inputs.textures[reference] != nil
            {
                return view
            }
            // The composition still shows what an earlier frame drew of it.
            guard unsafe resolver.texture(for: reference) != nil else { return nil }
            var result = view
            result.path = .retained
            return result
        }
        // Only the ordered resource set needs deduplication. Each
        // appearance survives independently for visibility and timing.
        let sampled = Set(contributions.filter { $0.path == .sampled }.map(\.clientSurfaceID))
        let referencedSurfaceIDs = graph.clientSurfaceIDs.filter(sampled.contains)
        let acquiredSurfaceIDs = referencedSurfaceIDs.filter {
            resolver.hasPendingAcquire(forClientSurfaceID: $0)
        }

        var work = unsafe GraphWork(
            frame: frame, scene: scene, target: scanout, composition: accumulator,
            retained: scene.group == nil ? nil : retained?.image, resources: resources,
            retainedResources: inputs, copies: CopyWork(copies))
        let executed = execute(graph, with: &work)
        let executionEnd = clock.now
        guard executed else {
            discardRecording()
            return nil
        }
        // Every image the frame was to complete now holds it.
        if composition.repair == nil { accumulator?.markRedrawn() }
        let composedAt = work.composedAt ?? executionEnd
        timings.compositeNs = elapsedNanoseconds(phaseStart, composedAt)
        timings.blitNs = elapsedNanoseconds(composedAt, executionEnd)

        phaseStart = clock.now
        let recording = unsafe recorder.snapRecording()
        var attachments: FrameAttachments?
        if unsafe context.observesRenderPasses() {
            attachments = unsafe FrameAttachments(
                composition: accumulator?.bind(.composition, to: recording) ?? 0,
                target: recording.bindAttachment(.target, scanout),
                pointerBlend: work.pointerBlend.map {
                    unsafe recording.bindAttachment(.pointerBlend, $0)
                } ?? 0,
                retained: work.retained?.bind(.retained, to: recording) ?? 0)
        }
        let finished = clock.now
        timings.frameSnapNs = elapsedNanoseconds(phaseStart, finished)
        timings.totalNs = elapsedNanoseconds(started, finished)
        return unsafe EncodedFrame(
            recording: recording, acquiredSurfaceIDs: acquiredSurfaceIDs,
            referencedSurfaceIDs: referencedSurfaceIDs, contributions: contributions,
            opsDrawn: work.drawn, backdropDraws: work.backdropDraws, timings: timings,
            outputID: target.outputId, layers: plan.drawn,
            changed: damage.full ? nil : damage.presented, written: repair,
            finalPassTarget: finalPassTarget, scene: scene, graph: graph,
            failedCopies: work.copies.failed, attachments: attachments)
    }

    /// The images and textures a frame's graph names, and what its passes did.
    @safe private struct GraphWork {
        let frame: PreparedFrame
        let scene: FrameGraph.Scene
        let target: nucleus.skia.Surface
        /// Nil for a frame drawn into the target itself.
        let composition: OutputAccumulator?
        /// Nil for a scene with no stationary stack.
        let retained: OutputAccumulator?
        var resources: FrameResources
        let retainedResources: FrameResources
        var copies: CopyWork
        var pointerBlend: nucleus.skia.Surface?
        var drawn = 0
        var backdropDraws = 0
        /// When the last pass of the scene was recorded; nil while none after
        /// it was.
        var composedAt: ContinuousClock.Instant?
    }

    /// Draw a part of the scene into `image`. Returns false when the
    /// stationary stack it starts from cannot be sampled.
    private func draw(
        _ pass: FrameComposition.Pass, into image: FrameGraph.Resource, with work: inout GraphWork
    ) -> Bool {
        let plan = work.frame.plan
        var background = nucleus.skia.Color()
        background.a = 1
        let count: (drawn: Int, backdropDraws: Int)
        if image == .retained {
            guard let retained = work.retained, let group = work.scene.group else { return false }
            count = retained.draw(
                pass, of: group.materialize, in: plan, background: background,
                resources: work.retainedResources)
        } else {
            if case .restore = pass {
                // The stack is complete by now, and nothing writes it again
                // before this recording is submitted.
                guard let view = unsafe work.retained?.presentationImage(), unsafe view.isValid()
                else { return false }
                unsafe work.resources.prefix = view
            }
            if image == .composition {
                guard let composition = work.composition else { return false }
                count = composition.draw(
                    pass, of: work.scene.composition, in: plan, background: background,
                    resources: work.resources)
            } else {
                count = unsafe FramePlanRenderer.draw(
                    pass, of: work.scene.composition, in: plan, onto: work.target,
                    background: background, resources: work.resources)
            }
        }
        work.drawn += count.drawn
        work.backdropDraws += count.backdropDraws
        return true
    }

    /// Record `graph`'s passes. Returns whether all but its copies' drew; the
    /// recording is worth nothing otherwise.
    private func execute(_ graph: FrameGraph, with work: inout GraphWork) -> Bool {
        let frame = work.frame
        let composition = work.composition
        let target = unsafe work.target
        if Trace.enabled, frame.convertsThroughFinalPass {
            Trace.plot(
                "swift.nucleus.renderer.final_pass_pixels",
                graph.passes.filter { $0.work == .convert }
                    .reduce(0) { $0 + $1.write.region.pixelCount })
        }
        for pass in graph.passes {
            let region = pass.write.region
            let resource = pass.write.version.resource
            if case .scene(let part) = pass.work {
                guard draw(part, into: resource, with: &work) else { return false }
                continue
            }
            if work.composedAt == nil { work.composedAt = ContinuousClock.now }
            let drawn: Bool
            switch (pass.work, resource) {
            case (.copy, .pointerBlend):
                guard let composition, let storage = graph.storage[.pointerBlend],
                    let range = storage.range
                else { return false }
                let area = storage.bounds
                let surface = unsafe recorder.makeOffscreenSurface(
                    area.width, area.height, range.surfaceRange)
                guard unsafe surface.isValid() else { return false }
                unsafe work.pointerBlend = surface
                drawn = unsafe clipped(surface, to: region.translated(x: -area.x, y: -area.y)) {
                    unsafe composition.present(
                        onto: surface, source: FramePlanRenderer.rectF(PlanRect(area)))
                }
            case (.blendPointer, .pointerBlend):
                guard let image = frame.cursor.image, let blend = unsafe work.pointerBlend,
                    let area = graph.storage[.pointerBlend]?.bounds
                else { return false }
                drawn = unsafe clipped(blend, to: region.translated(x: -area.x, y: -area.y)) {
                    unsafe cursorTexture.draw(image, onto: blend, showing: area)
                }
            case (.copy, .target):
                guard let composition else { return false }
                drawn = unsafe clipped(target, to: region) {
                    unsafe composition.present(onto: target)
                }
            case (.blendPointer, .target):
                guard let image = frame.cursor.image, let area = graph.storage[.target]?.bounds
                else { return false }
                drawn = unsafe clipped(target, to: region) {
                    unsafe cursorTexture.draw(image, onto: target, showing: area)
                }
            case (.convert, .target):
                guard let pipeline = frame.colorPipeline else { return false }
                if finalPass == nil { finalPass = unsafe FinalPass(recorder: recorder) }
                guard let finalPass else { return false }
                if pass.reads.contains(where: { $0.version.resource == .pointerBlend }) {
                    guard let blend = unsafe work.pointerBlend,
                        let area = graph.storage[.pointerBlend]?.bounds
                    else { return false }
                    drawn = unsafe finalPass.draw(
                        blend.imageView(), at: (area.x, area.y), onto: target,
                        outputID: frame.outputID, pipeline: pipeline, repair: region)
                } else {
                    guard let composition else { return false }
                    drawn = unsafe finalPass.draw(
                        composition.presentationImage(), onto: target, outputID: frame.outputID,
                        pipeline: pipeline, repair: region)
                }
            case (_, .copy):
                // Nothing later in the recording writes the composition, and
                // no later recording runs before this one.
                guard let composition else { return false }
                unsafe serve(pass, from: composition.presentationImage(), with: &work.copies)
                drawn = true
            default:
                preconditionFailure("no pass does \(pass.work) into \(resource)")
            }
            guard drawn else { return false }
        }
        return true
    }

    /// Give `encoded` to `submit`, which submits it under its target's
    /// contract: a swapchain presents, DRM signals the fence KMS waits on, and
    /// an offscreen target signals nothing. A frame the GPU refuses has
    /// discarded what it recorded by the time this returns.
    func submit(
        _ encoded: inout EncodedFrame,
        _ submit: (
            _ recording: nucleus.skia.Recording, _ acquiredSurfaceIDs: [UInt64]
        ) -> nucleus.skia.SubmissionResult
    ) -> nucleus.skia.SubmissionResult {
        let clock = ContinuousClock()
        let started = clock.now
        // Submission is pure C++ beneath the backend: no Swift callback fires
        // from Graphite.
        let result = unsafe submit(encoded.recording, encoded.acquiredSurfaceIDs)
        encoded.timings.submitNs = elapsedNanoseconds(started, clock.now)
        settleRecording(submitted: result.isOk())
        if result.isOk() {
            encoded.finalPassTarget?.submitted()
            submittedLayerSnapshots[encoded.outputID] = encoded.layers
            noteHistoryChange(encoded.outputID)
        }
        encoded.timings.totalNs &+= elapsedNanoseconds(started, clock.now)
        return result
    }
}
