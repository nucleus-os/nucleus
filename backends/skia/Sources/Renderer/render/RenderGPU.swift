package import NucleusRendering
import SkiaGraphiteBridge

/// Graphite borrows the GPU allocation. All views of this attachment
/// share its allocation lifetime and the first GPU reader's acquire.
@safe package final class ScanoutSource {
    /// What the device that made this knows the attachment as.
    package let attachment: AnyObject
    let submit: (nucleus.skia.Recording, UInt64) -> nucleus.skia.SubmissionResult

    package init(
        of attachment: AnyObject,
        submit: @escaping (nucleus.skia.Recording, UInt64) -> nucleus.skia.SubmissionResult
    ) {
        self.attachment = attachment
        unsafe self.submit = submit
    }
}

/// One queue owns retirement for all drawing and external image uses.
package protocol RenderDevice: AnyObject {
    /// Release every retired resource whose last use is no newer than
    /// `completedSerial`. Returns the client surfaces whose retired imports were
    /// released, in ascending retirement order.
    func releaseResources(completedThrough completedSerial: UInt64) -> [UInt64]

    /// Release every per-client resource immediately: the core is shutting
    /// down and has dropped every Graphite object that sampled them. Returns
    /// the client surfaces whose retired imports were released.
    func releaseAllClientResources() -> [UInt64]

    /// Block until every submitted command on the queue has completed.
    func waitForIdle()

    /// How much memory the device has for images, shared with every other
    /// program on it; 0 when it does not say.
    var memoryBytes: UInt64 { get }

    /// How many allocations of it one program may have at once; the largest
    /// number where only their bytes count.
    var memoryAllocations: UInt32 { get }

    /// Whether that memory is the system's, so that an image the device lets
    /// go of leaves more of it for other programs.
    var sharesSystemMemory: Bool { get }
}

package protocol GraphiteDrawing: AnyObject {
    /// The image one frame records into. The presentation backend owns it and
    /// lends it to the core for exactly one recorded frame.
    associatedtype FrameTarget

    /// The Graphite context over this device. It changes only through
    /// `recreateGraphiteContext()`.
    var graphiteContext: nucleus.skia.GraphiteContext { get }

    /// Whether the device is lost: its driver reported it, or a wait on its
    /// queue found it. Nothing more runs on it.
    var isDeviceLost: Bool { get }

    /// Replace an abandoned Graphite context. The core has already dropped
    /// every object of the old context, and the device drops its own images
    /// of client content before the old context goes. The client content
    /// itself stays on the device for the replacement to wrap. Returns false
    /// when the device cannot produce a usable context; the old context stays
    /// released.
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

    /// Whether another device reads a frame copy's target, so that the queue
    /// gives the image up once the copy is drawn.
    static var handsOverCopies: Bool { get }

    /// Give `copy`, the wrap of a frame copy's target drawn by earlier
    /// submissions, to whoever reads it. `recording` draws nothing. Called
    /// only where `handsOverCopies` is true.
    func handOver(
        _ copy: nucleus.skia.Surface, recording: nucleus.skia.Recording,
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult
}

package protocol GraphiteImageExchange: AnyObject {
    /// An externally produced image that a client surface displays. The backend
    /// imports it and owns the import until the core retires it.
    associatedtype ClientImage

    /// Whether the next submission sampling `clientSurfaceID` must wait for the
    /// client's producer to finish writing it.
    func hasPendingAcquire(forClientSurface clientSurfaceID: UInt64) -> Bool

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

    /// The client surface no longer displays its import: retire it at
    /// `submissionSerial`, the last submission that may sample it.
    func retireClientImage(
        forClientSurface clientSurfaceID: UInt64,
        at submissionSerial: UInt64)

    /// The client surface is gone: drop its unsubmitted acquire and retire its
    /// import at `submissionSerial`.
    func releaseClientSurface(_ clientSurfaceID: UInt64, at submissionSerial: UInt64)

    /// Each client surface's current content wrapped for `recorder`, the
    /// recorder of a context that replaced one on a healthy device. The
    /// device kept its imports and textures, with their pixels and pending
    /// acquires, so no client commits again. A surface whose wrap fails is
    /// left out and shows nothing until its client commits again.
    func wrapClientSurfaces(for recorder: nucleus.skia.Recorder) -> [ClientSurfaceWrap]
}

/// A client surface's current content, wrapped for one recorder.
@safe package struct ClientSurfaceWrap {
    package var clientSurfaceID: UInt64
    package var image: nucleus.skia.Image
    package var width: Int32
    package var height: Int32

    package init(clientSurfaceID: UInt64, image: nucleus.skia.Image, width: Int32, height: Int32) {
        self.clientSurfaceID = clientSurfaceID
        unsafe self.image = image
        self.width = width
        self.height = height
    }
}

/// Only integrations accepting CPU-written client buffers need transfers.
package protocol ClientUploadQueue: AnyObject {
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
    /// While tracing, report the transfer interval only after the existing
    /// retirement fence signals. Nil means timestamps were unavailable.
    func submitClientUploads(measure: ((UInt64?) -> Void)?) -> Bool
}

package protocol ScanoutImageExchange: AnyObject {
    /// Pin the accepted direct image. Display and GPU reads wait independently.
    func scanoutSource(forClientSurface clientSurfaceID: UInt64) -> ScanoutSource?
}
