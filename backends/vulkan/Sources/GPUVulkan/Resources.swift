#if os(Linux)
internal import Vulkan
internal import VulkanC
internal import GPUCore

extension VulkanDeviceLifetime {
    func allocate(_ requirements: VkMemoryRequirements, flags: UInt32)
        throws(GPUError) -> VkOwned<VkDeviceMemory>
    {
        guard
            let vkGetPhysicalDeviceMemoryProperties = unsafe instance.dispatch
                .vkGetPhysicalDeviceMemoryProperties
        else { throw .deviceUnavailable("Incomplete Vulkan dispatch") }
        var props = VkPhysicalDeviceMemoryProperties()
        unsafe vkGetPhysicalDeviceMemoryProperties(physicalDevice, &props)
        let index = withUnsafeBytes(of: props.memoryTypes) { bytes in
            let types = unsafe bytes.bindMemory(to: VkMemoryType.self)
            return (0..<Int(props.memoryTypeCount)).first {
                unsafe requirements.memoryTypeBits & (1 << $0) != 0
                    && types[$0].propertyFlags & flags == flags
            }
        }
        guard let index else { throw .deviceUnavailable("No matching Vulkan memory type") }
        var info = unsafe VkMemoryAllocateInfo()
        unsafe info.memoryTypeIndex = UInt32(index)
        unsafe info.allocationSize = requirements.size
        guard let allocation = unsafe allocateMemory(info: info) else {
            throw .allocationFailed(label: "Vulkan memory", bytes: Int(requirements.size))
        }
        return unsafe allocation
    }
}

// Mapped once. Coherent memory needs no host flush. Callers synchronize writes
// with their slots' completion and keep each access within the recorded length.
@safe final class Buffer {
    let buffer: VkOwned<VkBuffer>
    let memory: VkOwned<VkDeviceMemory>
    let contents: UnsafeMutableRawPointer
    private let unmap: PFN_vkUnmapMemory
    let length: Int

    init(_ gpu: VulkanDeviceLifetime, size: Int) throws(GPUError) {
        guard let vkGetBufferMemoryRequirements = unsafe gpu.dispatch.vkGetBufferMemoryRequirements,
            let vkBindBufferMemory = unsafe gpu.dispatch.vkBindBufferMemory,
            let vkMapMemory = unsafe gpu.dispatch.vkMapMemory,
            let vkUnmapMemory = unsafe gpu.dispatch.vkUnmapMemory
        else { throw .deviceUnavailable("Incomplete Vulkan dispatch") }
        unsafe unmap = vkUnmapMemory
        guard size > 0 else { throw .invalidResource }
        var info = unsafe VkBufferCreateInfo()
        unsafe info.size = UInt64(size)
        unsafe info.usage =
            VK_BUFFER_USAGE_INDEX_BUFFER_BIT.rawValue
            | VK_BUFFER_USAGE_STORAGE_BUFFER_BIT.rawValue
            | VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT.rawValue
        guard let b = unsafe gpu.createBuffer(info: info) else {
            throw .allocationFailed(label: "buffer", bytes: size)
        }
        var req = VkMemoryRequirements()
        unsafe vkGetBufferMemoryRequirements(gpu.handle, b.handle, &req)
        let allocation = try unsafe gpu.allocate(
            req,
            flags: VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT.rawValue
                | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT.rawValue)
        try unsafe checked(
            vkBindBufferMemory(gpu.handle, b.handle, allocation.handle, 0),
            "vkBindBufferMemory")
        var address: UnsafeMutableRawPointer?
        try unsafe checked(
            vkMapMemory(gpu.handle, allocation.handle, 0, info.size, 0, &address),
            "vkMapMemory")
        unsafe self.contents = address!
        length = size
        unsafe self.buffer = b
        unsafe self.memory = allocation
    }

    deinit { unsafe unmap(memory.device.handle, memory.handle) }
}

