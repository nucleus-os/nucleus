package import NucleusRendering
package import NucleusGraphics
package import RenderModel

/// One DMA-BUF plane. The file descriptor is borrowed for the synchronous
/// service call; the render owner duplicates it before returning when retained.
package struct RenderDmabufPlane: Equatable, Sendable {
    package let fd: Int32
    package let offset: UInt32
    package let stride: UInt32

    package init(fd: Int32, offset: UInt32, stride: UInt32) {
        self.fd = fd
        self.offset = offset
        self.stride = stride
    }
}

/// A client's DRM syncobj timeline as the renderer imported it. The kernel
/// handle is destroyed with the last reference, and every sync point on the
/// timeline retains it, so a point can always be waited on or signaled.
@MainActor
package protocol RenderSyncobjTimeline: AnyObject, Sendable {
    func signal(point: UInt64)
}

/// A point on an imported syncobj timeline.
package struct RenderSyncPoint: Equatable, Sendable {
    package let timeline: any RenderSyncobjTimeline
    package let point: UInt64

    package init(timeline: any RenderSyncobjTimeline, point: UInt64) {
        self.timeline = timeline
        self.point = point
    }

    package static func == (lhs: RenderSyncPoint, rhs: RenderSyncPoint) -> Bool {
        lhs.timeline === rhs.timeline && lhs.point == rhs.point
    }
}

/// One immutable set of DMA-BUF planes. Descriptor and protocol numbers
/// can both be recycled while a previous import is still retiring.
package final class RenderBufferIdentity: Sendable, Equatable {
    package init() {}
    package static func == (lhs: RenderBufferIdentity, rhs: RenderBufferIdentity) -> Bool {
        lhs === rhs
    }
}

package struct RenderDmabufImport: Equatable, Sendable {
    package let identity: RenderBufferIdentity
    package let previousClientSurfaceID: UInt32
    package let width: UInt32
    package let height: UInt32
    package let drmFormat: UInt32
    package let modifier: UInt64
    package let planes: [RenderDmabufPlane]
    /// The surface's generation of this content. A frame that reads it
    /// reports it with its contribution.
    package let content: UInt64
    package let acquire: RenderSyncPoint?
    package let release: RenderSyncPoint?

    package init(
        identity: RenderBufferIdentity,
        previousClientSurfaceID: UInt32,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        modifier: UInt64,
        planes: [RenderDmabufPlane],
        content: UInt64,
        acquire: RenderSyncPoint? = nil,
        release: RenderSyncPoint? = nil
    ) {
        self.identity = identity
        self.previousClientSurfaceID = previousClientSurfaceID
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
        self.content = content
        self.acquire = acquire
        self.release = release
    }
}

package struct RenderDmabufProbe: Equatable, Sendable {
    package let width: UInt32
    package let height: UInt32
    package let drmFormat: UInt32
    package let modifier: UInt64
    package let planes: [RenderDmabufPlane]

    package init(
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        modifier: UInt64,
        planes: [RenderDmabufPlane]
    ) {
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
    }
}

package struct RenderDmabufFormat: Equatable, Sendable {
    package let format: UInt32
    package let modifier: UInt64

    package init(format: UInt32, modifier: UInt64) {
        self.format = format
        self.modifier = modifier
    }
}

/// The layouts a client buffer can take to scan out on one output's primary
/// plane, and the KMS device that scans it out.
package struct RenderDmabufScanoutTranche: Equatable, Sendable {
    package let device: UInt64
    package let formats: [RenderDmabufFormat]

    package init(device: UInt64, formats: [RenderDmabufFormat]) {
        self.device = device
        self.formats = formats
    }
}

package struct RenderGammaRamp: Equatable, Sendable {
    package let outputID: UInt64
    package let red: [UInt16]
    package let green: [UInt16]
    package let blue: [UInt16]

    package init(
        outputID: UInt64,
        red: [UInt16],
        green: [UInt16],
        blue: [UInt16]
    ) {
        self.outputID = outputID
        self.red = red
        self.green = green
        self.blue = blue
    }
}

