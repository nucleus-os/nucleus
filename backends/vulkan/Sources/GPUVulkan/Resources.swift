#if os(Linux) || os(Android) || os(Windows)
internal import Vulkan
internal import VulkanC
internal import GPUCore

extension VulkanDeviceLifetime {
    func allocate(_ requirements: VkMemoryRequirements, flags: UInt32)
        throws(GPUError) -> VkOwned<VK.DeviceMemory>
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
        return allocation
    }
}

// Mapped once. Coherent memory needs no host flush. Callers synchronize writes
// with their slots' completion and keep each access within the recorded length.
@safe final class Buffer: SubmissionResource {
    var device: VulkanDeviceLifetime { buffer.device }
    var lastUse: UInt64 = 0
    let buffer: VkOwned<VK.Buffer>
    let memory: VkOwned<VK.DeviceMemory>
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
            VK.bits(VK_BUFFER_USAGE_INDEX_BUFFER_BIT)
            | VK.bits(VK_BUFFER_USAGE_STORAGE_BUFFER_BIT)
            | VK.bits(VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT)
        guard let b = unsafe gpu.createBuffer(info: info) else {
            throw .allocationFailed(label: "buffer", bytes: size)
        }
        var req = VkMemoryRequirements()
        unsafe vkGetBufferMemoryRequirements(gpu.handle, b.handle.raw, &req)
        let allocation = try gpu.allocate(
            req,
            flags: VK.bits(VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT)
                | VK.bits(VK_MEMORY_PROPERTY_HOST_COHERENT_BIT))
        try unsafe checked(
            vkBindBufferMemory(gpu.handle, b.handle.raw, allocation.handle.raw, 0),
            "vkBindBufferMemory")
        var address: UnsafeMutableRawPointer?
        try unsafe checked(
            vkMapMemory(gpu.handle, allocation.handle.raw, 0, info.size, 0, &address),
            "vkMapMemory")
        unsafe self.contents = address!
        length = size
        self.buffer = b
        self.memory = allocation
    }

    deinit { unsafe unmap(memory.device.handle, memory.handle.raw) }
}

/// The format of an image the window shows. Android's hardware buffers have no
/// BGRA one.
#if os(Android)
let presentationFormat = TextureFormat.rgba8UnormSrgb
let presentationVkFormat = VK_FORMAT_R8G8B8A8_SRGB
typealias SharedImage = VulkanHardwareImage

/// A hardware buffer and the image this device draws it through.
@safe final class VulkanHardwareImage {
    let buffer: HardwareBuffer
    private let owner: VkOwnedImageBox
    var image: VkBorrowed<VK.Image> { owner.borrowed }

    init(_ gpu: VulkanDeviceLifetime, width: UInt32, height: UInt32) throws(GPUError) {
        guard let buffer = HardwareBuffer(width: Int(width), height: Int(height)) else {
            throw .allocationFailed(label: "hardware buffer", bytes: Int(width) * Int(height) * 4)
        }
        var detail = ""
        // The buffer itself has no sRGB format, so a view gives it one.
        guard
            let owner = gpu.importHardwareBuffer(
                buffer,
                usage: VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT.rawValue
                    | VK_IMAGE_USAGE_SAMPLED_BIT.rawValue,
                flags: VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT.rawValue, report: { detail = $0 })
        else { throw .surface(detail) }
        self.buffer = buffer
        self.owner = owner
    }
}
#elseif os(Windows)
let presentationFormat = TextureFormat.bgra8UnormSrgb
let presentationVkFormat = VK_FORMAT_B8G8R8A8_SRGB
typealias SharedImage = VulkanWindowsImage

/// An image in memory a window's device imports.
@safe final class VulkanWindowsImage {
    /// The handles a window imports, which it keeps open. They keep neither
    /// this device nor the image.
    @safe final class Handles: Sendable {
        let memory: SharedHandle
        let timeline: SharedHandle

        init(memory: SharedHandle, timeline: SharedHandle) {
            self.memory = memory
            self.timeline = timeline
        }
    }

