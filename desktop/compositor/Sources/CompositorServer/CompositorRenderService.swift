package import NucleusRendering
package import NucleusGraphics
package import RenderModel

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

/// What a DMA-BUF already shows, so that a copy into it draws only the rest.
package struct RenderCopyContents: Equatable, Sendable {
    /// The number of the output's frame it holds.
    package let frame: UInt64
    /// Its pixels that hold something else.
    package let stale: [RenderCaptureRegion]

    package init(frame: UInt64, stale: [RenderCaptureRegion]) {
        self.frame = frame
        self.stale = stale
    }
}

/// Where a frame copy puts its BGRA pixels.
package enum RenderFrameCopyDestination: Equatable, Sendable {
    /// A client DMA-BUF the frame's submission draws the copy into.
    case dmabuf(RenderDmabuf)
    /// Shared memory at `offset` in the file, rows `stride` bytes apart, which
    /// a worker writes once the GPU finishes.
    case memory(RenderDescriptor, offset: Int, stride: Int)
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
    /// What a DMA-BUF destination holds already; nil when that is unknown.
    package let contents: RenderCopyContents?
    /// The lock generation in force when the copy was asked for: it holds no
    /// frame of a scene published under an earlier one.
    package var lockGeneration: UInt64 = 0

    package init(
        outputID: UInt64, sourceRegion: RenderCaptureRegion? = nil, width: UInt32,
        height: UInt32, destination: RenderFrameCopyDestination,
        cursor: OutputCursor? = nil, waitsForChange: Bool = false,
        contents: RenderCopyContents? = nil
    ) {
        self.outputID = outputID
        self.sourceRegion = sourceRegion
        self.width = width
        self.height = height
        self.destination = destination
        self.cursor = cursor
        self.waitsForChange = waitsForChange
        self.contents = contents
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

/// What became of a frame or layer copy.
package enum RenderFrameCopyOutcome: Sendable {
    /// The copy's pixels are in place; for a `.pixels` destination, these.
    case copied((any RenderFrameCopyPixels)?)
    case failed
}

/// The copies one frame took, which the reply to the frame's request names.
/// They hold that frame, or what the output already showed where the frame
/// drew nothing new. Each copy's outcome comes by itself, before the reply or
/// after it.
package struct RenderTakenCopies: Equatable, Sendable {
    /// The names the requests gave their copies.
    package let ids: [UInt64]
    /// The number of the frame they hold. It counts the output's frames: one
    /// more than the frame before.
    package let frame: UInt64
    /// What that frame changed since the one before, in output pixels; nil
    /// when it may have changed everything.
    package let damage: [RenderCaptureRegion]?

    package init(ids: [UInt64], frame: UInt64, damage: [RenderCaptureRegion]?) {
        self.ids = ids
        self.frame = frame
        self.damage = damage
    }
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

/// The desktop's hold on a picture of a client surface, for layers to show as
/// `.snapshot` content. The desktop names the picture before it asks the
/// renderer for it, so a transition over it starts without waiting. Layers
/// draw nothing for the name until the renderer has taken the picture.
///
/// Releasing this hold leaves the picture to the layers and publications that
/// still show it.
@MainActor
package final class SurfaceSnapshot {
    package let handle: SnapshotHandle
    private let snapshots: SnapshotService

    package init(in snapshots: SnapshotService) {
        self.snapshots = snapshots
        handle = snapshots.reserve()
    }

    deinit { snapshots.release(handle) }
}

/// Publishes the retained scene for a render request no frame carries, such as
/// a copy of one window.
@MainActor
package protocol CurrentScenePublisher: AnyObject {
    /// Publish the scene as it is now, under the lock composition of this
    /// moment, for the caller to hand to the render service. Nil when the
    /// scene has no room for another publication yet.
    func publishCurrentScene() -> ScenePublication?
    /// The lock generation of a scene published at this moment.
    func currentLockGeneration() -> UInt64
}

/// What one render device can do. It is fixed when its renderer comes up, so
/// the desktop keeps it and answers clients without asking the renderer.
package struct RenderDeviceFacts: Sendable {
    /// The `dev_t` of the render node clients allocate on.
    package let mainDevice: UInt64
    /// The DMA-BUF layouts the renderer samples.
    package let sampledFormats: [RenderDmabufFormat]
    /// A client's color space as the renderer converts from it; nil when it
    /// cannot. It runs on any thread.
    package let prepareColorSpace: @Sendable (SurfaceColorSpace) -> SurfaceColorSpace?

    package init(
        mainDevice: UInt64, sampledFormats: [RenderDmabufFormat],
        prepareColorSpace: @escaping @Sendable (SurfaceColorSpace) -> SurfaceColorSpace?
    ) {
        self.mainDevice = mainDevice
        self.sampledFormats = sampledFormats
        self.prepareColorSpace = prepareColorSpace
    }
}

/// What the desktop asks of the renderer.
///
/// The desktop names every client surface, snapshot and request, so it never
/// waits for the renderer. The renderer takes requests in the order they were
/// made, the outputs' frame requests among them: a frame shows every image
/// sent before the desktop asked for it and none sent after. The desktop
/// hears each outcome in a later turn, and never from the call that asked.
///
/// Content the renderer cannot show leaves its surface blank, never on what
/// it showed before.
@MainActor
package protocol CompositorRenderService: AnyObject {
    /// The place in the server's `renderDevices` of the GPU that draws
    /// `outputID`; nil while no renderer draws it.
    func renderDevice(drawing outputID: UInt64) -> Int?

    /// Grant memory of `byteCount` bytes the Wayland display copies a client
    /// image into for `importShm`, or refuse with nil. Every request is
    /// answered once, so a display that no longer needs the memory still
    /// gets it to reuse or let go of.
    func requestClientStaging(
        byteCount: Int, answer: @escaping @MainActor ((any ClientStaging)?) -> Void)
    /// Run `free`, which lets go of staging this service granted, where the
    /// renderer makes and reads it, so freeing device memory never contends
    /// with either. `freed` follows it. A renderer that ended first only lets
    /// go of `free`.
    func releaseClientStaging(
        _ free: @escaping @Sendable () -> Void, freed: @escaping @MainActor () -> Void)
    /// Show `upload`, an image in staging this service granted, on client surface
    /// `id` from the next frame. The renderer keeps the upload's lease until
    /// its transfer completes, and its receipt says what became of it.
    /// `content` is the surface's generation of the image, which a frame that
    /// reads it reports with its contribution.
    func importShm(_ id: UInt32, upload: ClientUpload, content: UInt64)
    /// Show `upload` on client surface `id` on the GPU at `place` in
    /// `renderDevices` alone, which joined after the surface's newest commit
    /// went to every other GPU: the image of that commit, every row of it.
    func replayShm(_ id: UInt32, upload: ClientUpload, content: UInt64, on place: Int)
    /// Show `request`'s buffer from the next frame. `refused` reports that the
    /// renderer cannot, at once or after the buffer showed, when a device
    /// that replaced a lost one cannot import it again; the content has
    /// then left the screen. `retired` reports once, refused or not, when nothing
    /// reads this attachment any more, which a refused one's may be at once:
    /// one surface can have several outstanding.
    func importDmabuf(
        _ request: RenderDmabufImport, refused: @escaping @MainActor () -> Void,
        retired: @escaping @MainActor () -> Void)
    /// Show client surface `id`'s newest buffer, of generation `content` and
    /// in `layout`, on the GPUs at `places` in `renderDevices`, which have
    /// nothing of it to show: they do not sample that layout, or joined after
    /// the client committed the buffer. A GPU among `sources`, which heard of
    /// the buffer, that samples it copies its image once into memory they
    /// read, and they show that until the client commits a buffer they
    /// sample. They show nothing of the surface when no such GPU can copy it.
    func carryDmabuf(
        _ id: UInt32, layout: RenderDmabufFormat, content: UInt64, from sources: Set<Int>,
        to places: Set<Int>)
    /// Forget client surface `id` and what it shows.
    func releaseClientSurface(_ id: UInt32)
    /// Read `id`'s buffers in `space`, from the one it shows now on. Nil, or
    /// a space the renderer cannot convert from, reads them as sRGB.
    func setSurfaceColor(_ id: UInt32, _ color: SurfaceColor?)
    /// Decode the YCbCr buffer `id` shows as `encoding`, which its client
    /// declared without attaching another.
    func setSurfaceEncoding(_ id: UInt32, _ encoding: YCbCrEncoding)

    /// Try whether the renderer can show `buffer`, and answer once. The
    /// renderer keeps what a successful probe imported for the buffer's
    /// first attachment.
    func probeDmabuf(_ buffer: RenderDmabuf, answer: @escaping @MainActor (Bool) -> Void)
    /// The client destroyed `buffer` and every use of it has ended. The
    /// renderer closes what it imported for it.
    func releaseDmabuf(_ buffer: RenderDmabuf)

    /// Copy `copy.outputID`'s next frame, which renders for it even when
    /// nothing on the output changed, unless the copy waits for a change. The
    /// reply to that frame's request names the copy.
    /// `id` names this copy; see `NucleusCompositorServer.makeRenderRequestID`.
    func requestFrameCopy(
        _ id: UInt64, _ copy: RenderFrameCopy,
        completion: @escaping @MainActor (RenderFrameCopyOutcome) -> Void)
    /// Make the copy `id`, waiting for a change, take its output's next
    /// frame instead, with `cursor` drawn into it. One a frame already took
    /// keeps the cursor it had.
    func releaseWaitingFrameCopy(_ id: UInt64, cursor: OutputCursor?)
    /// Draw `copy`'s layers as `publication` holds them into its destination,
    /// without waiting for a frame, which fails while the session is locked.
    /// The service takes `publication` either way.
    func requestLayerCopy(
        _ id: UInt64, _ copy: RenderLayerCopy, of publication: ScenePublication,
        completion: @escaping @MainActor (RenderFrameCopyOutcome) -> Void)
    /// Drop the completion of the frame or layer copy `id`; work already
    /// submitted for it still completes.
    func cancelFrameCopy(_ id: UInt64)

    /// Read back what client surface `clientSurfaceID` shows; nil when the
    /// renderer cannot. `id` names this read.
    func beginReadSurface(
        _ id: UInt64, clientSurfaceID: UInt32,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void)
    /// Drop the completion of the read `id`.
    func cancelReadSurface(_ id: UInt64)

    /// Give `snapshot` a picture of what client surface `clientSurfaceID`
    /// shows now, from the GPU of each output in `outputs`, which the
    /// snapshot shows on, or from the primary GPU when it names none a GPU
    /// draws. The surface may go as soon as this is asked. `failed` reports
    /// that `snapshot` gets none.
    func captureSurfaceSnapshot(
        _ snapshot: SnapshotHandle, of clientSurfaceID: UInt32, shownOn outputs: Set<UInt64>,
        failed: @escaping @MainActor () -> Void)
}
