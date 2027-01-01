internal import DmaBufLayout
// A GBM buffer object imported as a Vulkan render target. The renderer
// composites into it; a KMS framebuffer over its planes scans it out, and a
// virtual output reads it back.
//
// LIFETIME: the buffer object retains its GBM device, and the image retains
// its Vulkan device; the image imports a dma-buf the buffer exported, so
// neither depends on the other being alive. A framebuffer over the buffer
// retains it. A device that replaces a lost one imports the buffer anew,
// and the lost device's image goes.

#if canImport(Glibc)
import Drm
import Glibc
#endif
import CompositorDrmC
internal import BitmeadowSynchronization
internal import Renderer
internal import RendererVulkan
internal import Vulkan
internal import VulkanC

/// One plane's GBM-reported layout, as needed for both the Vulkan import
/// (offset/stride) and a KMS `drmModeAddFB2WithModifiers` (handle/offset/stride).
package struct GbmPlaneLayout: Equatable, Sendable {
    package var offset: UInt32
    package var stride: UInt32
    package var handle: UInt32
    package init(offset: UInt32, stride: UInt32, handle: UInt32) {
        self.offset = offset
        self.stride = stride
        self.handle = handle
    }
}

/// A GBM buffer object and the Vulkan image imported from it.
@safe final class ScanoutBuffer: Sendable {
    let buffer: GbmBuffer
    /// The buffer as the render device imported it. Only that device's
    /// thread draws into it, and replaces it between frames.
    private let imported: Lock<VkOwnedImageBox>
    var image: VkOwnedImageBox { imported.withLock { $0 } }
    let width: UInt32
    let height: UInt32
    let drmFormat: UInt32
    let modifier: UInt64
    let planes: [GbmPlaneLayout]
    /// A duplicate of the buffer's dma-buf when the allocation kept one, else
    /// -1. Closed with the buffer.
    let keptDmaBufFd: Int32

    private init(
        buffer: GbmBuffer, image: consuming VkOwned<VK.Image>, width: UInt32, height: UInt32,
        drmFormat: UInt32, modifier: UInt64, planes: [GbmPlaneLayout], keptDmaBufFd: Int32
    ) {
        self.buffer = buffer
        imported = Lock(VkOwnedImageBox(consuming: image))
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
        self.keptDmaBufFd = keptDmaBufFd
    }

    deinit {
        if keptDmaBufFd >= 0 { close(keptDmaBufFd) }
    }

    /// The current import as what frames are drawn into. Whoever draws them
    /// keeps the one it made until the buffer is imported anew.
    func makeSharedImage() -> SharedImage {
        SharedImage(
            image, width: width, height: height, format: vulkanFormatForDrm(drmFormat))
    }

    /// Import the buffer into `device`, which replaced the lost device that
    /// drew into it, in place of that device's import. A framebuffer over
    /// the buffer keeps scanning it out meanwhile. Returns false, keeping
    /// the old import, when `device` refuses the buffer.
    func reimport(on device: VulkanDeviceLifetime) -> Bool {
        let exportedFd = unsafe gbm_bo_get_fd(buffer.handle)
        guard exportedFd >= 0 else {
            rendererDrmLog.error("gbm_bo_get_fd failed errno=\(rendererErrno())")
            return false
        }
        // The importer closes the descriptor on every path.
        guard
            let image = importDmaBufImage(
                device: device,
                descriptor: DmaBufImageDescriptor(
                    fd: exportedFd, width: width, height: height, drmFormat: drmFormat,
                    modifier: modifier,
                    planes: planes.map {
                        DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                    },
                    use: .renderTarget))
        else {
            rendererDrmLog.error("Vulkan DMA-BUF reimport failed modifier=\(modifier)")
            return false
        }
        let replacement = VkOwnedImageBox(consuming: image)
        imported.withLock { $0 = replacement }
        return true
    }

    /// A KMS framebuffer on the device that allocated this buffer, over its
    /// planes, retaining it.
    func makeFramebuffer(device: DrmDeviceLifetime) -> DrmFramebuffer? {
        try? DrmFramebuffer(
            device: device, handleOwner: buffer, width: width, height: height,
            pixelFormat: drmFormat, handles: planes.map(\.handle),
            pitches: planes.map(\.stride), offsets: planes.map(\.offset),
            modifiers: planes.map { _ in modifier })
    }

    /// The compositor requests scanout usage on its primary node. Copy
    /// sources and offscreen fixtures only need rendering. GBM allocation
    /// itself does not require master on a matching render node.
    enum Usage {
        /// `GBM_BO_USE_SCANOUT | GBM_BO_USE_RENDERING` — the live presentation buffer.
        case scanout
        /// `GBM_BO_USE_RENDERING` — GPU-only, no KMS master needed.
        case renderableOnly

        var gbmFlags: UInt32 {
            switch self {
            case .scanout: GBM_BO_USE_SCANOUT.rawValue | GBM_BO_USE_RENDERING.rawValue
            case .renderableOnly: GBM_BO_USE_RENDERING.rawValue
            }
        }
    }

