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
import Glibc
import NucleusDiagnostics
package import NucleusDmaBufLayout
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
    private let image: VkOwnedImageBox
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
        image: consuming VkOwned<VkImage>, width: UInt32, height: UInt32, drmFormat: UInt32,
        modifier: UInt64, planes: [DmaBufPlane], fileDescriptor: Int32, queueFamily: UInt32
    ) {
        unsafe self.imageHandle = image.handle
        self.image = unsafe VkOwnedImageBox(consuming: image)
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
        self.fileDescriptor = fileDescriptor
        self.queueFamily = queueFamily
    }

    deinit { close(fileDescriptor) }

    /// The image as one frame's target, signaling `completion` when its
    /// rendering ends. A fresh image and one the compositor last sampled both
    /// start undefined: the frame redraws all of it. Only for an image
    /// allocated as a render target.
    package func frameTarget(signaling completion: RenderCompletionSemaphore)
        -> VulkanFrameTarget
    {
        unsafe VulkanFrameTarget(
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
            log.error("cannot export a \(width)x\(height) image of format \(drmFormat)")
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
                    unsafe info.usage = use.usage.rawValue
                    unsafe info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
                    unsafe info.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED
                    return unsafe createImage(handle, &info, nil, &image)
                }
            }
        }
        guard created == VK_SUCCESS, let image = unsafe image else {
            log.error("vkCreateImage for export failed: \(created.rawValue)")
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
                device: device, allowed: requirements.memoryTypeBits, placement: placement)
        else {
            log.error("no memory type for an exported image")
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
            log.error("allocating or binding exported memory failed: \(allocated.rawValue)")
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
            log.error("the exported image's modifier is outside its list")
            return nil
        }
        let aspects: [VkImageAspectFlagBits] = [
            VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT, VK_IMAGE_ASPECT_MEMORY_PLANE_1_BIT_EXT,
            VK_IMAGE_ASPECT_MEMORY_PLANE_2_BIT_EXT, VK_IMAGE_ASPECT_MEMORY_PLANE_3_BIT_EXT,
        ]
        let planes = aspects.prefix(planeCount).map { aspect -> DmaBufPlane in
            var subresource = VkImageSubresource()
            subresource.aspectMask = aspect.rawValue
            var layout = VkSubresourceLayout()
            unsafe getLayout(handle, image, &subresource, &layout)
            return DmaBufPlane(offset: layout.offset, rowPitch: layout.rowPitch)
        }

        var getFd = unsafe VkMemoryGetFdInfoKHR()
        unsafe getFd.sType = VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR
        unsafe getFd.memory = boundMemory
        unsafe getFd.handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT
        var fd: Int32 = -1
        guard unsafe getMemoryFd(handle, &getFd, &fd) == VK_SUCCESS, fd >= 0 else {
            log.error("exporting the image's memory failed")
            return nil
        }

        bound = true
        let owned = unsafe VkOwned(
            adopting: image, device: device,
            destroy: { d, img in
                unsafe destroyImage(d, img, nil)
                unsafe freeMemory(d, boundMemory, nil)
            })
        return unsafe ExportedDmaBufImage(
            image: owned, width: width, height: height, drmFormat: drmFormat,
            modifier: properties.drmFormatModifier, planes: planes, fileDescriptor: fd,
            queueFamily: device.graphicsQueueFamily)
    }

    /// A memory type among `allowed` for `placement`: device-local, or
    /// host-cached system memory, then any system memory. Falls back to the
    /// first allowed.
    private static func memoryTypeIndex(
        device: VulkanDeviceLifetime, allowed: UInt32, placement: ExportedImageMemory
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
            switch placement {
            case .deviceLocal: [{ $0 & deviceLocal != 0 }]
            case .hostCached:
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

    /// How many memory planes `modifier` lays `format` out in.
    private static func modifierPlaneCount(
        device: VulkanDeviceLifetime, format: VkFormat, modifier: UInt64
    ) -> Int? {
        guard
            let getFormatProperties = unsafe device.instance.dispatch
                .vkGetPhysicalDeviceFormatProperties2
        else { return nil }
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
        return entries.first { $0.drmFormatModifier == modifier }
            .map { Int($0.drmFormatModifierPlaneCount) }
    }
}
#endif
