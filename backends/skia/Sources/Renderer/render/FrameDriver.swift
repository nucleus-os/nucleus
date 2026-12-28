package import FrameExecution
internal import FramePlanning
import NucleusDiagnostics
package import NucleusGraphics
internal import NucleusRendering
internal import RenderModel
import SkiaGraphiteBridge
import Tracy

// One output's frame, in two steps. `encode` turns a prepared frame into a
// recording for one target: it resolves each texture, composites onto the
// output's composition and converts into the target. `submit` gives the
// recording to the GPU through the C++ façade.

#if canImport(Glibc)
import Glibc
#endif

/// A frame drawn into its target, which no GPU has been given yet. The driver
/// submits it with `submit` or drops it with `discardRecording`, before it
/// encodes another.
@safe struct EncodedFrame {
    let recording: nucleus.skia.Recording
    let clients: FrameClients
    let opsDrawn: Int
    let backdropDraws: Int
    var timings: RenderFrameTimings
    /// The images that took part, and what each lacked.
    fileprivate let drawing: FrameDrawing<CompositionSurface>
    /// Every pass of the recording.
    let graph: FrameGraph
    /// The copies whose passes could not all be drawn. What the recording
    /// holds of them is worth nothing.
    let failedCopies: Set<UInt64>
    let attachments: FrameAttachments?

    /// What was written into the target; nil when it was drawn whole.
    var written: Region? { drawing.written }
    /// How the scene was drawn, over what the image it was drawn into lacked.
    var scene: FrameGraph.Scene { drawing.scene }

    var drawn: DrawnFrame {
        DrawnFrame(
            scene: scene, graph: graph, clients: clients, written: written,
            copies: DrawnCopies(failed: failedCopies), backdropDraws: backdropDraws,
            timings: timings, attachments: attachments)
    }
}

/// What a copy is drawn into that the renderer reads back, and its place.
@safe struct CaptureSurface {
    let surface: nucleus.skia.Surface
    let hold: ImageStorage.Hold
}

/// The destination of a copy, what is drawn into it, and the pointer over
/// that.
@safe struct FrameCopyTarget {
    let copy: FrameGraph.Copy
    let surface: nucleus.skia.Surface
    let cursor: OutputCursor?
}

