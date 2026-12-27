import RendererVulkan
import Vulkan
import VulkanC

/// Borrowed by both encoders on one queue. The fixture owns the image
/// through the last readback, including when Graphite consumes a native pass.
@safe final class ComparisonImage {
    static let usage: VK.ImageUsageFlags = [
        .colorAttachmentBit, .inputAttachmentBit, .transferSrcBit, .transferDstBit, .sampledBit,
    ]
    let format: VkFormat
    let view: VkOwned<VK.ImageView>
    let image: VkOwned<VK.Image>
    private let memory: VkOwned<VK.DeviceMemory>
    private let bytes: UInt64
    let extent: VkExtent2D

    init(_ gpu: VulkanDeviceLifetime, extent: VkExtent2D, format: VkFormat) throws {
        self.format = format
        self.extent = extent
        var info = unsafe VkImageCreateInfo()
        unsafe info.imageType = VK_IMAGE_TYPE_2D
        unsafe info.format = format
        unsafe info.extent = VkExtent3D(width: extent.width, height: extent.height, depth: 1)
        unsafe info.mipLevels = 1
        unsafe info.arrayLayers = 1
        unsafe info.samples = VK_SAMPLE_COUNT_1_BIT
        unsafe info.tiling = VK_IMAGE_TILING_OPTIMAL
        unsafe info.usage = Self.usage.rawValue
        guard let image = unsafe gpu.createImage(info: info) else {
            throw VulkanLaneTestFailure.requirement("comparison image")
        }
        var req = VkMemoryRequirements()
        unsafe vkGetImageMemoryRequirements(gpu.handle, image.handle.raw, &req)
        var alloc = unsafe VkMemoryAllocateInfo()
        unsafe alloc.allocationSize = req.size
        unsafe alloc.memoryTypeIndex = UInt32(req.memoryTypeBits.trailingZeroBitCount)
        guard req.memoryTypeBits != 0, let memory = unsafe gpu.allocateMemory(info: alloc),
            unsafe vkBindImageMemory(gpu.handle, image.handle.raw, memory.handle.raw, 0)
                == VK_SUCCESS
        else { throw VulkanLaneTestFailure.requirement("comparison image memory") }
        var vi = unsafe VkImageViewCreateInfo()
        unsafe vi.image = image.handle.raw
        unsafe vi.viewType = VK_IMAGE_VIEW_TYPE_2D
        unsafe vi.format = format
        unsafe vi.subresourceRange = Self.range
        guard let view = unsafe gpu.createImageView(info: vi) else {
            throw VulkanLaneTestFailure.requirement("comparison image view")
        }
        self.view = consume view
        self.image = consume image
        self.memory = consume memory
        bytes = req.size
    }

    static var range: VkImageSubresourceRange {
        VkImageSubresourceRange(
            aspectMask: VK_IMAGE_ASPECT_COLOR_BIT.rawValue, baseMipLevel: 0, levelCount: 1,
            baseArrayLayer: 0, layerCount: 1)
    }

    func params(layout: VkImageLayout) -> ScanoutImageParams {
        unsafe ScanoutImageParams(
            image: image.handle.raw, memory: memory.handle.raw, allocSize: bytes,
            width: Int32(extent.width), height: Int32(extent.height), format: format,
            tiling: VK_IMAGE_TILING_OPTIMAL, initialLayout: layout, usageFlags: Self.usage,
            queueFamilyIndex: image.device.graphicsQueueFamily, hasAlpha: true)
    }
}