    let handles: Handles
    private let owner: VkOwnedImageBox
    var image: VkBorrowed<VK.Image> { owner.borrowed }

    init(_ gpu: VulkanDeviceLifetime, width: UInt32, height: UInt32, timeline: SharedHandle)
        throws(GPUError)
    {
        var detail = ""
        guard
            let (image, memory) = gpu.makeSharedImage(
                width: Int(width), height: Int(height), report: { detail = $0 })
        else { throw .surface(detail) }
        owner = image
        handles = Handles(memory: memory, timeline: timeline)
    }
}
#else
let presentationFormat = TextureFormat.bgra8UnormSrgb
let presentationVkFormat = VK_FORMAT_B8G8R8A8_SRGB
typealias SharedImage = VulkanDmaBuf
#endif

@safe final class Target: SubmissionResource {
    var device: VulkanDeviceLifetime { view.device }
    var lastUse: UInt64 = 0
    let view: VkOwned<VK.ImageView>
    let owned: VkOwned<VK.Image>?
    let sampled: Bool
    let format: TextureFormat
    let allocation: VkOwned<VK.DeviceMemory>?
    let external: SharedImage?
    let image: VkImage
    let extent: VkExtent2D
    let range: VkImageSubresourceRange
    var layout = VK_IMAGE_LAYOUT_UNDEFINED

    init(_ queue: Queue, _ desc: TextureDescriptor, _ modifiers: [UInt64]) throws(GPUError) {
        let gpu = queue.gpu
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
        case presentationFormat:
            format = presentationVkFormat
            aspect = VK_IMAGE_ASPECT_COLOR_BIT
            #if os(Android)
            let shared = try VulkanHardwareImage(gpu, width: width, height: height)
            #elseif os(Windows)
            let shared = try VulkanWindowsImage(
                gpu, width: width, height: height, timeline: queue.sharedTimeline)
            #else
            var detail = ""
            guard
                let shared = VulkanDmaBuf.allocate(
                    device: gpu, width: width, height: height, format: format,
                    usage: VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT.rawValue
                        | VK_IMAGE_USAGE_SAMPLED_BIT.rawValue,
                    modifiers: modifiers, report: { detail = $0 })
            else { throw .surface(detail) }
            #endif
            external = shared
            unsafe self.image = shared.image.handle.raw
            self.owned = nil
            self.allocation = nil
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
                ? VK.bits(VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT)
                : VK.bits(VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT)
            if sampled { unsafe info.usage |= VK.bits(VK_IMAGE_USAGE_SAMPLED_BIT) }
            guard let d = unsafe gpu.createImage(info: info) else { throw .invalidResource }
            var req = VkMemoryRequirements()
            guard
                let vkGetImageMemoryRequirements = unsafe gpu.dispatch.vkGetImageMemoryRequirements,
                let vkBindImageMemory = unsafe gpu.dispatch.vkBindImageMemory
            else { throw .deviceUnavailable("Incomplete Vulkan dispatch") }
            unsafe vkGetImageMemoryRequirements(gpu.handle, d.handle.raw, &req)
            let memory = try gpu.allocate(
                req, flags: VK.bits(VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT))
            try unsafe checked(
                vkBindImageMemory(gpu.handle, d.handle.raw, memory.handle.raw, 0),
                "vkBindImageMemory")
            unsafe self.image = d.handle.raw
            self.owned = consume d
            self.allocation = consume memory
            external = nil
        default: throw .invalidResource
        }
        range = VkImageSubresourceRange(
            aspectMask: VK.bits(aspect), baseMipLevel: 0,
            levelCount: 1, baseArrayLayer: 0, layerCount: 1)
        var info = unsafe VkImageViewCreateInfo()
        unsafe info.image = image
        unsafe info.viewType = VK_IMAGE_VIEW_TYPE_2D
        unsafe info.format = format
        unsafe info.subresourceRange = range
        guard let v = unsafe gpu.createImageView(info: info) else { throw .invalidResource }
        self.view = v
    }
}
#endif
