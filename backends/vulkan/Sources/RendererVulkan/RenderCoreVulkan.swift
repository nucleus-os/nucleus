// The render core's Vulkan-only surface: bring-up over a `VulkanBootstrap`,
// client DMA-BUF import with explicit-sync acquires, and
// accumulator capture into a client DMA-BUF. The state behind each lives in
// `VulkanRenderGPU`.

#if os(Linux) || os(Android) || os(Windows)
package import NucleusRendering
import NucleusDiagnostics
package import RenderModel
package import Renderer

#if os(Linux)
package import DmaBufLayout
import Glibc
package import NucleusGraphics
#endif

extension RenderCore where GPU == VulkanRenderGPU {
    /// Bring up the render core over `bootstrap`'s instance and the device
    /// `qualification` admits, then finalize the bootstrap. What `makeComposer`
    /// makes draws its frames; without that, Graphite does.
    package static func create(
        bootstrap: VulkanBootstrap,
        qualification: VulkanPresentationQualification,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink,
        makeComposer: ComposerMaker? = nil
    ) -> RenderCore? {
        guard
            let gpu = VulkanRenderGPU.create(
                bootstrap: bootstrap, qualification: qualification)
        else { return nil }
        guard
            let core = RenderCore(
                gpu: gpu, resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink, makeComposer: makeComposer)
        else { return nil }
        bootstrap.finalized = true
        return core
    }

    /// Bring up the device `qualification` admits on `bootstrap`'s instance
    /// in place of the one the core lost, carry the core over to it, then
    /// finalize the bootstrap. Returns false, leaving the core stopped, when
    /// no device comes up.
    package func replaceLostDevice(
        bootstrap: VulkanBootstrap, qualification: VulkanPresentationQualification
    ) -> Bool {
        guard
            let replacement = VulkanRenderGPU.create(
                bootstrap: bootstrap, qualification: qualification),
            replaceLostDevice(with: replacement)
        else { return false }
        bootstrap.finalized = true
        return true
    }

    #if os(Linux)
    // MARK: - Client DMA-BUFs

    /// Import a committed client DMA-BUF as the content of `clientSurfaceID`. The
    /// caller keeps its buffer fds; `acquireFenceFd`, when present, is consumed
    /// on every path and gates the first submission that samples the image.
    /// Supply a stable identity only for immutable storage and layout. A new
    /// producer frame on that storage still needs its own wait and owner. A
    /// YCbCr image decodes as `encoding` says.
    package func registerSurfaceTexture(
        clientSurfaceID: UInt64, fd: Int32, width: UInt32, height: UInt32,
        drmFormat: UInt32, modifier: UInt64, planes: [DmaBufPlane],
        contentGeneration: UInt64, acquireFenceFd: Int32 = -1, retaining owner: AnyObject? = nil,
        bufferIdentity: AnyObject? = nil, client: UInt64 = 0, content: UInt64? = nil,
        encoding: YCbCrEncoding = .undeclared
    ) -> Bool {
        let allocation = DmaBufImageDescriptor(
            fd: fd, width: width, height: height, drmFormat: drmFormat, modifier: modifier,
            planes: planes)
        guard clientSurfaceID != 0, allocation.hasValidLayout else {
            if acquireFenceFd >= 0 { close(acquireFenceFd) }
            NucleusLogger(subsystem: "surface-texture").error(
                "failed stage=invalid-client-layout id=\(clientSurfaceID)")
            return false
        }
        let acquire: ClientAcquireSemaphore?
        if acquireFenceFd >= 0 {
            guard let imported = gpu.importClientAcquire(consumingSyncFd: acquireFenceFd)
            else {
                NucleusLogger(subsystem: "surface-texture").error(
                    "failed stage=acquire-semaphore-import id=\(clientSurfaceID)")
                return false
            }
            acquire = imported
        } else {
            acquire = nil
        }
        return registerClientSurfaceImage(
            clientSurfaceID: clientSurfaceID,
            image: VulkanClientImage(
                allocation: allocation, acquire: acquire, owner: owner, identity: bufferIdentity,
                client: client, encoding: encoding),
            width: width, height: height,
            contentGeneration: contentGeneration, content: content)
    }

    /// The renderer device's importable sampled dmabuf format/modifier table.
    package func dmabufSupportedFormats() -> [DmaBufFormatModifier] {
        gpu.sampledDmaBufFormats
    }

    /// Probe the complete Vulkan external-memory path without registering client
    /// content. The caller retains its fds; duplicates are consumed by the probe.
    /// A successful import of `buffer`, charged to `client`, stays for the
    /// buffer's first attachment.
    package func canImportSurfaceDmaBuf(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane], buffer: AnyObject?, client: UInt64
    ) -> Bool {
        gpu.canImport(
            fd: fd, width: width, height: height, drmFormat: drmFormat,
            modifier: modifier, planes: planes, buffer: buffer, client: client)
    }

    // MARK: - Capture

    /// Import a client DMA-BUF as a frame copy's destination. The caller keeps
    /// `fd` and the plane fds; the import consumes duplicates. Nil when the
    /// buffer cannot be a render target. The import of `buffer`, charged to
    /// `client`, stays for its next capture. A buffer `holdingFrame` keeps the
    /// pixels an earlier capture put there.
    package func frameCopyTarget(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane], buffer: AnyObject, client: UInt64, holdingFrame: Bool = false
    ) -> FrameCopyDestination<VulkanFrameTarget>? {
        guard
            let imported = gpu.importCaptureTarget(
                fd: fd, width: width, height: height, drmFormat: drmFormat,
                modifier: modifier, planes: planes, buffer: buffer, client: client,
                holdingFrame: holdingFrame)
        else { return nil }
        return .target(imported.target, retaining: imported.backing)
    }
    #endif
}
#endif
