// Device-level allocation shared by graphics and presentation. Format,
// usage and modifier negotiation belong to the caller.
#if os(Linux)
internal import Glibc
package import VulkanC

@safe package final class VulkanDmaBuf: Sendable {
    package struct Plane: Sendable {
        package let offset: UInt64
        package let rowPitch: UInt64
    }

    package let owner: VkOwnedImageBox
    package var image: VkBorrowed<VK.Image> { owner.borrowed }
    package let planes: [Plane]
    package let modifier: UInt64
    package let fileDescriptor: Int32

    private init(image: consuming VkOwned<VK.Image>, modifier: UInt64, planes: [Plane], fd: Int32) {
        self.owner = VkOwnedImageBox(consuming: image)
        self.modifier = modifier
        self.planes = planes
        fileDescriptor = fd
    }

    deinit { close(fileDescriptor) }

    package static func allocate(
        device: VulkanDeviceLifetime, width: UInt32, height: UInt32,
        format: VkFormat, usage: VkImageUsageFlags, modifiers: [UInt64],
        hostCached: Bool = false, report: (String) -> Void
    ) -> VulkanDmaBuf? {
        let dispatch = device.dispatch
        let handle = unsafe device.handle
        guard width > 0, height > 0, !modifiers.isEmpty, format != VK_FORMAT_UNDEFINED,
            let createImage = unsafe dispatch.vkCreateImage,
            let destroyImage = unsafe dispatch.vkDestroyImage,
            let allocateMemory = unsafe dispatch.vkAllocateMemory,
            let freeMemory = unsafe dispatch.vkFreeMemory,
            let bindImageMemory = unsafe dispatch.vkBindImageMemory,
            let getRequirements = unsafe dispatch.vkGetImageMemoryRequirements,
            let getModifier = unsafe dispatch.vkGetImageDrmFormatModifierPropertiesEXT,
            let getLayout = unsafe dispatch.vkGetImageSubresourceLayout,
            let getMemoryFd = unsafe dispatch.vkGetMemoryFdKHR
        else {
            report("cannot export a \(width)x\(height) image of format \(format.rawValue)")
            return nil
        }

        // The image, in one of the listed modifiers, exportable as a DMA-BUF.
        var image: VkImage? = nil
        let created = unsafe withVulkanArray(modifiers.span) { count, list -> VkResult in
            var modifierList = unsafe VkImageDrmFormatModifierListCreateInfoEXT()
            unsafe modifierList.drmFormatModifierCount = count
            unsafe modifierList.pDrmFormatModifiers = list
            var external = unsafe VkExternalMemoryImageCreateInfo()
            unsafe external.handleTypes = VK.ExternalMemoryHandleTypeFlags.dmaBufBitEXT.rawValue
            var info = unsafe VkImageCreateInfo()
            unsafe info.imageType = VK_IMAGE_TYPE_2D
            unsafe info.format = format
            unsafe info.extent = VkExtent3D(width: width, height: height, depth: 1)
            unsafe info.mipLevels = 1
            unsafe info.arrayLayers = 1
            unsafe info.samples = VK_SAMPLE_COUNT_1_BIT
            unsafe info.tiling = VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT
            unsafe info.usage = usage
            unsafe info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
            unsafe info.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED
            return unsafe VK.withInput(&info, &external, &modifierList) {
                unsafe createImage(handle, $0.pointer, nil, &image)
            }
        }
        guard let created else { report("modifier count exceeds UInt32"); return nil }
        guard created == VK_SUCCESS, let image = unsafe image else {
            report("vkCreateImage for export failed: \(created.rawValue)")
            return nil
        }
        var bound = false
        var memory: VkDeviceMemory? = nil
        defer {
            if !bound {
                if let memory = unsafe memory { unsafe freeMemory(handle, memory, nil) }
                unsafe destroyImage(handle, image, nil)
            }
        }

        // Dedicated, exportable memory of the placement's type.
        var requirements = VkMemoryRequirements()
        unsafe getRequirements(handle, image, &requirements)
        guard
            let typeIndex = memoryTypeIndex(
                device: device, allowed: requirements.memoryTypeBits, hostCached: hostCached)
        else {
            report("no memory type for an exported image")
            return nil
        }
        var dedicated = unsafe VkMemoryDedicatedAllocateInfo()
        unsafe dedicated.image = image
        var export = unsafe VkExportMemoryAllocateInfo()
        unsafe export.handleTypes = VK.ExternalMemoryHandleTypeFlags.dmaBufBitEXT.rawValue
        var info = unsafe VkMemoryAllocateInfo()
        unsafe info.allocationSize = requirements.size
        unsafe info.memoryTypeIndex = typeIndex
        let allocated = unsafe VK.withInput(&info, &export, &dedicated) {
            unsafe allocateMemory(handle, $0.pointer, nil, &memory)
        }
        guard allocated == VK_SUCCESS, let boundMemory = unsafe memory else {
            report("vkAllocateMemory failed: \(allocated.rawValue)")
            return nil
        }
        let binding = unsafe bindImageMemory(handle, image, boundMemory, 0)
        guard binding == VK_SUCCESS else {
            report("vkBindImageMemory failed: \(binding.rawValue)")
            return nil
        }

        // The modifier the driver chose, and each memory plane's layout.
        var properties = unsafe VkImageDrmFormatModifierPropertiesEXT()
        unsafe properties.sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT
        let queried = unsafe getModifier(handle, image, &properties)
        guard queried == VK_SUCCESS else {
            report("vkGetImageDrmFormatModifierPropertiesEXT failed: \(queried.rawValue)")
            return nil
        }
        guard unsafe modifiers.contains(properties.drmFormatModifier),
            let planeCount = unsafe modifierPlaneCount(
                device: device, format: format, modifier: properties.drmFormatModifier),
            (1...4).contains(planeCount)
        else {
            report("the exported image's modifier is outside its list")
            return nil
        }
        let aspects: [VkImageAspectFlagBits] = [
            VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT, VK_IMAGE_ASPECT_MEMORY_PLANE_1_BIT_EXT,
            VK_IMAGE_ASPECT_MEMORY_PLANE_2_BIT_EXT, VK_IMAGE_ASPECT_MEMORY_PLANE_3_BIT_EXT,
        ]
        let planes = aspects.prefix(planeCount).map { aspect -> Plane in
            var subresource = VkImageSubresource()
            subresource.aspectMask = aspect.rawValue
            var layout = VkSubresourceLayout()
            unsafe getLayout(handle, image, &subresource, &layout)
            return Plane(offset: layout.offset, rowPitch: layout.rowPitch)
        }

        var getFd = unsafe VkMemoryGetFdInfoKHR()
        unsafe getFd.sType = VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR
        unsafe getFd.memory = boundMemory
        unsafe getFd.handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT
        var fd: Int32 = -1
        let exported = unsafe getMemoryFd(handle, &getFd, &fd)
        guard exported == VK_SUCCESS, fd >= 0 else {
            report("vkGetMemoryFdKHR failed: \(exported.rawValue)")
            return nil
        }

        bound = true
        let owned = unsafe VkOwned(
            adopting: VK.Image(image), device: device,
            destroy: { d, img in
                unsafe destroyImage(d, img.raw, nil)
                unsafe freeMemory(d, boundMemory, nil)
            })
        return unsafe VulkanDmaBuf(
            image: owned, modifier: properties.drmFormatModifier,
            planes: planes, fd: fd)
    }

    /// A memory type among `allowed`: device-local unless `hostCached` asks for
    /// system memory, then host-cached system memory, then any system memory.
    /// Falls back to the first allowed.
    ///
    /// NVIDIA allows a buffer in system memory a type without properties too.
    /// Through that one the GPU does not look into the CPU's caches, and reads
    /// what the memory held before the CPU's last writes.
    package static func memoryTypeIndex(
        device: VulkanDeviceLifetime, allowed: UInt32, hostCached preferHost: Bool
    ) -> UInt32? {
        guard allowed != 0,
            let getProperties = unsafe device.instance.dispatch.vkGetPhysicalDeviceMemoryProperties
        else { return nil }
        var properties = VkPhysicalDeviceMemoryProperties()
        unsafe getProperties(device.physicalDevice, &properties)
        let deviceLocal = VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT.rawValue
        let types = withUnsafeBytes(of: properties.memoryTypes) { bytes in
            unsafe Array(bytes.bindMemory(to: VkMemoryType.self))
        }
        let allowedIndices = (0..<Int(properties.memoryTypeCount)).filter {
            allowed & (1 << UInt32($0)) != 0
        }
        let hostCached = VK_MEMORY_PROPERTY_HOST_CACHED_BIT.rawValue
        let preferred: [(VkMemoryPropertyFlags) -> Bool] =
            (preferHost ? [] : [{ $0 & deviceLocal != 0 }]) + [
                { $0 & deviceLocal == 0 && $0 & hostCached != 0 },
                { $0 & deviceLocal == 0 },
            ]
        let index =
            preferred.lazy.compactMap { matches in
                allowedIndices.first { matches(types[$0].propertyFlags) }
            }.first ?? allowedIndices.first
        return index.map { UInt32($0) }
    }

    /// Intersect the consumer's layouts with the exact producer usage.
    package static func exportModifiers(
        device: VulkanDeviceLifetime, format: VkFormat,
        usage: VK.ImageUsageFlags
    ) -> [UInt64] {
        guard let query = unsafe device.instance.dispatch.vkGetPhysicalDeviceImageFormatProperties2
        else { return [] }
        return properties(device: device, format: format).compactMap { entry in
            let modifier = entry.drmFormatModifier
            guard
                unsafe supportsDmaBufImage(
                    physicalDevice: device.physicalDevice,
                    getImageFormatProperties: query, format: format, modifier: modifier,
                    usage: usage,
                    requiredExternalFeature: VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT.rawValue)
            else { return nil }
            return modifier
        }
    }

    /// How many memory planes `modifier` lays `format` out in.
    private static func modifierPlaneCount(
        device: VulkanDeviceLifetime, format: VkFormat, modifier: UInt64
    ) -> Int? {
        properties(device: device, format: format).first { $0.drmFormatModifier == modifier }
            .map { Int($0.drmFormatModifierPlaneCount) }
    }

    private static func properties(device: VulkanDeviceLifetime, format: VkFormat)
        -> [VkDrmFormatModifierProperties2EXT]
    {
        guard
            let getFormatProperties = unsafe device.instance.dispatch
                .vkGetPhysicalDeviceFormatProperties2
        else { return [] }
        return unsafe drmModifiers { unsafe getFormatProperties(device.physicalDevice, format, $0) }
    }
}