    /// Allocate a buffer object on `gbm` in one of `modifiers`, export it as a
    /// dmabuf, and import it as a Vulkan render target. `modifiers` is the
    /// negotiated list — the layouts every consumer of the buffer takes — and
    /// must not be empty: the driver never picks a layout on its own, since its
    /// free choice can be one the renderer cannot import. A list of linear
    /// alone is asked for with `GBM_BO_USE_LINEAR`, which drivers that list no
    /// modifiers for linear, NVIDIA's among them, still honour. Returns nil
    /// (after releasing any allocated buffer object) on failure.
    ///
    /// SINGLE-FD ASSUMPTION: `gbm_bo_get_fd` exports one fd covering the whole BO;
    /// for the single-plane XRGB8888 scanout buffer every plane shares it. A
    /// multi-plane BO whose planes live in distinct dmabufs is out of scope here
    /// (the scanout format is single-plane).
    ///
    /// `keepDmaBufFdForKms`: when true, `dup()` the exported fd before the import
    /// consumes it, so a KMS `drmModeAddFB2WithModifiers` import remains possible.
    static func allocate(
        gbm: GbmDeviceLifetime,
        drmFormat: UInt32,
        width: UInt32,
        height: UInt32,
        modifiers: [UInt64],
        usage: Usage,
        device: VulkanDeviceLifetime,
        keepDmaBufFdForKms: Bool = false
    ) -> ScanoutBuffer? {
        guard width > 0,
            height > 0,
            !modifiers.isEmpty,
            let modifierCount = UInt32(exactly: modifiers.count)
        else { return nil }
        // a. Allocate the BO in one of the negotiated modifiers.
        let allocated = unsafe gbm.makeBuffer { device in
            guard modifiers != [drmFormatModLinear] else {
                return unsafe gbm_bo_create(
                    device, width, height, drmFormat,
                    usage.gbmFlags | GBM_BO_USE_LINEAR.rawValue)
            }
            return modifiers.withUnsafeBufferPointer { mods in
                unsafe gbm_bo_create_with_modifiers2(
                    device, width, height, drmFormat,
                    mods.baseAddress, modifierCount, usage.gbmFlags)
            }
        }
        guard let buffer = allocated else {
            rendererDrmLog.error(
                "GBM allocation failed errno=\(rendererErrno()) "
                    + "format=\(drmFourccName(drmFormat)) modifiers=\(modifiers.count)")
            return nil
        }
        let bo = unsafe buffer.handle

        // b. Read the plane layout + modifier, then export the dmabuf fd.
        let planeCount = unsafe Int(gbm_bo_get_plane_count(bo))
        guard (1...3).contains(planeCount) else {
            rendererDrmLog.error("GBM BO reported unsupported plane count=\(planeCount)")
            return nil
        }
        var planes: [GbmPlaneLayout] = []
        planes.reserveCapacity(planeCount)
        for plane in 0..<planeCount {
            let p = Int32(plane)
            planes.append(
                unsafe GbmPlaneLayout(
                    offset: gbm_bo_get_offset(bo, p),
                    stride: gbm_bo_get_stride_for_plane(bo, p),
                    handle: gbm_bo_get_handle_for_plane(bo, p).u32))
            // (the GEM handle is the union's 32-bit field)
        }

        // Import the modifier GBM chose from the negotiated list.
        let importModifier = unsafe gbm_bo_get_modifier(bo)
        guard modifiers.contains(importModifier) else {
            rendererDrmLog.error(
                "GBM chose modifier \(importModifier) outside the negotiated list")
            return nil
        }

        // Single-fd export covering the whole BO (single-plane XRGB assumption).
        let exportedFd = unsafe gbm_bo_get_fd(bo)
        guard exportedFd >= 0 else {
            rendererDrmLog.error("gbm_bo_get_fd failed errno=\(rendererErrno())")
            return nil
        }

        // Optionally retain a dup for KMS before the import consumes the original.
        let keptFd: Int32
        if keepDmaBufFdForKms {
            keptFd = dup(exportedFd)
            guard keptFd >= 0 else {
                rendererDrmLog.error("dup of GBM DMA-BUF failed errno=\(rendererErrno())")
                close(exportedFd)
                return nil
            }
        } else {
            keptFd = -1
        }

        // c. Build the descriptor and import. `importDmaBufImage` consumes ownership
        // of `exportedFd` on success AND on failure (its cleanup `defer` closes every
        // fd it did not hand to Vulkan), so we must NOT close `exportedFd` ourselves —
        // only the KMS dup (`keptFd`), which the importer never sees.
        let descriptor = DmaBufImageDescriptor(
            fd: exportedFd,
            width: width,
            height: height,
            drmFormat: drmFormat,
            modifier: importModifier,
            planes: planes.map {
                DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
            },
            use: .renderTarget)

        guard
            let image = importDmaBufImage(device: device, descriptor: descriptor)
        else {
            rendererDrmLog.error(
                "Vulkan DMA-BUF import failed modifier=\(importModifier) planes=\(planeCount)")
            // `exportedFd` is already closed by the importer's cleanup; only the KMS dup is ours.
            if keptFd >= 0 { close(keptFd) }
            return nil
        }

        return ScanoutBuffer(
            buffer: buffer,
            image: image,
            width: width,
            height: height,
            drmFormat: drmFormat,
            modifier: importModifier,
            planes: planes,
            keptDmaBufFd: keptFd)
    }
}

extension ExportedDmaBufImage {
    /// A KMS framebuffer on another device, over this image's DMA-BUF imported
    /// into that device's handle table. The framebuffer retains the image and
    /// the imported handle.
    func makeFramebuffer(importingInto handles: GemHandleTable) -> DrmFramebuffer? {
        guard let handle = try? handles.importHandle(fd: fileDescriptor),
            let planeOffsets = planes.map({ UInt32(exactly: $0.offset) }) as [UInt32?]?,
            let pitches = planes.map({ UInt32(exactly: $0.rowPitch) }) as [UInt32?]?,
            !planeOffsets.contains(nil), !pitches.contains(nil)
        else { return nil }
        return try? DrmFramebuffer(
            device: handles.device, handleOwner: [self, handle] as [any Sendable],
            width: width, height: height, pixelFormat: drmFormat,
            handles: planes.map { _ in handle.value },
            pitches: pitches.compactMap { $0 }, offsets: planeOffsets.compactMap { $0 },
            modifiers: planes.map { _ in modifier })
    }
}