@safe final class Target {
    let view: VkOwned<VkImageView>
    let owned: VkOwned<VkImage>?
    let sampled: Bool
    let format: TextureFormat
    let allocation: VkOwned<VkDeviceMemory>?
    let external: VulkanDmaBuf?
    let image: VkImage
    let extent: VkExtent2D
    let range: VkImageSubresourceRange
    var layout = VK_IMAGE_LAYOUT_UNDEFINED

    init(_ gpu: VulkanDeviceLifetime, _ desc: TextureDescriptor, _ modifiers: [UInt64])
        throws(GPUError)
    {
        guard desc.dimension == .d2, desc.sampleCount == 1, desc.mipLevels == 1,
            desc.usage.contains(.renderTarget), !desc.usage.contains(.storage), !desc.cpuAccess,
            let width = UInt32(exactly: desc.width), let height = UInt32(exactly: desc.height),
            width > 0, height > 0
        else { throw .invalidResource }
        extent = VkExtent2D(width: width, height: height)
        self.format = desc.format
        sampled = desc.usage.contains(.sampled)
        let format: VkFormat
        let aspect: VkImageAspectFlagBits
        switch desc.format {
        case .bgra8UnormSrgb:
            format = VK_FORMAT_B8G8R8A8_SRGB
            aspect = VK_IMAGE_ASPECT_COLOR_BIT
            var detail = ""
            guard
                let shared = VulkanDmaBuf.allocate(
                    device: gpu, width: width, height: height, format: format,
                    usage: VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT.rawValue
                        | VK_IMAGE_USAGE_SAMPLED_BIT.rawValue,
                    modifiers: modifiers, report: { detail = $0 })
            else { throw .surface(detail) }
            external = shared
            unsafe self.image = shared.image
            unsafe self.owned = nil
            unsafe self.allocation = nil
        case .depth32Float, .rgba16Float:
            let depth = desc.format.isDepth
            format = depth ? VK_FORMAT_D32_SFLOAT : VK_FORMAT_R16G16B16A16_SFLOAT
            aspect = depth ? VK_IMAGE_ASPECT_DEPTH_BIT : VK_IMAGE_ASPECT_COLOR_BIT
            var info = unsafe VkImageCreateInfo()
            unsafe info.imageType = VK_IMAGE_TYPE_2D
            unsafe info.format = format
            unsafe info.extent = VkExtent3D(width: width, height: height, depth: 1)
            unsafe info.mipLevels = 1
            unsafe info.arrayLayers = 1
            unsafe info.samples = VK_SAMPLE_COUNT_1_BIT
            unsafe info.usage =
                depth
                ? VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT.rawValue
                : VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT.rawValue
            if sampled { unsafe info.usage |= VK_IMAGE_USAGE_SAMPLED_BIT.rawValue }
            guard let d = unsafe gpu.createImage(info: info) else { throw .invalidResource }
            var req = VkMemoryRequirements()
            guard
                let vkGetImageMemoryRequirements = unsafe gpu.dispatch.vkGetImageMemoryRequirements,
                let vkBindImageMemory = unsafe gpu.dispatch.vkBindImageMemory
            else { throw .deviceUnavailable("Incomplete Vulkan dispatch") }
            unsafe vkGetImageMemoryRequirements(gpu.handle, d.handle, &req)
            let memory = try unsafe gpu.allocate(
                req, flags: VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT.rawValue)
            try unsafe checked(
                vkBindImageMemory(gpu.handle, d.handle, memory.handle, 0),
                "vkBindImageMemory")
            unsafe self.image = d.handle
            unsafe self.owned = consume d
            unsafe self.allocation = consume memory
            external = nil
        default: throw .invalidResource
        }
        range = VkImageSubresourceRange(
            aspectMask: aspect.rawValue, baseMipLevel: 0,
            levelCount: 1, baseArrayLayer: 0, layerCount: 1)
        var info = unsafe VkImageViewCreateInfo()
        unsafe info.image = image
        unsafe info.viewType = VK_IMAGE_VIEW_TYPE_2D
        unsafe info.format = format
        unsafe info.subresourceRange = range
        guard let v = unsafe gpu.createImageView(info: info) else { throw .invalidResource }
        unsafe self.view = v
    }
}
#endif
