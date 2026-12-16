// An image the renderer allocates as a DMA-BUF another process or device
// imports: a Wayland client's backing store, which the compositor samples, or
// the linear buffer a display on another device scans out, which the renderer
// copies each frame into.
//
// LIFETIME: the image retains its Vulkan device and frees the memory bound
// to it with itself; the exported descriptor is closed with this object. A
// `wl_buffer` the compositor created from the descriptor holds its own
// reference to the memory.

#if os(Linux)
import NucleusDiagnostics
package import DmaBufLayout
package import Vulkan
package import VulkanC

/// Where an exported image's memory lives.
package enum ExportedImageMemory: Sendable {
    /// The GPU's own memory, fastest for the GPU that draws and samples it.
    case deviceLocal
    /// System memory the CPU reads through its cache: for a device without
    /// memory of its own that reads the image, such as vkms composing a
    /// writeback, which reads the GPU's memory hundreds of times slower.
    case hostCached
}

/// A Vulkan image exported as a DMA-BUF in a modifier chosen from an explicit
/// list.
@safe package final class ExportedDmaBufImage {
    private let image: VulkanDmaBuf
    /// The image the renderer draws into.
    package let imageHandle: VkImage
    package let width: UInt32
    package let height: UInt32
    /// The DRM fourcc of the image's format.
    package let drmFormat: UInt32
    /// The modifier the driver chose from the list it was given.
    package let modifier: UInt64
    /// Each memory plane's layout within ``fileDescriptor``.
    package let planes: [DmaBufPlane]
    /// The DMA-BUF covering every plane; closed with this object.
    package let fileDescriptor: Int32
    private let queueFamily: UInt32

    private init(
        image: VulkanDmaBuf, width: UInt32, height: UInt32, drmFormat: UInt32, queueFamily: UInt32
    ) {
        unsafe self.imageHandle = image.image
        self.image = image
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = image.modifier
        self.planes = image.planes.map { DmaBufPlane(offset: $0.offset, rowPitch: $0.rowPitch) }
        self.fileDescriptor = image.fileDescriptor
        self.queueFamily = queueFamily
    }

    /// The image as one frame's target, signaling `completion` when its
    /// rendering ends. A fresh image and one the compositor last sampled both
    /// start undefined: the frame redraws all of it. Only for an image
    /// allocated as a render target.
    package func frameTarget(signaling completion: RenderCompletionSemaphore)
        -> VulkanFrameTarget
    {
        var target = unsafe VulkanFrameTarget(
            image: imageHandle,
            width: Int32(width),
            height: Int32(height),
            format: vulkanFormatForDrm(drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: queueFamily,
            hasAlpha: true,
            kind: .clientBackingStore,
            signalSemaphore: completion.semaphore)
        target.clientBacking = (self, completion)
        return target
    }

    /// Allocate a `width` × `height` image of `drmFormat` for `use` in one of
    /// `modifiers`, which must be layouts the device offers for that use, in
    /// `memory`, and export it. The driver picks among `modifiers` only; it
    /// never chooses a layout outside them. Returns nil on any failure,
    /// logging why.
    package static func allocate(
        device: VulkanDeviceLifetime,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        modifiers: [UInt64],
        use: DmaBufImageUse = .renderTarget,
        memory placement: ExportedImageMemory = .deviceLocal
    ) -> ExportedDmaBufImage? {
        let log = NucleusLogger(subsystem: "vulkan-export")
        let format = vulkanFormatForDrm(drmFormat)
        guard
            let image = VulkanDmaBuf.allocate(
                device: device, width: width, height: height, format: format,
                usage: use.usage.rawValue, modifiers: modifiers,
                hostCached: placement == .hostCached,
                report: { log.error($0) })
        else { return nil }
        return ExportedDmaBufImage(
            image: image, width: width, height: height, drmFormat: drmFormat,
            queueFamily: device.graphicsQueueFamily)
    }
}
#endif
