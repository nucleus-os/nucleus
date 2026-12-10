#if os(Linux)
import Glibc
package import NucleusCompositorServer
import NucleusCompositorDrmC

/// A render service over a GPU's DRM render node, for wire tests whose client
/// renders on that GPU. It advertises the node as the dma-buf main device, so a
/// client's Vulkan device matches it, and accepts every buffer. It composites
/// nothing: each buffer is done with as soon as it arrives, so it signals the
/// buffer's release point at once and a client never waits on the compositor.
@MainActor
package final class RenderNodeRenderService: CompositorRenderService {
    private let descriptor: Int32
    private let device: UInt64
    private var nextSurfaceID: UInt32 = 1
    /// The client buffers the service holds, which a presented frame samples.
    package private(set) var importedIOSurfaceIDs: Set<UInt32> = []
    private var timelines: Set<UInt32> = []

    /// Opens `path`, a DRM render node.
    package init?(renderNode path: String) {
        var info = stat()
        let descriptor = unsafe open(path, O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        guard unsafe fstat(descriptor, &info) == 0, info.st_rdev != 0 else {
            close(descriptor)
            return nil
        }
        self.descriptor = descriptor
        self.device = UInt64(info.st_rdev)
    }

    isolated deinit {
        for handle in timelines {
            _ = drmSyncobjDestroy(descriptor, handle)
        }
        close(descriptor)
    }

    package var dmabufMainDevice: UInt64 { device }

    /// A render node has no KMS planes, so no output offers a scanout tranche.
    package func dmabufScanoutTranche(outputID: UInt64) -> RenderDmabufScanoutTranche? {
        nil
    }

    /// Linear ARGB and XRGB, which every GPU's Vulkan driver can render to.
    package func dmabufFormats() -> [RenderDmabufFormat] {
        [
            RenderDmabufFormat(format: 0x3432_5241, modifier: 0),
            RenderDmabufFormat(format: 0x3432_5258, modifier: 0),
        ]
    }

    package func probeDmabuf(_: RenderDmabufProbe) -> Bool { true }

    package func importDmabuf(_ request: RenderDmabufImport) -> UInt32 {
        if let release = request.release {
            var handle = release.handle
            var point = release.point
            _ = unsafe drmSyncobjTimelineSignal(descriptor, &handle, &point, 1)
        }
        return surfaceID(reusing: request.previousIOSurfaceID)
    }

    package func importShm(
        previousIOSurfaceID: UInt32,
        width _: UInt32,
        height _: UInt32,
        drmFormat _: UInt32,
        stride _: UInt32,
        pixels _: Span<UInt8>
    ) -> UInt32 {
        surfaceID(reusing: previousIOSurfaceID)
    }

    package func releaseIOSurface(_ iosurfaceID: UInt32) {
        importedIOSurfaceIDs.remove(iosurfaceID)
    }

    package func importSyncobjTimeline(fd: Int32) -> UInt32? {
        var handle: UInt32 = 0
        guard unsafe drmSyncobjFDToHandle(descriptor, fd, &handle) == 0, handle != 0 else {
            return nil
        }
        timelines.insert(handle)
        return handle
    }

    package func destroySyncobjTimeline(handle: UInt32) {
        guard timelines.remove(handle) != nil else { return }
        _ = drmSyncobjDestroy(descriptor, handle)
    }

    package var presentationClockID: UInt32 { UInt32(CLOCK_MONOTONIC) }
    package func gammaRampSize(outputID _: UInt64) -> UInt32 { 0 }
    package func applyGamma(_: RenderGammaRamp) -> Bool { false }
    package func clearGamma(outputID _: UInt64) {}
    package func forcePresent(outputID _: UInt64) {}

    package func beginCaptureOutput(
        outputID _: UInt64,
        sourceRegion _: RenderCaptureRegion?,
        completion _: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) -> UInt64? { nil }

    package func beginReadSurface(
        iosurfaceID _: UInt32,
        completion _: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) -> UInt64? { nil }

    package func beginCaptureOutput(
        to _: RenderDmabufCapture,
        completion _: @escaping @MainActor (Bool) -> Void
    ) -> UInt64? { nil }

    package var hasPendingCaptureWork: Bool { false }
    package var capturePollDelay: UInt64? { nil }
    package var captureWorkStalled: Bool { false }
    package func pollCaptureWork() {}
    package func cancelCapture(_: UInt64) {}

    package func captureSurfaceSnapshot(iosurfaceID _: UInt32) -> RenderSnapshotResource? {
        nil
    }

    package func releaseSnapshot(_: UInt64) {}
    package var liveSnapshotCount: Int { 0 }

    private func surfaceID(reusing previous: UInt32) -> UInt32 {
        guard previous == 0 else { return previous }
        defer { nextSurfaceID += 1 }
        importedIOSurfaceIDs.insert(nextSurfaceID)
        return nextSurfaceID
    }
}
#endif
