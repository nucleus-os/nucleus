package import FrameExecution
package import BitmeadowRendering
import SkiaGraphiteBridge

/// A client's buffer that a display was given. All views of the attachment
/// share its allocation lifetime and the first GPU reader's acquire.
package final class ScanoutSource {
    /// What the device that made this knows the attachment as.
    package let attachment: AnyObject

    package init(of attachment: AnyObject) { self.attachment = attachment }
}

/// One queue owns retirement for all drawing and external image uses.
package protocol RenderDevice: AnyObject {
    /// Release every retired resource whose last use is no newer than
    /// `completedSerial`. Returns the client surfaces whose retired imports were
    /// released, in ascending retirement order.
    func releaseResources(completedThrough completedSerial: UInt64) -> [UInt64]

    /// Release every per-client resource immediately: the core is shutting
    /// down, and no frame samples them any more. Returns the client surfaces
    /// whose retired imports were released.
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

/// Graphite draws the content that frames sample. A `FrameComposer` draws the
/// frames.
package protocol GraphiteDrawing: AnyObject {
    /// The image one frame is drawn into. The presentation backend owns it and
    /// lends it to the core for exactly one frame.
    associatedtype FrameTarget

    /// The Graphite context over this device. It changes only through
    /// `recreateGraphiteContext()`.
    var graphiteContext: bitmeadow.skia.GraphiteContext { get }

    /// Whether the device is lost: its driver reported it, or a wait on its
    /// queue found it. Nothing more runs on it.
    var isDeviceLost: Bool { get }

    /// Replace an abandoned Graphite context. The core has already dropped
    /// every object of the old context. What clients show belongs to the
    /// device and stays. Returns false when the device cannot produce a usable
    /// context; the old context stays released.
    func recreateGraphiteContext() -> Bool
}

package protocol ClientImageExchange: AnyObject {
    /// An externally produced image that a client surface displays. The backend
    /// imports it and owns the import until the core retires it.
    associatedtype ClientImage

    /// Whether the next submission sampling `clientSurfaceID` must wait for the
    /// client's producer to finish writing it.
    func hasPendingAcquire(forClientSurface clientSurfaceID: UInt64) -> Bool

    /// Import `image` as the content of `clientSurfaceID` and return its size
    /// and the colors it stores. On success the backend owns the import, the
    /// client's previous import retires at `previousRetirementSerial`, and the
    /// image's pending acquire replaces any earlier one.
    func importClientImage(
        _ image: ClientImage,
        forClientSurface clientSurfaceID: UInt64,
        retiringPreviousAt previousRetirementSerial: UInt64
    ) -> CompositionFormat?

    /// The client surface no longer displays its import: retire it at
    /// `submissionSerial`, the last submission that may sample it.
    func retireClientImage(
        forClientSurface clientSurfaceID: UInt64,
        at submissionSerial: UInt64)

    /// The client surface is gone: drop its unsubmitted acquire and retire its
    /// import at `submissionSerial`.
    func releaseClientSurface(_ clientSurfaceID: UInt64, at submissionSerial: UInt64)
}

/// Only integrations accepting CPU-written client buffers need transfers.
package protocol ClientUploadQueue: AnyObject {
    /// Storage of `byteCount` bytes that a writer outside the renderer fills
    /// with a client image, or nil when the backend stages none.
    func makeClientStaging(byteCount: Int) -> (any ClientStaging)?

    /// Add `upload` to the transfers the next `submitClientUploads` carries
    /// and return the size of the client surface's texture and the colors it
    /// stores. The texture holds the upload once that submission is made. One
    /// the upload replaces retires at `previousRetirementSerial`. Returns nil
    /// when the upload carries rows alone and the surface has no texture
    /// holding their image, or when the backend cannot make a texture;
    /// nothing is then added.
    func stageClientUpload(
        _ upload: ClientUpload,
        forClientSurface clientSurfaceID: UInt64,
        retiringPreviousAt previousRetirementSerial: UInt64
    ) -> CompositionFormat?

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
