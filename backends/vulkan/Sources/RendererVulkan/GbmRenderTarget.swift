#if os(Linux)
package import Gbm
package import DmaBufLayout
package import Vulkan
internal import VulkanC
import Glibc

/// An imported image and its allocation live together through both GPU
/// completion and release by the compositor.
@safe package final class GbmRenderTarget {
    package let shared: SharedImage
    /// The image a copy reads the frame from.
    package let copySource: VkOwnedImageBox
    private let storage: GbmBuffer
    private let queueFamily: UInt32
    package let width: UInt32
    package let height: UInt32
    package let drmFormat: UInt32
    package let planes: [DmaBufPlane]
    package var fileDescriptor: Int32 { storage.fileDescriptor }
    package var modifier: UInt64 { storage.modifier }

    package init?(
        device: VulkanDeviceLifetime, gbm: GbmDevice, width: UInt32, height: UInt32,
        drmFormat: UInt32, modifiers: [UInt64]
    ) {
        guard width <= Int32.max, height <= Int32.max,
            let storage = GbmBuffer(
                device: gbm, width: width, height: height, format: drmFormat, modifiers: modifiers)
        else { return nil }
        let planes = storage.planes.map {
            DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
        }
        let fd = fcntl(storage.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard fd >= 0 else { return nil }
        // Import consumes the duplicate on every path. Wayland still needs
        // the original for buffer creation and implicit fence transfer.
        let descriptor = DmaBufImageDescriptor(
            fd: fd, width: width, height: height, drmFormat: drmFormat,
            modifier: storage.modifier, planes: planes, use: .renderTarget)
        guard let imported = importDmaBufImage(device: device, descriptor: descriptor)
        else { return nil }
        copySource = VkOwnedImageBox(consuming: imported)
        shared = SharedImage(
            copySource, width: width, height: height, format: vulkanFormatForDrm(drmFormat))
        self.storage = storage
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.planes = planes
        queueFamily = device.graphicsQueueFamily
    }

    /// The image as one frame's target, signaling `completion` when its
    /// rendering ends. An image `holdingFrame` comes back from the compositor
    /// with the pixels of the last frame rendered into it; any other starts
    /// undefined and is drawn whole. Only for an image allocated as a render
    /// target.
    package func frameTarget(
        signaling completion: RenderCompletionSemaphore, holdingFrame: Bool,
        measureGPU: Bool = false
    )
        -> VulkanFrameTarget
    {
        var target = VulkanFrameTarget(
            image: shared.image,
            width: shared.width,
            height: shared.height,
            format: shared.format,
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: holdingFrame ? VK_IMAGE_LAYOUT_GENERAL : VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: holdingFrame ? VK_QUEUE_FAMILY_FOREIGN_EXT : queueFamily,
            hasAlpha: true,
            kind: .clientBackingStore,
            measureGPU: measureGPU,
            signalSemaphore: completion.semaphore)
        target.backing = FrameTargetBacking(shared, keeping: [self, completion])
        return target
    }

    /// The image as one frame's target that a copy then reads into memory
    /// another device samples: the frame ends with the image ready for the
    /// copy, on this device's queue, and signals `rendered`. An image
    /// `holdingFrame` keeps the pixels of the last one.
    package func copiedFrameTarget(
        signaling rendered: RenderCompletionSemaphore, holdingFrame: Bool,
        measureGPU: Bool = false
    )
        -> VulkanFrameTarget
    {
        var target = VulkanFrameTarget(
            image: shared.image,
            width: shared.width,
            height: shared.height,
            format: shared.format,
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: holdingFrame
                ? VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL : VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: queueFamily,
            hasAlpha: true,
            kind: .copySource,
            measureGPU: measureGPU,
            signalSemaphore: rendered.semaphore)
        target.backing = FrameTargetBacking(shared, keeping: [self, rendered])
        return target
    }
}
#endif