/// Owns what the renderer keeps on one Graphite context (its recorder, the
/// images frames sample and the outputs' compositions) and renders one frame.
/// It belongs to its core's owner, with the surfaces and cached C++ RAII
/// values it holds; `shutdown` drains work before context teardown.
///
/// Everything drawn or uploaded through the recorder is recorded, and reaches
/// the GPU only when the recording that carries it is submitted. The driver
/// alone turns what was recorded into a recording, through `submitRecording`
/// or `discardRecording`, and tells every owner of recorded content what
/// became of it: a texture whose recording is discarded was never filled, so
/// its owner forgets it and fills another.
///
/// Where a `FrameComposer` draws the frames, the driver only holds their
/// content, and draws offscreen what is no frame.
@safe package final class FrameDriver {
    let resourceHost: SwiftResourceHost
    let context: nucleus.skia.GraphiteContext
    /// Whether each pass of a timed submission is timed too.
    package let timesPasses: Bool
    /// Records draws, uploads and surfaces. Only the driver snaps it.
    package let recorder: nucleus.skia.Recorder
    /// What is kept from frame to frame, and the bound on it. What Graphite
    /// keeps for its own use has a budget of its own.
    let stores: FrameStores<CompositionSurface, SampledImage>
    /// What is kept of the frames that displays are given: `stores`, or a
    /// composer's.
    private(set) var kept: any FrameKeeper
    /// Whether the recording being made fills images of a composer's.
    package private(set) var fillsImages = false
    let clients = ClientImages()
    let snapshots: SnapshotImages
    /// The `snapshots` that nothing shows any more. They belong to this
    /// driver: one that retires after the context was replaced names nothing
    /// the next driver holds.
    let retiredSnapshots = RetiredTextures()
    /// Owns CPU decode, Graphite upload, resident images, dependency versions,
    /// and the exact outputs waiting on each resource.
    let imageResources: ImageResourceManager
    let compiledEffects = CompiledEffects()
    /// Made at the first output frame with a color pipeline, and again after
    /// a discarded recording took its uploads.
    private var finalPass: FinalPass?
    /// Made at the first frame that shows a material, and again as `finalPass`
    /// is.
    private var materials: MaterialPass?
    /// The pointer image composed into frames and drawn over captures.
    private var cursorTexture: CursorTexture

    /// `limits` bound the images the driver makes. A device of unknown memory
    /// is taken for a small one.
    init?(
        context: nucleus.skia.GraphiteContext,
        resourceHost: SwiftResourceHost,
        wakeSink: any AsyncRenderWakeSink,
        limits: ImageStorage.Limits = .init(deviceBytes: 0)
    ) {
        guard unsafe context.isValid() else { return nil }
        let recorder = unsafe context.makeRecorder()
        guard unsafe recorder.isValid() else { return nil }
        unsafe self.context = unsafe context
        self.resourceHost = resourceHost
        unsafe self.recorder = unsafe recorder
        let stores = FrameStores<CompositionSurface, SampledImage>(limits: limits)
        self.stores = stores
        self.kept = stores
        self.snapshots = SnapshotImages(storage: stores.storage)
        self.imageResources = ImageResourceManager(
            decodeQueue: ImageDecodeQueue(wakeSink: wakeSink), storage: stores.storage,
            uploadOperation: { unsafe recorder.texture(of: $0).map { unsafe SampledImage($0) } })
        self.cursorTexture = unsafe CursorTexture(
            storage: stores.storage, upload: { unsafe recorder.texture(of: $0) })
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
        clients.removeAll()
        snapshots.removeAll()
        stores.removeAll()
        compiledEffects.removeAll()
        finalPass = nil
        materials = nil
        cursorTexture.discard()
    }

    // MARK: - For a composer

    /// Have `composer` draw the frames that displays are given.
    func compose<Composer: FrameComposer>(with composer: Composer) {
        precondition(composer.kept.storage === storage, "one bound on what a device holds")
        kept = composer.kept
        imageResources.uploadOperation = { [weak composer] in
            composer?.upload($0) ?? .unavailable
        }
    }

    /// The bound on all that is kept in the context.
    package var storage: ImageStorage { stores.storage }

    /// The context, unlike any other in its process.
    package var contextID: UInt64 { unsafe context.contextID() }

    /// What the paintings of `content` draw, but for their pictures.
    package func paintSources(of content: FrameContent) -> PaintSources {
        PaintSources(
            effects: content.effects, compiled: compiledEffects,
            versions: imageResources.dependencies, range: paintRange)
    }

    /// The recording being made fills an image of a composer's.
    package func didFillImage() { fillsImages = true }

    /// Give everything recorded since the last recording to `submit`, which
    /// submits it to the context for a composer to sample. Nil when Graphite
    /// could not make a recording of it. Settling `storage` is left to the
    /// composer.
    package func submitContent(
        _ submit: (nucleus.skia.GraphiteContext, nucleus.skia.Recording) ->
            nucleus.skia.SubmissionResult
    ) -> nucleus.skia.SubmissionResult? {
        let recording = unsafe recorder.snapRecording()
        guard unsafe recording.isValid() else {
            settleContent(isSubmitted: false)
            return nil
        }
        let result = unsafe submit(context, recording)
        settleContent(isSubmitted: result.isOk())
        return result
    }

    /// Drop everything recorded since the last recording. Settling `storage` is
    /// left to the composer.
    package func discardContent() {
        _ = unsafe recorder.snapRecording()
        settleContent(isSubmitted: false)
    }

    // MARK: - Recordings

    /// Make everything recorded since the last recording into one and give
    /// it to `submit`, which submits it as `serial`. Returns what `submit`
    /// returned, or nil when the recorder had no valid recording to give it.
    /// The recording counts as submitted when that result is ok; otherwise it
    /// is discarded.
    func submitRecording(
        as serial: UInt64, _ submit: (nucleus.skia.Recording) -> nucleus.skia.SubmissionResult
    ) -> nucleus.skia.SubmissionResult? {
        guard let recording = unsafe finishRecording() else {
            settleRecording(submitted: nil)
            return nil
        }
        let result = unsafe submit(recording)
        settleRecording(submitted: result.isOk() ? serial : nil)
        return result
    }

    /// Everything recorded since the last recording. Graphite makes the
    /// buffers and textures it draws through here, and says no more than that
    /// it could not. Nil is therefore taken for a lack of memory.
    private func finishRecording() -> nucleus.skia.Recording? {
        let recording = unsafe recorder.snapRecording()
        if unsafe recording.isValid() { return unsafe recording }
        stores.storage.deviceRefused()
        return nil
    }

    /// Drop everything recorded since the last recording: it draws into a
    /// target that will not be shown, or it could not be completed.
    func discardRecording() {
        _ = unsafe recorder.snapRecording()
        settleRecording(submitted: nil)
    }

    /// Tell each owner of recorded content what became of the recording
    /// that carried it: it was submitted as `serial`, or discarded when that
    /// is nil. A submitted recording fills its textures. A discarded one fills
    /// none, so what it was to fill is forgotten and made again: decoded
    /// images are uploaded again, paint is rasterized again, the
    /// final pass and the pointer are rebuilt, and the compositions it drew
    /// into are drawn whole. `drawing` is the output's frame it drew, if any.
    private func settleRecording(
        submitted serial: UInt64?, drawing: FrameDrawing<CompositionSurface>? = nil
    ) {
        settleContent(isSubmitted: serial != nil)
        // A device out of memory gets back what gives way, which Graphite
        // would otherwise keep for reuse.
        let isFull = stores.storage.deviceIsFull
        stores.settle(submitted: serial, drawing: drawing)
        if isFull { freeUnusedResources() }
    }

    private func settleContent(isSubmitted: Bool) {
        fillsImages = false
        if isSubmitted {
            imageResources.recordingSubmitted()
            materials?.settle()
        } else {
            imageResources.recordingDiscarded()
            finalPass = nil
            materials = nil
            cursorTexture.discard()
        }
    }

    /// Let go of what Graphite keeps for reuse.
    package func freeUnusedResources() {
        unsafe recorder.freeUnusedResources()
        unsafe context.freeUnusedResources()
    }

    /// How often a frame, a copy or a picture found no memory.
    var shortages: UInt64 { stores.storage.shortages }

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
    ) -> SampledImage? {
        imageResources.picture(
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

    /// The decoded pictures that a composer has no image of.
    var picturesOnlyGraphiteDraws: Set<UInt64> { imageResources.withoutNative }

    func imageResidency(handle: UInt64) -> RenderImageResidency {
        imageResources.residency(for: handle)
    }

    func imageFailure(handle: UInt64) -> ImageDecodeFailure? {
        imageResources.failure(for: handle)
    }

    /// The system is short of memory: let go of every image that can be drawn
    /// again and that nothing reads, and of what Graphite keeps for reuse.
    func relieveMemory() {
        stores.storage.relieve()
        freeUnusedResources()
    }

    /// Poll Graphite's internal submission completion and return the newest
    /// frame serial whose GPU-finished callback has run. This never waits.
    package func pollCompletedSubmissionSerial() -> UInt64 {
        unsafe context.pollCompletedSubmissionSerial()
    }

    /// How long the GPU drew what Graphite submitted as `serial`, which it has
    /// finished, and forget it. Its passes come with it where they are timed.
    func takeTime(of serial: UInt64) -> SubmissionTime {
        var time = SubmissionTime()
        if timesPasses {
            // The bridge times no submission of more passes than this.
            var passes = [nucleus.skia.RenderPassTime](repeating: .init(), count: 64)
            var destination = passes.mutableSpan
            let count = unsafe context.completedSubmissionPassTimes(serial, &destination)
            time.passes = passes.prefix(Int(count)).map {
                RenderPassTime(
                    context: $0.context, recording: $0.recording, serial: $0.serial,
                    pass: $0.pass, resource: $0.resource, width: $0.width, height: $0.height,
                    elapsedNs: $0.elapsedNs)
            }
        }
        // This forgets the submission, so it comes last.
        let elapsed = unsafe context.takeCompletedSubmissionGpuElapsedNs(serial)
        time.gpuNanoseconds = elapsed == 0 ? nil : elapsed
        return time
    }

    /// Let go of what is kept for `output`, which is gone.
    func forget(output: UInt64) {
        stores.forget(output)
        finalPass?.forget(output)
    }

    private func resolveTextures(
        _ composition: FrameComposition, of plan: FramePlan, content: FrameContent,
        target: RenderTarget, resolver: any FrameResourceResolver
    ) -> FrameResources? {
        unsafe FrameTexturePass(recorder: recorder, paintings: stores.paintings).resolve(
            composition, of: plan, paints: content.paints, target: target, resolver: resolver,
            sources: paintSources(of: content))
    }

    // MARK: - Preparation

    /// Take the changes made to the images `scene` draws, before any frame of
    /// it is drafted. What was painted from them is painted again.
    func updateImages(of scene: CompiledScene) {
        let mutations = resourceHost.images.takeMutations()
        imageResources.apply(mutations)
        for id in scene.affected(by: mutations) { kept.releasePaintings(ofLayer: id) }
    }

    // MARK: - Recording

    /// A surface of `width` by `height` pixels that the recording being made
    /// draws into and reads, and no other does. Nil when there is no room or
    /// no memory for it.
    private func scratch(
        width: Int32, height: Int32, range: ContentRange
    ) -> nucleus.skia.Surface? {
        let made = unsafe stores.storage.make(
            .scratch,
            bytes: CompositionFormat(width: width, height: height, range: range).bytes,
            need: .required
        ) { unsafe recorder.surface(width: width, height: height, range: range) }
        guard let (surface, lease) = unsafe made.image else { return nil }
        // It takes its bytes until the device is done with this recording.
        stores.storage.release(lease)
        return unsafe surface
    }

    /// Have `resources` draw the materials of `graph`, if it shows any. Returns
    /// false when there is no room for the images they go through.
    private func prepareMaterials(of graph: FrameGraph, for resources: inout FrameResources) -> Bool
    {
        guard graph.storage[.filtered] != nil else { return true }
        let levels = graph.materialLevels
        if materials == nil {
            materials = unsafe MaterialPass(recorder: recorder, storage: stores.storage)
        }
        guard let materials, materials.prepare(levels) else { return false }
        resources.materials = materials
        return true
    }

    /// A surface that the recording being made draws a copy into. Captures hold
    /// 8-bit sRGB, so it does too. Nil when there is no room or no memory for
    /// it.
    func captureSurface(width: Int32, height: Int32) -> CaptureSurface? {
        let made = unsafe stores.storage.make(
            .capture,
            bytes: CompositionFormat(width: width, height: height, range: .standard).bytes,
            need: .required
        ) { unsafe recorder.surface(width: width, height: height, range: .standard) }
        guard let (surface, lease) = unsafe made.image else { return nil }
        return unsafe CaptureSurface(
            surface: surface, hold: ImageStorage.Hold(lease, in: stores.storage))
    }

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
        guard
            var resources = resolveTextures(
                composition, of: draft.plan, content: draft.content, target: draft.target,
                resolver: resolver),
            prepareMaterials(of: graph, for: &resources),
            let surface = unsafe scratch(
                width: composition.output.width, height: composition.output.height,
                range: .standard)
        else { return nil }
        var transparent = nucleus.skia.Color()
        transparent.a = 0
        var copying = CopyWork(copies)
        for pass in graph.passes {
            switch pass.work {
            case .scene(let part):
                _ = unsafe FramePlanRenderer.draw(
                    part, of: composition, in: draft.plan, onto: surface, background: transparent,
                    resources: resources)
            // The first step of a material takes the others with it.
            case .blur(let step, let pyramid):
                guard step == 0 else { continue }
                guard unsafe resources.filter(surface, by: pyramid, of: composition.output)
                else { return nil }
            // Skia blurs with the backdrop itself.
            case .spread: continue
            case .copy, .scale, .blendPointer, .convert:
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
        var timings = RenderFrameTimings()
        timings.planNs = frame.planNs
        timings.damageNs = frame.damageNs
        timings.resourceSummaryNs = plan.resourceSummaryConstructionNs

        let begun = stores.begin(
            frame, into: finalPassTarget,
            hasPendingAcquire: { resolver.hasPendingAcquire(forClientSurfaceID: $0) },
            make: { unsafe CompositionSurface.make($0, on: recorder) })
        guard var drawing = begun else {
            discardRecording()
            return nil
        }
        timings.accumulatorNs = elapsedNanoseconds(phaseStart, clock.now)

        // Resolve everything each pass samples before drawing.
        phaseStart = clock.now
        var inputs = FrameResources()
        if let work = drawing.scene.group {
            // Missing imports and failed producers can recover on the next
            // frame.
            if let found = resolveTextures(
                work.materialize, of: plan, content: frame.content, target: target,
                resolver: resolver), found.supplies(work.materialize)
            {
                inputs = found
            } else {
                stores.replay(&drawing)
            }
        }
        let scene = drawing.scene
        let composition = scene.composition
        guard
            var resources = resolveTextures(
                composition, of: plan, content: frame.content, target: target, resolver: resolver)
        else {
            discardRecording()
            return nil
        }
        timings.resolveNs = elapsedNanoseconds(phaseStart, clock.now)

        phaseStart = clock.now
        let graph = drawing.graph(
            of: frame,
            target: RegionRect(
                x: 0, y: 0, width: unsafe scanout.width(), height: unsafe scanout.height()),
            copies: copies.map(\.copy))
        let clients = drawing.clients(
            of: frame, in: graph,
            hasImage: {
                unsafe resources.textures[$0] != nil || inputs.textures[$0] != nil
                    || resolver.texture(for: $0) != nil
            }, hasPendingAcquire: { resolver.hasPendingAcquire(forClientSurfaceID: $0) })
        guard prepareMaterials(of: graph, for: &resources) else {
            discardRecording()
            return nil
        }
        resources.filtered = drawing.filtered
        // The stationary stack filters into the same images, before the scene.
        inputs.materials = resources.materials
        inputs.filtered = drawing.filtered

        var work = unsafe GraphWork(
            frame: frame, drawing: drawing, target: scanout, resources: resources,
            retainedResources: inputs, copies: CopyWork(copies))
        let executed = execute(graph, with: &work)
        let executionEnd = clock.now
        guard executed else {
            discardRecording()
            return nil
        }
        stores.drew(drawing)
        let composedAt = work.composedAt ?? executionEnd
        timings.compositeNs = elapsedNanoseconds(phaseStart, composedAt)
        timings.blitNs = elapsedNanoseconds(composedAt, executionEnd)

        phaseStart = clock.now
        guard let recording = unsafe finishRecording() else {
            settleRecording(submitted: nil)
            return nil
        }
        var attachments: FrameAttachments?
        if unsafe context.observesRenderPasses() {
            attachments = unsafe FrameAttachments(
                composition: drawing.composition?.bind(.composition, to: recording) ?? 0,
                target: recording.bindAttachment(.target, scanout),
                pointerBlend: work.pointerBlend.map {
                    unsafe recording.bindAttachment(.pointerBlend, $0)
                } ?? 0,
                retained: drawing.retained?.bind(.retained, to: recording) ?? 0,
                filtered: drawing.filtered?.bind(.filtered, to: recording) ?? 0)
        }
        let finished = clock.now
        timings.frameSnapNs = elapsedNanoseconds(phaseStart, finished)
        timings.totalNs = elapsedNanoseconds(started, finished)
        return unsafe EncodedFrame(
            recording: recording, clients: clients, opsDrawn: work.drawn,
            backdropDraws: work.backdropDraws, timings: timings,
            drawing: drawing, graph: graph, failedCopies: work.copies.failed,
            attachments: attachments)
    }

    /// The images and textures a frame's graph names, and what its passes did.
    @safe private struct GraphWork {
        let frame: PreparedFrame
        let drawing: FrameDrawing<CompositionSurface>
        let target: nucleus.skia.Surface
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
            guard let retained = work.drawing.retained, let group = work.drawing.scene.group
            else { return false }
            count = retained.draw(
                pass, of: group.materialize, in: plan, background: background,
                resources: work.retainedResources)
        } else {
            if case .restore = pass {
                // The stack is complete by now, and nothing writes it again
                // before this recording is submitted.
                guard let view = unsafe work.drawing.retained?.presentationImage(),
                    unsafe view.isValid()
                else { return false }
                unsafe work.resources.prefix = view
            }
            let scene = work.drawing.scene.composition
            if image == .composition {
                guard let composition = work.drawing.composition else { return false }
                count = composition.draw(
                    pass, of: scene, in: plan, background: background, resources: work.resources)
            } else {
                count = unsafe FramePlanRenderer.draw(
                    pass, of: scene, in: plan, onto: work.target,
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
        let composition = work.drawing.composition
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
            // The first step of a material, which samples the scene, takes the
            // others with it.
            if case .blur(let step, let pyramid) = pass.work {
                guard step == 0 else { continue }
                let output = work.drawing.scene.composition.output
                let scene =
                    switch pass.reads.first?.version.resource {
                    case .composition: unsafe composition?.surface
                    case .retained: unsafe work.drawing.retained?.surface
                    default: unsafe target
                    }
                guard let scene = unsafe scene,
                    unsafe work.resources.filter(scene, by: pyramid, of: output)
                else { return false }
                continue
            }
            // Skia blurs with the backdrop itself.
            if case .spread = pass.work { continue }
            if work.composedAt == nil { work.composedAt = ContinuousClock.now }
            let drawn: Bool
            switch (pass.work, resource) {
            case (.copy, .pointerBlend):
                guard let composition, let storage = graph.storage[.pointerBlend],
                    let range = storage.range,
                    let surface = unsafe scratch(
                        width: storage.bounds.width, height: storage.bounds.height, range: range)
                else { return false }
                let area = storage.bounds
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
                if finalPass == nil {
                    finalPass = unsafe FinalPass(recorder: recorder, storage: stores.storage)
                }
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

    /// Give `encoded` to `submit`, which submits it as `serial` under its
    /// target's contract: a swapchain presents, DRM signals the fence KMS waits
    /// on, and an offscreen target signals nothing. A frame the GPU refuses has
    /// discarded what it recorded by the time this returns.
    func submit(
        _ encoded: inout EncodedFrame, as serial: UInt64,
        _ submit: (
            _ recording: nucleus.skia.Recording, _ acquiredSurfaceIDs: [UInt64]
        ) -> nucleus.skia.SubmissionResult
    ) -> nucleus.skia.SubmissionResult {
        let clock = ContinuousClock()
        let started = clock.now
        // Submission is pure C++ beneath the backend: no Swift callback fires
        // from Graphite.
        let result = unsafe submit(encoded.recording, encoded.clients.acquired)
        encoded.timings.submitNs = elapsedNanoseconds(started, clock.now)
        settleRecording(submitted: result.isOk() ? serial : nil, drawing: encoded.drawing)
        encoded.timings.totalNs &+= elapsedNanoseconds(started, clock.now)
        return result
    }
}

extension FrameDriver: HeldContent {
    package func imageRevision(outputID: UInt64) -> UInt64 {
        imageResources.outputRevision(outputID)
    }

    package func clientGenerations(_ clientSurfaceIDs: some Sequence<UInt64>) -> [UInt64: UInt64?] {
        clientSurfaceIDs.reduce(into: [:]) {
            $0.updateValue(clients.revision(of: $1), forKey: $1)
        }
    }

    /// A layer's own colors, its client surfaces and the snapshots of them, its
    /// paint content and the images that draws, which are known once decoded.
    package func contentRange(of draft: FrameDraft) -> ContentRange {
        let extended =
            draft.plan.needsExtendedRange
            || draft.plan.resourceSummary.textureReferences.contains {
                switch $0.role {
                case .content: clients.isExtendedRange($0.handle.raw)
                case .snapshot: snapshotRange($0.handle.raw) == .extended
                case .paint, .remoteHost, .fill, .shell, .unknown: false
                }
            }
            || draft.content.paints.values.contains { paintRange($0) == .extended }
        return extended ? .extended : .standard
    }

    /// The colors that the snapshot behind `handle` shows here.
    private func snapshotRange(_ handle: UInt64) -> ContentRange {
        resourceHost.snapshots.resolve(SnapshotHandle(raw: handle), in: retiredSnapshots)
            .map { snapshots.range(of: $0.texture.raw) } ?? .standard
    }

    package func compositionHistory(outputID: UInt64) -> CompositionHistory {
        kept.history(of: outputID)
    }
}