/// The second call may write fewer modifiers. The driver never owns the array.
@unsafe package func drmModifiers(
    _ query: (UnsafeMutablePointer<VkFormatProperties2>) -> Void
) -> [VkDrmFormatModifierProperties2EXT] {
    var list = unsafe VkDrmFormatModifierPropertiesList2EXT()
    var root = unsafe VkFormatProperties2()
    unsafe VK.withOutput(&root, &list) { unsafe query($0.pointer) }
    let capacity = unsafe Int(list.drmFormatModifierCount)
    guard capacity > 0 else { return [] }
    return unsafe [VkDrmFormatModifierProperties2EXT](unsafeUninitializedCapacity: capacity) {
        buffer, written in
        unsafe list.pDrmFormatModifierProperties = buffer.baseAddress
        defer { unsafe list.pDrmFormatModifierProperties = nil }
        unsafe VK.withOutput(&root, &list) { unsafe query($0.pointer) }
        let count = unsafe Int(list.drmFormatModifierCount)
        written = count <= capacity ? count : 0
    }
}

@unsafe package func supportsDmaBufImage(
    physicalDevice: VkPhysicalDevice,
    getImageFormatProperties:
        PFN_vkGetPhysicalDeviceImageFormatProperties2,
    format: VkFormat,
    modifier: UInt64,
    usage: VK.ImageUsageFlags,
    requiredExternalFeature: UInt32
) -> Bool {
    var externalInfo =
        unsafe VkPhysicalDeviceExternalImageFormatInfo()
    unsafe externalInfo.handleType =
        VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT

    var modifierInfo =
        unsafe VkPhysicalDeviceImageDrmFormatModifierInfoEXT()
    unsafe modifierInfo.drmFormatModifier = modifier
    unsafe modifierInfo.sharingMode = VK_SHARING_MODE_EXCLUSIVE

    var imageInfo = unsafe VkPhysicalDeviceImageFormatInfo2()
    unsafe imageInfo.format = format
    unsafe imageInfo.type = VK_IMAGE_TYPE_2D
    unsafe imageInfo.tiling =
        VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT
    unsafe imageInfo.usage = usage.rawValue

    var externalProperties =
        unsafe VkExternalImageFormatProperties()
    var imageProperties = unsafe VkImageFormatProperties2()
    let result = unsafe VK.withInput(&imageInfo, &modifierInfo, &externalInfo) { input in
        unsafe VK.withOutput(&imageProperties, &externalProperties) { output in
            unsafe getImageFormatProperties(physicalDevice, input.pointer, output.pointer)
        }
    }
    guard result == VK_SUCCESS else { return false }
    let features =
        unsafe externalProperties
        .externalMemoryProperties.externalMemoryFeatures
    return features & requiredExternalFeature != 0
}

#endif
