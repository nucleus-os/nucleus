// The GPU backend boundary of the render core. `RenderCore` records every frame
// through Skia Graphite and never names a GPU API; a conforming backend owns the
// device, the queue, the Graphite context built over them, and every resource
// whose type belongs to that API. Vulkan (`NucleusRendererVulkan`) and Metal
// (`NucleusRendererMetal`) implement it.
//
// Completion is backend-neutral: the core polls Graphite's submission serial
// and hands the completed serial to `releaseResources(completedThrough:)`.

import NucleusSkiaGraphiteBridge

/// Graphite borrows the GPU allocation. All views of this attachment
/// share its allocation lifetime and the first GPU reader's acquire.
@MainActor
@safe package final class ScanoutSource {
    let submit: (nucleus.skia.Recording, UInt64) -> nucleus.skia.SubmissionResult

    package init(
        submit: @escaping (nucleus.skia.Recording, UInt64) -> nucleus.skia.SubmissionResult
    ) {
        unsafe self.submit = submit
    }
}

/// One GPU device, its presentation queue, and the Graphite context over them.
///
/// The core holds the backend by reference for its whole lifetime: the backend
/// owns device state and per-client resources that outlive any one frame, and
/// the presentation backends built on the same device share it.
///
/// LIFETIME CONTRACT: every object built on the device, the Graphite context
/// and each of its recorders, surfaces, and images included, keeps the device
/// alive, so objects release in any order. Releasing the backend waits for its
/// queue before the resources it owns release.
@MainActor
package protocol RenderGPU: AnyObject {
    /// The image one frame records into. The presentation backend owns it and
    /// lends it to the core for exactly one recorded frame.
    associatedtype FrameTarget

    /// An externally produced image that a client surface displays. The backend
    /// imports it and owns the import until the core retires it.
    associatedtype ClientImage

    /// The Graphite context over this device. It changes only through
    /// `recreateGraphiteContext()`.
    var graphiteContext: nucleus.skia.GraphiteContext { get }

    /// Replace an abandoned Graphite context. The core has already dropped
    /// every object of the old context. Returns false when the device cannot
    /// produce a usable context; the old context stays released.
    func recreateGraphiteContext() -> Bool

    /// Wrap `target` as a Graphite render target for one frame. Returns nil when
    /// the target cannot be wrapped or cannot honour its submission contract,
    /// before anything is recorded.
    func makeSurface(
        for target: FrameTarget,
        recorder: nucleus.skia.Recorder
    ) -> nucleus.skia.Surface?

    /// Submit one recording that draws into `surface`, the wrap of `target`,
    /// with the target's wait and signal objects and the pending acquires of
    /// `clientSurfaceIDs`. A successful submission consumes those acquires and
    /// retires them at `submissionSerial`.
    func submit(
        _ recording: nucleus.skia.Recording,
        into target: FrameTarget,
        surface: nucleus.skia.Surface,
        waitingOnClientSurfaces clientSurfaceIDs: [UInt64],
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult

    /// Submit renderer-owned work that targets no presentation image, under the
    /// same client-acquire contract as a frame submission.
    func submitOffscreen(
        _ recording: nucleus.skia.Recording,
        waitingOnClientSurfaces clientSurfaceIDs: [UInt64],
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult

    /// Whether the next submission sampling `clientSurfaceID` must wait for the
    /// client's producer to finish writing it.
    func hasPendingAcquire(forClientSurface clientSurfaceID: UInt64) -> Bool

    /// Pin the accepted direct image. Display and GPU reads wait independently.
    func scanoutSource(forClientSurface clientSurfaceID: UInt64) -> ScanoutSource?

    /// Import `image` as the content of `clientSurfaceID` and wrap it as a
    /// sampleable Graphite image. On success the backend owns the import, the
    /// client's previous import retires at `previousRetirementSerial`, and the
    /// image's pending acquire replaces any earlier one.
    func importClientImage(
        _ image: ClientImage,
        forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder,
        retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image?

    /// Storage of `byteCount` bytes that a writer outside the renderer fills
    /// with a client image, or nil when the backend stages none.
    func makeClientStaging(byteCount: Int) -> (any ClientStaging)?

    /// Add `upload` to the transfers the next `submitClientUploads` carries
    /// and return the image of the client surface's texture, which holds the
    /// upload once that submission is made. A texture the upload replaces
    /// retires at `previousRetirementSerial`. Returns nil when the upload
    /// carries rows alone and the surface has no texture holding their
    /// image, or when the backend cannot make a texture; nothing is then
    /// added.
    func stageClientUpload(
        _ upload: ClientUpload,
        forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder,
        retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image?

    /// Submit the staged uploads as one submission on the queue, ahead of the
    /// frame that samples their textures. The backend keeps each upload's
    /// lease until its transfer completes. Returns false when nothing was
    /// submitted; the staged uploads are then dropped and every client
    /// surface displays what it did.
    func submitClientUploads() -> Bool

    /// The client surface no longer displays its import: retire it at
    /// `submissionSerial`, the last submission that may sample it.
    func retireClientImage(
        forClientSurface clientSurfaceID: UInt64,
        at submissionSerial: UInt64)

    /// The client surface is gone: drop its unsubmitted acquire and retire its
    /// import at `submissionSerial`.
    func releaseClientSurface(_ clientSurfaceID: UInt64, at submissionSerial: UInt64)

    /// Release every retired resource whose last use is no newer than
    /// `completedSerial`. Returns the client surfaces whose retired imports were
    /// released, in ascending retirement order.
    func releaseResources(completedThrough completedSerial: UInt64) -> [UInt64]

    /// Release every per-client resource immediately: the core is discarding the
    /// Graphite context that sampled them. Returns the client surfaces whose
    /// retired imports were released.
    func releaseAllClientResources() -> [UInt64]

    /// Block until every submitted command on the queue has completed.
    func waitForIdle()
}
