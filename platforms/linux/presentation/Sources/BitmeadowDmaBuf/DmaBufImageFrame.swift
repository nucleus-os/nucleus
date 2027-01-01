// DMA-BUF frames for `ExternalImageView`. A producer allocates a buffer on the
// view's `dmaBufTarget` device in one of its formats, renders into it with any
// API, and presents it with the sync_file its render signals. Composition
// waits on that fence on the GPU, so the producer presents without waiting on
// the CPU. When the last composition that sampled the frame completes, the
// renderer calls the frame's release handler; the producer writes the buffer
// again only after that call.
//
// The frame borrows its descriptors. The renderer duplicates what it keeps
// during `present`, so the producer closes its own descriptors whenever it
// chooses, whether or not presentation succeeded.

public import BitmeadowUI

/// A DRM format and the layout modifier a buffer is allocated with.
public struct DmaBufFormat: Sendable, Hashable {
    /// The DRM fourcc code.
    public var fourcc: UInt32
    /// The DRM format modifier.
    public var modifier: UInt64

    public init(fourcc: UInt32, modifier: UInt64) {
        self.fourcc = fourcc
        self.modifier = modifier
    }
}

/// Where a producer allocates frames the renderer can import.
public struct DmaBufTarget: Sendable, Equatable {
    /// The renderer's DRM device, as a `dev_t`. Buffers allocated on it import
    /// without a copy.
    public var renderDevice: UInt64
    /// The format and modifier pairs the renderer samples.
    public var formats: [DmaBufFormat]

    public init(renderDevice: UInt64, formats: [DmaBufFormat]) {
        self.renderDevice = renderDevice
        self.formats = formats
    }
}

/// One memory plane of a DMA-BUF frame.
public struct DmaBufImagePlane: Sendable, Equatable {
    /// The plane's DMA-BUF descriptor, borrowed for the duration of `present`.
    public var fileDescriptor: Int32
    public var offset: UInt32
    public var rowPitch: UInt32

    public init(fileDescriptor: Int32, offset: UInt32, rowPitch: UInt32) {
        self.fileDescriptor = fileDescriptor
        self.offset = offset
        self.rowPitch = rowPitch
    }
}

/// One frame a producer hands to an `ExternalImageView`.
public struct DmaBufImageFrame {
    /// The frame's size in pixels; it must equal the view's `pixelSize`.
    public var width: Int
    public var height: Int
    /// One of the view's `dmaBufTarget` formats.
    public var format: DmaBufFormat
    /// The buffer's planes, in plane order.
    public var planes: [DmaBufImagePlane]
    /// A sync_file that signals when the producer's render completes, borrowed
    /// for the duration of `present`; nil when the buffer is already complete.
    public var acquireFence: Int32?
    /// Called on the main actor once no composition will sample the buffer
    /// again. Not called when `present` throws.
    public var onRelease: @MainActor () -> Void

    public init(
        width: Int,
        height: Int,
        format: DmaBufFormat,
        planes: [DmaBufImagePlane],
        acquireFence: Int32?,
        onRelease: @escaping @MainActor () -> Void
    ) {
        self.width = width
        self.height = height
        self.format = format
        self.planes = planes
        self.acquireFence = acquireFence
        self.onRelease = onRelease
    }
}

/// An external-image service whose renderer imports DMA-BUFs.
@MainActor
package protocol DmaBufExternalImageService: ExternalImageService {
    /// Where frames must be allocated.
    var dmaBufTarget: DmaBufTarget { get }
    /// Import `frame` as `surfaceID`'s content, retiring the previous frame.
    /// Returns false when the frame cannot be imported; the service then keeps
    /// nothing of it.
    func present(_ frame: DmaBufImageFrame, on surfaceID: UInt64) -> Bool
}

extension ExternalImageView {
    /// Where a producer allocates its buffers, or nil when the view's scene
    /// does not composite DMA-BUF frames.
    public var dmaBufTarget: DmaBufTarget? {
        dmaBufService?.dmaBufTarget
    }

    /// Display `frame` from the next composition on.
    ///
    /// On success the view holds the buffer until it calls the frame's
    /// release handler. On failure the frame was not taken, the handler is
    /// never called, and the producer may reuse the buffer at once.
    public func present(_ frame: DmaBufImageFrame) throws(ExternalImageError) {
        guard let service = dmaBufService else { throw .unavailable }
        try validatePixelSize(PixelSize(width: frame.width, height: frame.height))
        guard !frame.planes.isEmpty,
            service.dmaBufTarget.formats.contains(frame.format)
        else { throw .rejected }
        let surfaceID = try surfaceForPresentation()
        guard service.present(frame, on: surfaceID) else { throw .rejected }
        frameDidArrive()
    }

    private var dmaBufService: (any DmaBufExternalImageService)? {
        externalImageService as? any DmaBufExternalImageService
    }
}

/// The release handlers of the frames a host holds, per surface.
///
/// A host's renderer retires a surface's previous frame each time a new one
/// imports, and its current frame when the surface is released, then reports
/// each retirement once the last composition that sampled it completes, in
/// retirement order. The queue turns those reports into each frame's handler.
@MainActor
package struct DmaBufReleaseQueue {
    /// Oldest first; the last entry is the surface's current frame unless the
    /// surface was released.
    private var handlers: [UInt64: [@MainActor () -> Void]] = [:]
    private var releasedSurfaces: Set<UInt64> = []
    /// Frames retired but not yet reported complete.
    package private(set) var retiredCount = 0

    package init() {}

    /// Whether any retired frame awaits its completion report, so the host
    /// keeps polling GPU completion.
    package var awaitingRelease: Bool { retiredCount > 0 }

    /// A frame imported as `surfaceID`'s content, retiring the one before it.
    package mutating func didPresent(
        on surfaceID: UInt64, onRelease: @escaping @MainActor () -> Void
    ) {
        if handlers[surfaceID]?.isEmpty == false { retiredCount += 1 }
        handlers[surfaceID, default: []].append(onRelease)
    }

    /// The surface was returned, retiring its current frame.
    package mutating func didReleaseSurface(_ surfaceID: UInt64) {
        guard handlers[surfaceID]?.isEmpty == false else {
            handlers[surfaceID] = nil
            return
        }
        retiredCount += 1
        releasedSurfaces.insert(surfaceID)
    }

    /// The renderer reports the oldest retired frame of `surfaceID` complete.
    /// Returns its handler for the caller to run outside any renderer state.
    package mutating func retirementCompleted(
        for surfaceID: UInt64
    ) -> (@MainActor () -> Void)? {
        guard var queue = handlers[surfaceID], !queue.isEmpty else { return nil }
        // The current frame of a live surface is never retired.
        guard queue.count > 1 || releasedSurfaces.contains(surfaceID) else { return nil }
        let handler = queue.removeFirst()
        retiredCount -= 1
        if queue.isEmpty {
            handlers[surfaceID] = nil
            releasedSurfaces.remove(surfaceID)
        } else {
            handlers[surfaceID] = queue
        }
        return handler
    }

    /// Every held frame, current ones included, for a host shutting down after
    /// its renderer has stopped sampling. Leaves the queue empty.
    package mutating func drain() -> [@MainActor () -> Void] {
        let all = handlers.values.flatMap { $0 }
        handlers.removeAll()
        releasedSurfaces.removeAll()
        retiredCount = 0
        return all
    }
}
