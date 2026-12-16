// Device-level allocation shared by graphics and presentation. Format,
// usage and modifier negotiation belong to the caller.
#if os(Linux)
internal import Glibc
package import VulkanC

@safe package final class VulkanDmaBuf {
    package struct Plane {
        package let offset: UInt64
        package let rowPitch: UInt64
    }

    private let owner: VkOwnedImageBox
    package let image: VkImage
    package let planes: [Plane]
    package let modifier: UInt64
    package let fileDescriptor: Int32

    private init(image: consuming VkOwned<VkImage>, modifier: UInt64, planes: [Plane], fd: Int32) {
        unsafe self.image = image.handle
        self.owner = unsafe VkOwnedImageBox(consuming: image)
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
        let created = modifiers.withUnsafeBufferPointer { list -> VkResult in
            var modifierList = unsafe VkImageDrmFormatModifierListCreateInfoEXT()
            unsafe modifierList.sType =
                VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT
            unsafe modifierList.drmFormatModifierCount = UInt32(list.count)
            unsafe modifierList.pDrmFormatModifiers = list.baseAddress
            return withUnsafePointer(to: &modifierList) { modifierPointer in
                var external = unsafe VkExternalMemoryImageCreateInfo()
                unsafe external.sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO
                unsafe external.pNext = UnsafeRawPointer(modifierPointer)
                unsafe external.handleTypes =
                    VK.ExternalMemoryHandleTypeFlags.dmaBufBitEXT.rawValue
                return withUnsafePointer(to: &external) { externalPointer in
                    var info = unsafe VkImageCreateInfo()
                    unsafe info.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
                    unsafe info.pNext = UnsafeRawPointer(externalPointer)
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
                    return unsafe createImage(handle, &info, nil, &image)
                }
            }
        }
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
        unsafe dedicated.sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO
        unsafe dedicated.image = image
        let allocated = withUnsafePointer(to: &dedicated) { dedicatedPointer -> VkResult in
            var export = unsafe VkExportMemoryAllocateInfo()
            unsafe export.sType = VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO
            unsafe export.pNext = UnsafeRawPointer(dedicatedPointer)
            unsafe export.handleTypes = VK.ExternalMemoryHandleTypeFlags.dmaBufBitEXT.rawValue
            return withUnsafePointer(to: &export) { exportPointer in
                var info = unsafe VkMemoryAllocateInfo()
                unsafe info.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO
                unsafe info.pNext = UnsafeRawPointer(exportPointer)
                unsafe info.allocationSize = requirements.size
                unsafe info.memoryTypeIndex = typeIndex
                return unsafe allocateMemory(handle, &info, nil, &memory)
            }
        }
        guard allocated == VK_SUCCESS, let boundMemory = unsafe memory,
            unsafe bindImageMemory(handle, image, boundMemory, 0) == VK_SUCCESS
        else {
            report("allocating or binding exported memory failed: \(allocated.rawValue)")
            return nil
        }

        // The modifier the driver chose, and each memory plane's layout.
        var properties = unsafe VkImageDrmFormatModifierPropertiesEXT()
        unsafe properties.sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT
        guard unsafe getModifier(handle, image, &properties) == VK_SUCCESS,
            unsafe modifiers.contains(properties.drmFormatModifier),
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
        guard unsafe getMemoryFd(handle, &getFd, &fd) == VK_SUCCESS, fd >= 0 else {
            report("exporting the image's memory failed")
            return nil
        }

        bound = true
        let owned = unsafe VkOwned(
            adopting: image, device: device,
            destroy: { d, img in
                unsafe destroyImage(d, img, nil)
                unsafe freeMemory(d, boundMemory, nil)
            })
        return unsafe VulkanDmaBuf(
            image: owned, modifier: properties.drmFormatModifier,
            planes: planes, fd: fd)
    }

    /// A memory type among `allowed` for the selected memory class: device-local, or
    /// host-cached system memory, then any system memory. Falls back to the
    /// first allowed.
    private static func memoryTypeIndex(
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
            switch preferHost {
            case false: [{ $0 & deviceLocal != 0 }]
            case true:
                [
                    { $0 & deviceLocal == 0 && $0 & hostCached != 0 },
                    { $0 & deviceLocal == 0 },
                ]
            }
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
        var list = unsafe VkDrmFormatModifierPropertiesList2EXT()
        unsafe list.sType = VK_STRUCTURE_TYPE_DRM_FORMAT_MODIFIER_PROPERTIES_LIST_2_EXT
        var properties = unsafe VkFormatProperties2()
        unsafe properties.sType = VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_2
        withUnsafeMutablePointer(to: &list) { listPointer in
            unsafe properties.pNext = UnsafeMutableRawPointer(listPointer)
            unsafe getFormatProperties(device.physicalDevice, format, &properties)
        }
        var entries = unsafe [VkDrmFormatModifierProperties2EXT](
            repeating: VkDrmFormatModifierProperties2EXT(),
            count: Int(list.drmFormatModifierCount))
        entries.withUnsafeMutableBufferPointer { buffer in
            unsafe list.pDrmFormatModifierProperties = buffer.baseAddress
            withUnsafeMutablePointer(to: &list) { listPointer in
                unsafe properties.pNext = UnsafeMutableRawPointer(listPointer)
                unsafe getFormatProperties(device.physicalDevice, format, &properties)
            }
        }
        return entries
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
    unsafe externalInfo.sType =
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO
    unsafe externalInfo.handleType =
        VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT

    var modifierInfo =
        unsafe VkPhysicalDeviceImageDrmFormatModifierInfoEXT()
    unsafe modifierInfo.sType =
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_DRM_FORMAT_MODIFIER_INFO_EXT
    unsafe modifierInfo.drmFormatModifier = modifier
    unsafe modifierInfo.sharingMode = VK_SHARING_MODE_EXCLUSIVE

    var imageInfo = unsafe VkPhysicalDeviceImageFormatInfo2()
    unsafe imageInfo.sType =
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_FORMAT_INFO_2
    unsafe imageInfo.format = format
    unsafe imageInfo.type = VK_IMAGE_TYPE_2D
    unsafe imageInfo.tiling =
        VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT
    unsafe imageInfo.usage = usage.rawValue

    var externalProperties =
        unsafe VkExternalImageFormatProperties()
    unsafe externalProperties.sType =
        VK_STRUCTURE_TYPE_EXTERNAL_IMAGE_FORMAT_PROPERTIES
    var imageProperties = unsafe VkImageFormatProperties2()
    unsafe imageProperties.sType =
        VK_STRUCTURE_TYPE_IMAGE_FORMAT_PROPERTIES_2
    let result = withUnsafePointer(to: &externalInfo) {
        externalPointer in
        unsafe modifierInfo.pNext =
            UnsafeRawPointer(externalPointer)
        return withUnsafePointer(to: &modifierInfo) {
            modifierPointer in
            unsafe imageInfo.pNext =
                UnsafeRawPointer(modifierPointer)
            return withUnsafeMutablePointer(
                to: &externalProperties
            ) { externalPropertiesPointer in
                unsafe imageProperties.pNext =
                    UnsafeMutableRawPointer(
                        externalPropertiesPointer)
                return unsafe getImageFormatProperties(
                    physicalDevice,
                    &imageInfo,
                    &imageProperties)
            }
        }
    }
    guard result == VK_SUCCESS else { return false }
    let features =
        unsafe externalProperties
        .externalMemoryProperties.externalMemoryFeatures
    return features & requiredExternalFeature != 0
}

#endif
