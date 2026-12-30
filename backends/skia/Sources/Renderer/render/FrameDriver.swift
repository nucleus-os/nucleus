package import FrameExecution
internal import FramePlanning
package import NucleusGraphics
internal import NucleusRendering
internal import RenderModel
import SkiaGraphiteBridge
import Tracy

#if canImport(Glibc)
import Glibc
#endif

/// Owns what frames sample on one Graphite context: the recorder that
/// paintings are drawn with, decoded pictures and the copies of what clients
/// show. A `FrameComposer` draws the frames, and what is no output's frame,
/// with it. It belongs to its core's owner, with the C++ RAII values it holds;
/// `shutdown` lets go of them before the context goes.
///
/// Everything painted or uploaded through the recorder is recorded, and reaches
/// the GPU only when the recording that carries it is submitted. The driver
/// alone turns what was recorded into a recording, through `submitContent` or
/// `discardContent`, and tells the owner of the pictures what became of it: a
/// texture whose recording is discarded was never filled, so its owner forgets
/// it and fills another. The composer does so for the paintings.
@safe package final class FrameDriver {
    let resourceHost: SwiftResourceHost
    let context: nucleus.skia.GraphiteContext
    /// Whether each pass of a timed submission is timed too.
    package let timesPasses: Bool
    /// Only a window timing probe pays for a clock read around every paint.
    package internal(set) var timesPaintings = false
    /// Records paintings and uploads. Only the driver snaps it.
    package let recorder: nucleus.skia.Recorder
    /// The bound on all that is kept for frames, by the composer too. What
    /// Graphite keeps for its own use has a budget of its own.
    package let storage: ImageStorage
    /// What the composer keeps of the frames that displays are given.
    private var kept: (any FrameKeeper)?
    /// Whether the recording being made fills images of the composer's.
    package private(set) var fillsImages = false
    /// What clients show, which the device holds and outlasts this.
    private let clients: ClientImages
    let snapshots: SnapshotImages
    /// The `snapshots` that nothing shows any more. They belong to this
    /// driver: one that retires after the context was replaced names nothing
    /// the next driver holds.
    let retiredSnapshots = RetiredTextures()
    /// Owns CPU decode, upload, resident images, dependency versions, and the
    /// exact outputs waiting on each resource.
    let imageResources: ImageResourceManager
    let compiledEffects = CompiledEffects()

    /// `limits` bound the images made for frames. A device of unknown memory
    /// is taken for a small one.
    init?(
        context: nucleus.skia.GraphiteContext,
        clients: ClientImages,
        resourceHost: SwiftResourceHost,
        wakeSink: any AsyncRenderWakeSink,
        limits: ImageStorage.Limits = .init(deviceBytes: 0)
    ) {
        guard unsafe context.isValid() else { return nil }
        let recorder = unsafe context.makeRecorder()
        guard unsafe recorder.isValid() else { return nil }
        unsafe self.context = unsafe context
        self.clients = clients
        self.resourceHost = resourceHost
        unsafe self.recorder = unsafe recorder
        let storage = ImageStorage(limits: limits)
        self.storage = storage
        self.snapshots = SnapshotImages(storage: storage)
        self.imageResources = ImageResourceManager(
            decodeQueue: ImageDecodeQueue(wakeSink: wakeSink), storage: storage,
            uploadOperation: { _ in .unavailable })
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

    /// Have `composer` draw the frames, before the first of them.
    func compose<Composer: FrameComposer>(with composer: Composer) {
        precondition(composer.kept.storage === storage, "one bound on what a device holds")
        kept = composer.kept
        imageResources.uploadOperation = { [weak composer] in
            composer?.upload($0) ?? .unavailable
        }
    }

    /// Drop GPU-backed images before the context tears down (lifetime invariant).
    func shutdown() {
        imageResources.shutdown()
        snapshots.removeAll()
        compiledEffects.removeAll()
    }

    // MARK: - Recordings

    /// The context, unlike any other in its process.
    package var contextID: UInt64 { unsafe context.contextID() }

    /// What the paintings of `content` draw, but for their pictures.
    package func paintSources(of content: FrameContent) -> PaintSources {
        PaintSources(
            effects: content.effects, compiled: compiledEffects,
            versions: imageResources.dependencies, range: paintRange)
    }

    /// The recording being made fills an image of the composer's.
    package func didFillImage() { fillsImages = true }

    /// Give everything recorded since the last recording to `submit`, which
    /// submits it to the context for the composer to sample. Nil when Graphite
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

    /// Pictures of a discarded recording were never filled, and are uploaded
    /// again.
    private func settleContent(isSubmitted: Bool) {
        fillsImages = false
        if isSubmitted {
            imageResources.recordingSubmitted()
        } else {
            imageResources.recordingDiscarded()
        }
    }

    /// Let go of what Graphite keeps for reuse.
    package func freeUnusedResources() {
        unsafe recorder.freeUnusedResources()
        unsafe context.freeUnusedResources()
    }

    /// The system is short of memory: let go of every image that can be drawn
    /// again and that nothing reads, and of what Graphite keeps for reuse.
    func relieveMemory() {
        storage.relieve()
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

    // MARK: - Pictures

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

    /// The decoded pictures that the composer has no image of.
    var picturesOnlyGraphiteDraws: Set<UInt64> { imageResources.withoutNative }

    func imageResidency(handle: UInt64) -> RenderImageResidency {
        imageResources.residency(for: handle)
    }

    func imageFailure(handle: UInt64) -> ImageDecodeFailure? {
        imageResources.failure(for: handle)
    }

    /// Take the changes made to the images `scene` draws, before any frame of
    /// it is drafted. What was painted from them is painted again.
    func updateImages(of scene: CompiledScene) {
        let mutations = resourceHost.images.takeMutations()
        imageResources.apply(mutations)
        for id in scene.affected(by: mutations) { kept?.releasePaintings(ofLayer: id) }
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
            || (draft.plan.resourceSummary.hasOtherTextures
                && draft.plan.resourceSummary.textureReferences.contains {
                    switch $0.role {
                    case .content: clients.format(of: $0.handle.raw)?.range == .extended
                    case .snapshot: snapshotRange($0.handle.raw) == .extended
                    case .paint, .remoteHost, .fill, .shell, .unknown: false
                    }
                })
            || draft.content.paints.dynamic.values.contains { paintRange($0) == .extended }
        return extended ? .extended : .standard
    }

    /// The colors that the snapshot behind `handle` shows here.
    private func snapshotRange(_ handle: UInt64) -> ContentRange {
        resourceHost.snapshots.resolve(SnapshotHandle(raw: handle), in: retiredSnapshots)
            .map { snapshots.range(of: $0.texture.raw) } ?? .standard
    }

    package func compositionHistory(outputID: UInt64) -> CompositionHistory {
        kept?.history(of: outputID) ?? CompositionHistory()
    }
}
