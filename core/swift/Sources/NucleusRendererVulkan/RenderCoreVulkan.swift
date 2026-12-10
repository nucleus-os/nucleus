// The render core's Vulkan-only surface: bring-up over a `VulkanBootstrap`,
// WSI surface creation, client DMA-BUF import with explicit-sync acquires, and
// accumulator capture into a client DMA-BUF. The state behind each lives in
// `VulkanRenderGPU`.

#if os(Linux) || os(Android)
package import NucleusAppHostProtocols
import NucleusDiagnostics
package import NucleusRenderModel
package import NucleusRenderer

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#endif

@MainActor
extension RenderCore where GPU == VulkanRenderGPU {
    /// Bring up the render core over a fresh Vulkan instance and the first
    /// device its contract admits. No platform fd — the presentation backend owns
    /// the display device. Returns nil when the GPU stack is unavailable.
    package static func create(
        applicationName: String,
        presentation: VkRequirements.PresentationMode = .platformDefault,
        store: RetainedTreeStore,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) -> RenderCore? {
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: applicationName, presentation: presentation)
        else { return nil }
        return create(
            bootstrap: bootstrap, qualification: .none,
            store: store, resourceHost: resourceHost,
            asyncRenderWakeSink: asyncRenderWakeSink)
    }

    /// Bring up the render core over `bootstrap`'s instance and the device
    /// `qualification` admits, then finalize the bootstrap.
    package static func create(
        bootstrap: VulkanBootstrap,
        qualification: VulkanPresentationQualification,
        store: RetainedTreeStore,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) -> RenderCore? {
        guard
            let gpu = VulkanRenderGPU.create(
                bootstrap: bootstrap, qualification: qualification)
        else { return nil }
        guard
            let core = RenderCore(
                gpu: gpu, store: store, resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink)
        else { return nil }
        bootstrap.finalized = true
        return core
    }

    /// Create a platform `VkSurfaceKHR` on the core's instance, over the
    /// native surface `nativeOwner` owns; the surface retains it.
    package func createSurface(
        over nativeOwner: AnyObject, _ factory: VulkanSurfaceFactory
    ) -> VulkanSurface? {
        gpu.createSurface(over: nativeOwner, factory)
    }

    // MARK: - Client DMA-BUFs

    /// Import a committed client DMA-BUF as the content of `iosurfaceID`. The
    /// caller keeps its buffer fds; `acquireFenceFd`, when present, is consumed
    /// on every path and gates the first submission that samples the image.
    package func registerSurfaceTexture(
        iosurfaceID: UInt64, fd: Int32, width: UInt32, height: UInt32,
        drmFormat: UInt32, modifier: UInt64, planes: [DmaBufPlane],
        contentGeneration: UInt64, acquireFenceFd: Int32 = -1
    ) -> Bool {
        guard iosurfaceID != 0 else {
            if acquireFenceFd >= 0 { close(acquireFenceFd) }
            NucleusLogger(subsystem: "surface-texture").error("failed stage=invalid-id id=0")
            return false
        }
        let acquire: ClientAcquireSemaphore?
        if acquireFenceFd >= 0 {
            guard let imported = gpu.importClientAcquire(consumingSyncFd: acquireFenceFd)
            else {
                NucleusLogger(subsystem: "surface-texture").error(
                    "failed stage=acquire-semaphore-import id=\(iosurfaceID)")
                return false
            }
            acquire = imported
        } else {
            acquire = nil
        }
        return registerClientSurfaceImage(
            iosurfaceID: iosurfaceID,
            image: VulkanClientImage(
                fd: fd, width: width, height: height, drmFormat: drmFormat,
                modifier: modifier, planes: planes, acquire: acquire),
            width: width, height: height,
            contentGeneration: contentGeneration)
    }

    /// The renderer device's importable sampled dmabuf format/modifier table.
    package func dmabufSupportedFormats() -> [DmaBufFormatModifier] {
        gpu.sampledDmaBufFormats
    }

    /// Probe the complete Vulkan external-memory path without registering client
    /// content. The caller retains its fds; duplicates are consumed by the probe.
    package func canImportSurfaceDmaBuf(
        fd: Int32,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        modifier: UInt64,
        planes: [DmaBufPlane]
    ) -> Bool {
        gpu.canImport(
            fd: fd, width: width, height: height, drmFormat: drmFormat,
            modifier: modifier, planes: planes)
    }

    /// Drop an acquire semaphore that the DRM direct-scanout path consumed through
    /// its duplicate sync_file. It was never submitted to Vulkan and is safe to
    /// destroy immediately after the atomic commit accepts the buffer.
    package func discardPendingSurfaceAcquire(iosurfaceID: UInt64) {
        gpu.discardPendingAcquire(forClientSurface: iosurfaceID)
    }

    // MARK: - Capture

    /// Queue a compositor-accumulator blit into a client dmabuf without waiting on
    /// the CPU. The imported image and Graphite surface are retained until the GPU
    /// completion serial advances past this capture. The caller keeps `fd` and
    /// the plane fds; the import consumes duplicates.
    @discardableResult
    package func beginCaptureOutputToDmabuf(
        outputID: UInt64,
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane], sourceX: Int32 = 0, sourceY: Int32 = 0,
        sourceWidth: Int32 = 0, sourceHeight: Int32 = 0,
        overlay: CaptureOverlay? = nil,
        completion: @escaping @MainActor (Bool) -> Void
    ) -> UInt64? {
        guard admitsTargetCapture(outputID: outputID, width: width, height: height),
            let imported = gpu.importCaptureTarget(
                fd: fd, width: width, height: height, drmFormat: drmFormat,
                modifier: modifier, planes: planes)
        else { return nil }
        return beginCaptureOutput(
            outputID: outputID, into: imported.target, retaining: imported.backing,
            sourceX: sourceX, sourceY: sourceY,
            sourceWidth: sourceWidth, sourceHeight: sourceHeight,
            overlay: overlay, completion: completion)
    }
}
#endif
