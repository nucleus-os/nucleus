internal import DmaBufLayout
// The Linux window client's external-image surfaces. A surface is a client
// surface of the shared render core, and a frame imports into it through
// `registerSurfaceTexture`, the same DMA-BUF and sync_file path the compositor
// uses for its clients. Composition waits on the frame's acquire fence on the
// GPU, and the core reports each retired frame once the last composition that
// sampled it completes; the release queue maps those reports to the frames'
// handlers.

#if os(Linux)
package import BitmeadowDmaBuf
package import Renderer
package import RendererVulkan
internal import BitmeadowUI

#if canImport(Glibc)
import Glibc
#endif

/// The producer lends descriptors only until present returns. Duplicate
/// them before admission, including when an earlier GPU frame is stalled.
final class ExternalFrame: Sendable {
    let id: UInt64
    let planes: [DmaBufPlane]
    let width, height: UInt32
    let format: DmaBufFormat
    let fence: Int32

    init?(_ frame: DmaBufImageFrame, id: UInt64) {
        guard let width = UInt32(exactly: frame.width), let height = UInt32(exactly: frame.height),
            (1...4).contains(frame.planes.count)
        else { return nil }
        var copies: [DmaBufPlane] = []
        defer { for plane in copies { close(plane.fd) } }
        for plane in frame.planes {
            let fd = fcntl(plane.fileDescriptor, F_DUPFD_CLOEXEC, 0)
            guard fd >= 0 else { return nil }
            copies.append(
                DmaBufPlane(fd: fd, offset: UInt64(plane.offset), rowPitch: UInt64(plane.rowPitch)))
        }
        let acquire = frame.acquireFence.map { fcntl($0, F_DUPFD_CLOEXEC, 0) } ?? -1
        guard frame.acquireFence == nil || acquire >= 0 else { return nil }
        self.id = id
        self.width = width
        self.height = height
        format = frame.format
        planes = copies
        copies = []
        fence = acquire
    }

    func install(_ core: RenderCore<VulkanRenderGPU>) -> Bool {
        let fd = fence >= 0 ? fcntl(fence, F_DUPFD_CLOEXEC, 0) : -1
        guard fence < 0 || fd >= 0 else { return false }
        return core.registerSurfaceTexture(
            clientSurfaceID: id, fd: planes[0].fd,
            width: width, height: height, drmFormat: format.fourcc, modifier: format.modifier,
            planes: planes, contentGeneration: core.freshContentGeneration(), acquireFenceFd: fd)
    }

    deinit {
        if fence >= 0 { close(fence) }
        for plane in planes { close(plane.fd) }
    }
}

@MainActor
package final class WindowClientExternalImages: DmaBufExternalImageService {
    private var submit: ((ExternalFrame) -> Bool)?
    private var release: ((UInt64) -> Void)?
    private var allocate: (() -> UInt64)?

    init() {}

    /// A caller owning its own core can import synchronously on that owner.
    package init(core: RenderCore<VulkanRenderGPU>, renderDevice: UInt64) {
        dmaBufTarget = DmaBufTarget(
            renderDevice: renderDevice,
            formats: core.dmabufSupportedFormats().map {
                DmaBufFormat(fourcc: $0.format, modifier: $0.modifier)
            })
        allocate = { UInt64(core.allocSurfaceId()) }
        submit = { $0.install(core) }
        release = { core.releaseSurfaceTexture(clientSurfaceID: $0) }
    }

    isolated deinit {}

    package private(set) var dmaBufTarget = DmaBufTarget(renderDevice: 0, formats: [])
    private var releases = DmaBufReleaseQueue()
    private var nextID: UInt64 = 1
    private var admitted = 0
    private var live: Set<UInt64> = []

    func activate(_ mailbox: RenderMailbox, _ target: DmaBufTarget) {
        submit = { frame in
            mailbox.send(.image(frame)); return true
        }
        release = { mailbox.send(.release($0)) }
        dmaBufTarget = target
    }

    package var awaitingRelease: Bool { releases.awaitingRelease }

    package func makeSurface() -> UInt64 {
        if let allocate { return allocate() }
        defer { nextID += 1 }
        return nextID
    }

    package func releaseSurface(_ surfaceID: UInt64) {
        guard live.remove(surfaceID) != nil else { return }
        releases.didReleaseSurface(surfaceID)
        release?(surfaceID)
    }

    package func present(_ frame: DmaBufImageFrame, on surfaceID: UInt64) -> Bool {
        guard let submit, surfaceID != 0, admitted < 64,
            let copy = ExternalFrame(frame, id: surfaceID), submit(copy)
        else { return false }
        admitted += 1
        live.insert(surfaceID)
        releases.didPresent(on: surfaceID, onRelease: frame.onRelease)
        return true
    }

    package func surfaceReleased(_ surfaceID: UInt64) {
        guard let handler = releases.retirementCompleted(for: surfaceID) else { return }
        admitted -= 1
        handler()
    }

    package func invalidate() {
        submit = nil
        release = nil
        allocate = nil
        for handler in releases.drain() { handler() }
    }
}
#endif