package struct RenderCaptureRegion: Equatable, Sendable {
    package let x: Int32
    package let y: Int32
    package let width: Int32
    package let height: Int32

    package init(x: Int32, y: Int32, width: Int32, height: Int32) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// A client DMA-BUF a frame copy draws into.
package struct RenderDmabufDestination: Equatable, Sendable {
    package let drmFormat: UInt32
    package let modifier: UInt64
    package let planes: [RenderDmabufPlane]

    package init(drmFormat: UInt32, modifier: UInt64, planes: [RenderDmabufPlane]) {
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
    }
}

/// Where a frame copy puts its BGRA pixels.
package enum RenderFrameCopyDestination: Equatable, Sendable {
    /// A client DMA-BUF the frame's submission draws the copy into.
    case dmabuf(RenderDmabufDestination)
    /// Shared memory at `offset` in `fd`, rows `stride` bytes apart, which a
    /// worker writes once the GPU finishes. The renderer maps it for the
    /// copy's life; the caller keeps `fd`.
    case memory(fd: Int32, offset: Int, stride: Int)
    /// Rows the copy hands over on completion, for memory only the main
    /// actor may write.
    case pixels
}

/// A copy of an output's next frame, scaled on the GPU to `width`×`height`.
package struct RenderFrameCopy: Equatable, Sendable {
    package let outputID: UInt64
    /// The output pixels the copy shows; nil for the whole output.
    package let sourceRegion: RenderCaptureRegion?
    package let width: UInt32
    package let height: UInt32
    package let destination: RenderFrameCopyDestination
    /// The cursor drawn into the copy; nil for none.
    package let cursor: OutputCursor?
    /// Whether the copy waits for a frame that changes what the output
    /// shows, rather than asking for a frame.
    package let waitsForChange: Bool

    package init(
        outputID: UInt64, sourceRegion: RenderCaptureRegion? = nil, width: UInt32,
        height: UInt32, destination: RenderFrameCopyDestination,
        cursor: OutputCursor? = nil, waitsForChange: Bool = false
    ) {
        self.outputID = outputID
        self.sourceRegion = sourceRegion
        self.width = width
        self.height = height
        self.destination = destination
        self.cursor = cursor
        self.waitsForChange = waitsForChange
    }
}

/// A copy of one window's layers as a published scene holds them: the layers under
/// `rootLayerID` in `contextID`, over the logical rectangle given, drawn at
/// `outputID`'s resources into `width`×`height` pixels.
package struct RenderLayerCopy: Equatable, Sendable {
    package let contextID: UInt32
    package let rootLayerID: UInt64
    package let outputID: UInt64
    package let logicalX: Double
    package let logicalY: Double
    package let logicalWidth: Double
    package let logicalHeight: Double
    package let width: UInt32
    package let height: UInt32
    package let destination: RenderFrameCopyDestination

    package init(
        contextID: UInt32, rootLayerID: UInt64, outputID: UInt64, logicalX: Double,
        logicalY: Double, logicalWidth: Double, logicalHeight: Double, width: UInt32,
        height: UInt32, destination: RenderFrameCopyDestination
    ) {
        self.contextID = contextID
        self.rootLayerID = rootLayerID
        self.outputID = outputID
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.width = width
        self.height = height
        self.destination = destination
    }
}

/// A finished frame copy's BGRA rows, premultiplied.
package protocol RenderFrameCopyPixels: AnyObject, Sendable {
    var width: Int { get }
    var height: Int { get }
    var rowBytes: Int { get }
    func withRows(_ body: (borrowing Span<UInt8>) -> Bool) -> Bool
    /// Copy the rows into `destination`, `stride` bytes apart. False when
    /// they do not fit.
    func copy(into destination: UnsafeMutableRawBufferPointer, stride: Int) -> Bool
}

/// What became of a frame copy: how its frame showed, then `copied` or
/// `failed`; or `failed` alone.
@MainActor
package enum RenderFrameCopyEvent {
    /// The copy holds a frame the backend accepted. `frame` numbers the
    /// output's frames, one more than the frame before, and the reply to the
    /// request that frame answers carries the same number; `damage` is what
    /// the frame changed since the one before, in output pixels, nil when it
    /// may have changed everything.
    case presented(directScanout: Bool, frame: UInt64, damage: [RenderCaptureRegion]?)
    /// The copy holds what the output already showed, frame number `frame`.
    case unchanged(frame: UInt64)
    /// The copy's pixels are in place; for a `.pixels` destination, these.
    case copied((any RenderFrameCopyPixels)?)
    case failed
}

/// Pixels read back from a client texture.
package struct RenderPixelCapture: Equatable, Sendable {
    package var pixels: [UInt8]
    package let width: Int
    package let height: Int

    package init(pixels: [UInt8], width: Int, height: Int) {
        self.pixels = pixels
        self.width = width
        self.height = height
    }
}

/// An immutable renderer-owned surface capture. `handle` names it as retained
/// `.snapshot` layer content, not a client surface id.
///
/// Releasing the last reference releases the capture. The release retains the
/// renderer that holds the capture, so a holder may drop its snapshots in any
/// order relative to the renderer's other owners.
@MainActor
package final class CapturedSurfaceSnapshot {
    package let handle: UInt64
    package let width: UInt32
    package let height: UInt32
    private let release: @MainActor (UInt64) -> Void

    /// - Parameter release: Releases the capture named by `handle`; it retains
    ///   whatever holds the capture.
    package init(
        handle: UInt64, width: UInt32, height: UInt32,
        release: @escaping @MainActor (UInt64) -> Void
    ) {
        self.handle = handle
        self.width = width
        self.height = height
        self.release = release
    }

    isolated deinit { release(handle) }
}

/// Publishes the retained scene for a render request no frame carries, such as
/// a copy of one window.
@MainActor
package protocol CurrentScenePublisher: AnyObject {
    /// Publish the scene as it is now, under the lock composition of this
    /// moment, for the caller to hand to the render service. Nil when the
    /// scene has no room for another publication yet.
    func publishCurrentScene() -> ScenePublication?
}

/// The required render service used by the Wayland substrate. All ownership stays
/// on the compositor main actor; GPU captures complete only when the host polls
/// capture work between reactor waits.
@MainActor
package protocol CompositorRenderService: AnyObject {
    /// Memory of `byteCount` bytes the Wayland display copies a client image
    /// into for `importShm`, or nil when the renderer stages none.
    func makeClientStaging(byteCount: Int) -> (any ClientStaging)?
    /// Show `upload`, an image in staging this service made, from the next
    /// frame. The renderer keeps the upload's lease until its transfer
    /// completes, and its receipt says what became of it. `content` is the
    /// surface's generation of the image, which a frame that reads it
    /// reports with its contribution.
    func importShm(previousClientSurfaceID: UInt32, upload: ClientUpload, content: UInt64)
        -> UInt32
    /// The final reader retires this exact attachment, including on
    /// rejection. One surface can have several outstanding attachments.
    func importDmabuf(
        _ request: RenderDmabufImport, retired: @escaping @MainActor () -> Void
    ) -> UInt32
    func releaseClientSurface(_ id: UInt32)
    var prepareColorSpace: @Sendable (SurfaceColorSpace) -> SurfaceColorSpace? { get }
    /// Read `id`'s buffers in `space`, from the one it shows now on; nil
    /// reads them as sRGB. Returns false, reading them as sRGB, when the
    /// renderer cannot convert from `space`.
    @discardableResult
    func setSurfaceColorSpace(_ id: UInt32, _ space: SurfaceColorSpace?) -> Bool

    func dmabufFormats() -> [RenderDmabufFormat]
    var dmabufMainDevice: UInt64 { get }
    /// The primary-plane layouts of `outputID` the renderer also samples, so a
    /// buffer in one composites when direct scanout is blocked; nil when the
    /// output has no attached plane or they share none.
    func dmabufScanoutTranche(outputID: UInt64) -> RenderDmabufScanoutTranche?
    func probeDmabuf(_ request: RenderDmabufProbe) -> Bool

    var presentationClockID: UInt32 { get }
    func gammaRampSize(outputID: UInt64) -> UInt32
    func applyGamma(_ ramp: RenderGammaRamp) -> Bool
    func clearGamma(outputID: UInt64)
    func forcePresent(outputID: UInt64)
    /// Shift every output's white to `kelvin`, or stop shifting it for nil.
    /// Returns whether anything changed; the caller then requests frames.
    func setNightLight(kelvin: Double?) -> Bool

    /// Import a client's syncobj timeline; nil when `fd` is not one.
    func importSyncobjTimeline(fd: Int32) -> (any RenderSyncobjTimeline)?
    /// A descriptor, owned by the caller, that turns readable once `acquire`
    /// signals: the client's rendering into the buffer committed with it has
    /// finished. Nil when one cannot be made. The fence is asked to signal by
    /// `deadlineNs` on `CLOCK_MONOTONIC`, the latch it must make.
    func readinessDescriptor(acquire: RenderSyncPoint, deadlineNs: UInt64) -> Int32?
    /// A descriptor, owned by the caller, that turns readable once the
    /// writes the DMA-BUF `planeFD`'s implicit reservation holds have
    /// finished. Nil when one cannot be made. Its fences are asked to signal
    /// by `deadlineNs` on `CLOCK_MONOTONIC`, the latch they must make.
    func readinessDescriptor(dmabufPlane planeFD: Int32, deadlineNs: UInt64) -> Int32?

    /// Copy `copy.outputID`'s next frame, which renders for it even when
    /// nothing on the output changed, unless the copy waits for a change.
    /// `onEvent` is never called from this call. Returns the copy's id, or
    /// nil when the copy is refused.
    @discardableResult
    func requestFrameCopy(
        _ copy: RenderFrameCopy,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) -> UInt64?
    /// Make the copy `id`, waiting for a change, take its output's next
    /// frame instead, with `cursor` drawn into it. False when it no longer
    /// waits.
    @discardableResult
    func releaseWaitingFrameCopy(_ id: UInt64, cursor: OutputCursor?) -> Bool
    /// Draw `copy`'s layers as `publication` holds them into its destination,
    /// without waiting for a frame. `onEvent` reports `.unchanged(frame: 0)`
    /// then the outcome; it is never called from this call. Returns the copy's
    /// id for `cancelFrameCopy`, or nil when the copy is refused, as it is
    /// while the session is locked. The service takes `publication` either
    /// way.
    @discardableResult
    func requestLayerCopy(
        _ copy: RenderLayerCopy, of publication: ScenePublication,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) -> UInt64?
    /// Stop `id`'s events; work already submitted for it still completes.
    func cancelFrameCopy(_ id: UInt64)
    @discardableResult
    func beginReadSurface(
        clientSurfaceID: UInt32,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) -> UInt64?
    var gpuWorkPollDelay: UInt64? { get }
    var captureWorkStalled: Bool { get }
    func pollGpuWork()
    func cancelCapture(_ requestID: UInt64)

    func captureSurfaceSnapshot(clientSurfaceID: UInt32) -> CapturedSurfaceSnapshot?
    var liveSnapshotCount: Int { get }
}
