#if os(Linux) || os(Android) || os(Windows)
package import Vulkan
package import VulkanC

/// What the GPU last did with an image, or does next.
package struct ImageUse: Equatable, Sendable {
    package var layout: VkImageLayout
    /// Those that wait for a semaphore, for an image that comes with one.
    package var stages: VK.PipelineStageFlags2
    package var access: VK.AccessFlags2

    package init(
        layout: VkImageLayout, stages: VK.PipelineStageFlags2, access: VK.AccessFlags2
    ) {
        self.layout = layout
        self.stages = stages
        self.access = access
    }

    /// Nothing has touched it, and what it holds does not matter.
    package static let untouched = ImageUse(
        layout: VK_IMAGE_LAYOUT_UNDEFINED, stages: [], access: [])
    /// A frame samples it.
    package static let sampled = ImageUse(
        layout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, stages: .fragmentShaderBit,
        access: .shaderSampledReadBit)
    /// A frame draws into it.
    package static let drawn = ImageUse(
        layout: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, stages: .colorAttachmentOutputBit,
        access: [.colorAttachmentReadBit, .colorAttachmentWriteBit])
    /// Pixels are copied into it.
    package static let filled = ImageUse(
        layout: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, stages: .copyBit, access: .transferWriteBit)

    private static let writes: VK.AccessFlags2 = [
        .colorAttachmentWriteBit, .transferWriteBit, .shaderWriteBit, .shaderStorageWriteBit,
        .memoryWriteBit, .hostWriteBit,
    ]

    /// What must be made visible to whatever comes next.
    var written: VK.AccessFlags2 { access.intersection(Self.writes) }

    /// Whether `next` can follow with nothing in between: it reads as this did.
    func allows(_ next: ImageUse) -> Bool {
        layout == next.layout && written.isEmpty && next.written.isEmpty
            && stages.isSuperset(of: next.stages) && access.isSuperset(of: next.access)
    }
}

/// An image that frames draw into, sample, or both, with the view and the
/// descriptor set they do it through. Both are made once, so nothing is bound
/// anew while frames repeat.
///
/// The composer keeps it until the submissions that use it complete. Only the
/// thread that records frames uses it.
@safe package final class CompositionImage {
    let image: VkBorrowed<VK.Image>
    let view: VkOwned<VK.ImageView>
    /// Nil for one that no frame samples.
    let binding: ImageBinding?
    package let width: Int32
    package let height: Int32
    package let format: VkFormat
    /// What it takes of the device's memory; 0 for one that belongs to another.
    package let bytes: UInt64
    /// The last use a submitted frame made of it.
    package internal(set) var use: ImageUse
    /// Whose image it is: an `OwnedImage`, or whoever lent it.
    private let owner: AnyObject

    /// A new image, which holds nothing yet.
    convenience init(
        _ device: VulkanDeviceLifetime, width: Int32, height: Int32, format: VkFormat,
        usage: VK.ImageUsageFlags, bindings: ImageBindings
    ) throws(CompositionError) {
        let owned = try OwnedImage(
            device, width: width, height: height, format: format, usage: usage)
        try self.init(
            owned.image.borrowed, of: owned, bytes: owned.bytes, on: device, width: width,
            height: height, format: format, use: .untouched,
            bindings: usage.contains(.sampledBit) ? bindings : nil)
    }

    /// `image`, which `owner` keeps and `use` was the last use of.
    init(
        _ image: VkBorrowed<VK.Image>, of owner: AnyObject, bytes: UInt64,
        on device: VulkanDeviceLifetime, width: Int32, height: Int32, format: VkFormat,
        use: ImageUse, bindings: ImageBindings?
    ) throws(CompositionError) {
        precondition(image.belongs(to: device), "an image of another device")
        var info = unsafe VkImageViewCreateInfo()
        unsafe info.image = image.handle.raw
        unsafe info.viewType = VK_IMAGE_VIEW_TYPE_2D
        unsafe info.format = format
        unsafe info.subresourceRange = Self.range
        guard let view = unsafe device.createImageView(info: info) else { throw .outOfMemory }
        binding = try bindings?.bind([view.handle])
        self.view = view
        self.image = image
        self.width = width
        self.height = height
        self.format = format
        self.bytes = bytes
        self.use = use
        self.owner = owner
    }

    static var range: VkImageSubresourceRange {
        VkImageSubresourceRange(
            aspectMask: VK.ImageAspectFlags.colorBit.rawValue, baseMipLevel: 0, levelCount: 1,
            baseArrayLayer: 0, layerCount: 1)
    }
}

/// An image and the memory that is its alone.
@safe private final class OwnedImage {
    let image: VkOwned<VK.Image>
    let bytes: UInt64
    private let memory: VkOwned<VK.DeviceMemory>

    init(
        _ device: VulkanDeviceLifetime, width: Int32, height: Int32, format: VkFormat,
        usage: VK.ImageUsageFlags
    ) throws(CompositionError) {
        var info = unsafe VkImageCreateInfo()
        unsafe info.imageType = VK_IMAGE_TYPE_2D
        unsafe info.format = format
        unsafe info.extent = VkExtent3D(
            width: UInt32(width), height: UInt32(height), depth: 1)
        unsafe info.mipLevels = 1
        unsafe info.arrayLayers = 1
        unsafe info.samples = VK_SAMPLE_COUNT_1_BIT
        unsafe info.tiling = VK_IMAGE_TILING_OPTIMAL
        unsafe info.usage = usage.rawValue
        guard let image = unsafe device.createImage(info: info) else { throw .outOfMemory }
        let bytes = try device.memoryRequirements(of: image).size
        memory = try device.allocateMemory(for: image)
        self.image = image
        self.bytes = bytes
    }
}
#endif
