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
package protocol RenderSyncobjTimeline: AnyObject, Sendable {}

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

package struct RenderDmabufImport: Equatable, Sendable {
    package let previousIOSurfaceID: UInt32
    package let width: UInt32
    package let height: UInt32
    package let drmFormat: UInt32
    package let modifier: UInt64
    package let planes: [RenderDmabufPlane]
    package let acquire: RenderSyncPoint?
    package let release: RenderSyncPoint?

    package init(
        previousIOSurfaceID: UInt32,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        modifier: UInt64,
        planes: [RenderDmabufPlane],
        acquire: RenderSyncPoint? = nil,
        release: RenderSyncPoint? = nil
    ) {
        self.previousIOSurfaceID = previousIOSurfaceID
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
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

package struct RenderDmabufCapture: Equatable, Sendable {
    package let outputID: UInt64
    package let width: UInt32
    package let height: UInt32
    package let drmFormat: UInt32
    package let modifier: UInt64
    package let planes: [RenderDmabufPlane]
    package let sourceRegion: RenderCaptureRegion?
    package let overlaysCursor: Bool

    package init(
        outputID: UInt64,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        modifier: UInt64,
        planes: [RenderDmabufPlane],
        sourceRegion: RenderCaptureRegion? = nil,
        overlaysCursor: Bool = false
    ) {
        self.outputID = outputID
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
        self.sourceRegion = sourceRegion
        self.overlaysCursor = overlaysCursor
    }
}

package struct RenderPixelCapture: Equatable, Sendable {
    package var pixels: [UInt8]
    package let width: Int
    package let height: Int
    package let originX: Int
    package let originY: Int

    package init(
        pixels: [UInt8], width: Int, height: Int,
        originX: Int = 0, originY: Int = 0
    ) {
        self.pixels = pixels
        self.width = width
        self.height = height
        self.originX = originX
        self.originY = originY
    }
}

/// An immutable renderer-owned surface capture. `handle` names it as retained
/// `.snapshot` layer content, not a client IOSurface id.
///
/// Releasing the last reference releases the capture. The release retains the
/// renderer that holds the capture, so a holder may drop its snapshots in any
/// order relative to the renderer's other owners.
@MainActor
package final class RenderSnapshot {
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

/// The required render service used by the Wayland substrate. All ownership stays
/// on the compositor main actor; GPU captures complete only when the host polls
/// capture work between reactor waits.
@MainActor
package protocol CompositorRenderService: AnyObject {
    /// Copies the borrowed SHM pixels before returning. The span makes the
    /// readable extent part of the call and cannot escape into service state.
    func importShm(
        previousIOSurfaceID: UInt32,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        stride: UInt32,
        pixels: Span<UInt8>
    ) -> UInt32
    func importDmabuf(_ request: RenderDmabufImport) -> UInt32
    func releaseIOSurface(_ id: UInt32)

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

    /// Import a client's syncobj timeline; nil when `fd` is not one.
    func importSyncobjTimeline(fd: Int32) -> (any RenderSyncobjTimeline)?
    /// Whether the renderer still holds `release` unsignaled: the buffer
    /// committed with it is still read, by composition or by scanout.
    func holdsRelease(_ release: RenderSyncPoint) -> Bool

    @discardableResult
    func beginCaptureOutput(
        outputID: UInt64,
        sourceRegion: RenderCaptureRegion?,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) -> UInt64?
    @discardableResult
    func beginReadSurface(
        iosurfaceID: UInt32,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) -> UInt64?
    @discardableResult
    func beginCaptureOutput(
        to request: RenderDmabufCapture,
        completion: @escaping @MainActor (Bool) -> Void
    ) -> UInt64?
    var hasPendingCaptureWork: Bool { get }
    var capturePollDelay: UInt64? { get }
    var captureWorkStalled: Bool { get }
    func pollCaptureWork()
    func cancelCapture(_ requestID: UInt64)

    func captureSurfaceSnapshot(iosurfaceID: UInt32) -> RenderSnapshot?
    var liveSnapshotCount: Int { get }
}
