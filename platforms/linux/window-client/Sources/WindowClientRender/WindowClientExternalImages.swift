internal import DmaBufLayout
// The Linux window client's external-image surfaces. A surface is a client
// surface of the shared render core, and a frame imports into it through
// `registerSurfaceTexture`, the same DMA-BUF and sync_file path the compositor
// uses for its clients. Composition waits on the frame's acquire fence on the
// GPU, and the core reports each retired frame once the last composition that
// sampled it completes; the release queue maps those reports to the frames'
// handlers.

#if os(Linux)
package import NucleusDmaBuf
package import Renderer
package import RendererVulkan
internal import NucleusUI

#if canImport(Glibc)
import Glibc
#endif

@MainActor
package final class WindowClientExternalImages: DmaBufExternalImageService {
    private let core: RenderCore<VulkanRenderGPU>
    package let dmaBufTarget: DmaBufTarget
    private var releases = DmaBufReleaseQueue()
    /// Cleared at shutdown, after which the core no longer accepts frames and
    /// views leaving their hierarchy have nothing to return.
    private var isActive = true

    package init(core: RenderCore<VulkanRenderGPU>, renderDevice: UInt64) {
        self.core = core
        self.dmaBufTarget = DmaBufTarget(
            renderDevice: renderDevice,
            formats: core.dmabufSupportedFormats().map {
                DmaBufFormat(fourcc: $0.format, modifier: $0.modifier)
            })
    }

    /// The core belongs to this actor, so its release runs there.
    isolated deinit {}

    /// Whether a replaced or returned frame awaits its release, so the frame
    /// loop keeps polling GPU completion.
    package var awaitingRelease: Bool { releases.awaitingRelease }

    package func makeSurface() -> UInt64 {
        UInt64(core.allocSurfaceId())
    }

    package func releaseSurface(_ surfaceID: UInt64) {
        guard isActive, surfaceID != 0 else { return }
        releases.didReleaseSurface(surfaceID)
        core.releaseSurfaceTexture(clientSurfaceID: surfaceID)
    }

    package func present(_ frame: DmaBufImageFrame, on surfaceID: UInt64) -> Bool {
        guard isActive, surfaceID != 0, let primary = frame.planes.first,
            let width = UInt32(exactly: frame.width),
            let height = UInt32(exactly: frame.height)
        else { return false }
        // The frame borrows its fence; the core consumes the one it receives.
        var acquireFenceFd: Int32 = -1
        if let fence = frame.acquireFence {
            acquireFenceFd = dup(fence)
            guard acquireFenceFd >= 0 else { return false }
        }
        // The import duplicates the plane descriptors it keeps.
        let imported = core.registerSurfaceTexture(
            clientSurfaceID: surfaceID,
            fd: primary.fileDescriptor,
            width: width,
            height: height,
            drmFormat: frame.format.fourcc,
            modifier: frame.format.modifier,
            planes: frame.planes.map {
                DmaBufPlane(
                    fd: $0.fileDescriptor,
                    offset: UInt64($0.offset),
                    rowPitch: UInt64($0.rowPitch))
            },
            contentGeneration: core.freshContentGeneration(),
            acquireFenceFd: acquireFenceFd)
        guard imported else { return false }
        releases.didPresent(on: surfaceID, onRelease: frame.onRelease)
        return true
    }

    /// The core retired one of `surfaceID`'s frames and its last composition
    /// completed.
    package func surfaceReleased(_ surfaceID: UInt64) {
        releases.retirementCompleted(for: surfaceID)?()
    }

    /// Stop accepting frames and release every held one. Runs after the core's
    /// render resources are shut down, when nothing samples them.
    package func invalidate() {
        isActive = false
        for handler in releases.drain() { handler() }
    }
}
#endif
