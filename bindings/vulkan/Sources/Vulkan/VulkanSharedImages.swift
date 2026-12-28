// Images and timeline semaphores that two devices on one GPU share, such as an
// application's and its window's. Each crosses as an NT handle that only the
// driver that made it can read, so both devices must report the same UUID.
#if os(Windows)
internal import VulkanC
internal import WinSDK

/// An NT handle, closed with its last reference. It never changes, so any
/// thread may drop it.
@safe package final class SharedHandle: @unchecked Sendable {
    package let raw: UnsafeMutableRawPointer

    fileprivate init(adopting raw: UnsafeMutableRawPointer) { unsafe self.raw = raw }

    deinit { _ = unsafe CloseHandle(raw) }
}

private let memoryType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_WIN32_BIT
private let semaphoreType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_OPAQUE_WIN32_BIT

/// What both devices ask of a shared image. Vulkan binds an opaque handle's
/// memory only to an image identical to the one it was made for. Views may
/// treat it as sRGB.
private func sharedImageInfo(width: UInt32, height: UInt32) -> VkImageCreateInfo {
    var info = unsafe VkImageCreateInfo()
    unsafe info.flags = VK.bits(VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT)
    unsafe info.imageType = VK_IMAGE_TYPE_2D
    unsafe info.format = VK_FORMAT_B8G8R8A8_UNORM
    unsafe info.extent = VkExtent3D(width: width, height: height, depth: 1)
    unsafe info.mipLevels = 1
    unsafe info.arrayLayers = 1
    unsafe info.samples = VK_SAMPLE_COUNT_1_BIT
    unsafe info.tiling = VK_IMAGE_TILING_OPTIMAL
    unsafe info.usage = VK.ImageUsageFlags([.colorAttachmentBit, .sampledBit]).rawValue
    unsafe info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
    unsafe info.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED
    return unsafe info
}

extension VulkanDeviceLifetime {
    /// Whether the driver shares these images and timeline semaphores between
    /// devices. The extensions alone do not promise either.
    package var sharesImages: Bool {
        guard
            let formatProperties = unsafe instance.dispatch
                .vkGetPhysicalDeviceImageFormatProperties2,
            let semaphoreProperties = unsafe instance.dispatch
                .vkGetPhysicalDeviceExternalSemaphoreProperties
        else { return false }
        let image = unsafe sharedImageInfo(width: 1, height: 1)
        var format = unsafe VkPhysicalDeviceImageFormatInfo2()
        unsafe format.format = image.format
        unsafe format.type = image.imageType
        unsafe format.tiling = image.tiling
        unsafe format.usage = image.usage
        unsafe format.flags = image.flags
        var external = unsafe VkPhysicalDeviceExternalImageFormatInfo()
        unsafe external.handleType = memoryType
        var offered = unsafe VkExternalImageFormatProperties()
        var properties = unsafe VkImageFormatProperties2()
        let queried = unsafe VK.withInput(&format, &external) { format in
            unsafe VK.withOutput(&properties, &offered) {
                unsafe formatProperties(physicalDevice, format.pointer, $0.pointer)
            }
        }
        let memoryNeeds =
            VK.bits(VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT)
            | VK.bits(VK_EXTERNAL_MEMORY_FEATURE_IMPORTABLE_BIT)
        guard queried == VK_SUCCESS,
            unsafe offered.externalMemoryProperties.externalMemoryFeatures & memoryNeeds
                == memoryNeeds
        else { return false }

        var kind = unsafe VkSemaphoreTypeCreateInfo()
        unsafe kind.semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE
        var semaphore = unsafe VkPhysicalDeviceExternalSemaphoreInfo()
        unsafe semaphore.handleType = semaphoreType
        var shared = unsafe VkExternalSemaphoreProperties()
        unsafe shared.sType = VK_STRUCTURE_TYPE_EXTERNAL_SEMAPHORE_PROPERTIES
        unsafe VK.withInput(&semaphore, &kind) {
            unsafe semaphoreProperties(physicalDevice, $0.pointer, &shared)
        }
        let semaphoreNeeds =
            VK.bits(VK_EXTERNAL_SEMAPHORE_FEATURE_EXPORTABLE_BIT)
            | VK.bits(VK_EXTERNAL_SEMAPHORE_FEATURE_IMPORTABLE_BIT)
        return unsafe shared.externalSemaphoreFeatures & semaphoreNeeds == semaphoreNeeds
    }

    // MARK: Images

    /// A new image, and the handle another device imports its memory by.
    package func makeSharedImage(width: Int, height: Int, report: (String) -> Void)
        -> (image: VkOwnedImageBox, memory: SharedHandle)?
    {
        guard let getHandle = unsafe dispatch.vkGetMemoryWin32HandleKHR else {
            report("this device shares no images")
            return nil
        }
        var export = unsafe VkExportMemoryAllocateInfo()
        unsafe export.handleTypes = VK.bits(memoryType)
        var exported: SharedHandle?
        let image = unsafe sharedImage(
            width: width, height: height, keeping: nil, report: report
        ) { allocation, dedicated, allocate in
            unsafe VK.withInput(&allocation, &export, &dedicated) { unsafe allocate($0.pointer) }
        } bound: { memory in
            var info = unsafe VkMemoryGetWin32HandleInfoKHR()
            unsafe info.sType = VK_STRUCTURE_TYPE_MEMORY_GET_WIN32_HANDLE_INFO_KHR
            unsafe info.memory = memory
            unsafe info.handleType = memoryType
            var handle: HANDLE?
            let result = unsafe getHandle(self.handle, &info, &handle)
            if result == VK_SUCCESS, let handle = unsafe handle {
                exported = unsafe SharedHandle(adopting: handle)
            }
            return result
        }
        guard let image, let exported else { return nil }
        return (image, exported)
    }

    /// The image another device made by `makeSharedImage` at this size, from
    /// its memory's handle. `owner` keeps the handle open for as long as the
    /// import lives.
    package func importSharedImage(
        _ memory: UnsafeMutableRawPointer, keptBy owner: any AnyObject & Sendable, width: Int,
        height: Int, report: (String) -> Void
    ) -> VkOwnedImageBox? {
        var source = unsafe VkImportMemoryWin32HandleInfoKHR()
        unsafe source.handleType = memoryType
        unsafe source.handle = memory
        return unsafe sharedImage(
            width: width, height: height, keeping: owner, report: report
        ) { allocation, dedicated, allocate in
            unsafe VK.withInput(&allocation, &source, &dedicated) { unsafe allocate($0.pointer) }
        } bound: { _ in
            VK_SUCCESS
        }
    }

    /// Make the image and the memory `chain` allocates for it, bind them and
    /// hand the memory to `bound`.
    private func sharedImage(
        width: Int, height: Int, keeping owner: (any AnyObject & Sendable)?,
        report: (String) -> Void,
        allocatedBy chain: (
            inout VkMemoryAllocateInfo, inout VkMemoryDedicatedAllocateInfo,
            (UnsafePointer<VkMemoryAllocateInfo>) -> VkResult
        ) -> VkResult,
        bound: (VkDeviceMemory) -> VkResult
    ) -> VkOwnedImageBox? {
        guard let extentWidth = UInt32(exactly: width), let extentHeight = UInt32(exactly: height),
            extentWidth > 0, extentHeight > 0,
            let createImage = unsafe dispatch.vkCreateImage,
            let destroyImage = unsafe dispatch.vkDestroyImage,
            let requirementsOf = unsafe dispatch.vkGetImageMemoryRequirements,
            let allocate = unsafe dispatch.vkAllocateMemory,
            let free = unsafe dispatch.vkFreeMemory,
            let bind = unsafe dispatch.vkBindImageMemory,
            let memoryProperties = unsafe instance.dispatch.vkGetPhysicalDeviceMemoryProperties
        else {
            report("this device shares no \(width)×\(height) image")
            return nil
        }
        var external = unsafe VkExternalMemoryImageCreateInfo()
        unsafe external.handleTypes = VK.bits(memoryType)
        var info = unsafe sharedImageInfo(width: extentWidth, height: extentHeight)
        var made: VkImage?
        let created = unsafe VK.withInput(&info, &external) {
            unsafe createImage(handle, $0.pointer, nil, &made)
        }
        guard created == VK_SUCCESS, let image = unsafe made else {
            report("vkCreateImage for a shared image failed: \(created.rawValue)")
            return nil
        }
        var requirements = VkMemoryRequirements()
        unsafe requirementsOf(handle, image, &requirements)
        var available = VkPhysicalDeviceMemoryProperties()
        unsafe memoryProperties(physicalDevice, &available)
        // An import must name the exporter's memory type and size. Both sides
        // ask the same driver about identical images, so both choose alike.
        let type = withUnsafeBytes(of: available.memoryTypes) { bytes in
            let types = unsafe bytes.bindMemory(to: VkMemoryType.self)
            return (0..<Int(available.memoryTypeCount)).first {
                unsafe requirements.memoryTypeBits & (1 << $0) != 0
                    && types[$0].propertyFlags & VK.bits(VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) != 0
            }
        }
        guard let type else {
            report("no device-local memory holds a shared image")
            unsafe destroyImage(handle, image, nil)
            return nil
        }
        var dedicated = unsafe VkMemoryDedicatedAllocateInfo()
        unsafe dedicated.image = image
        var allocation = unsafe VkMemoryAllocateInfo()
        unsafe allocation.allocationSize = requirements.size
        unsafe allocation.memoryTypeIndex = UInt32(type)
        var allocated: VkDeviceMemory?
        let result = unsafe chain(&allocation, &dedicated) {
            unsafe allocate(handle, $0, nil, &allocated)
        }
        guard result == VK_SUCCESS, let memory = unsafe allocated else {
            report("vkAllocateMemory for a shared image failed: \(result.rawValue)")
            unsafe destroyImage(handle, image, nil)
            return nil
        }
        var finished = unsafe bind(handle, image, memory, 0)
        if finished == VK_SUCCESS { finished = unsafe bound(memory) }
        guard finished == VK_SUCCESS else {
            report("sharing an image's memory failed: \(finished.rawValue)")
            unsafe destroyImage(handle, image, nil)
            unsafe free(handle, memory, nil)
            return nil
        }
        return unsafe VkOwnedImageBox(
            consuming: VkOwned(
                adopting: VK.Image(image), device: self,
                destroy: { device, image in
                    unsafe destroyImage(device, image.raw, nil)
                    unsafe free(device, memory, nil)
                    withExtendedLifetime(owner) {}
                }))
    }

    // MARK: Timeline semaphores

    /// A timeline semaphore at zero. A shared one can be exported.
    package func makeTimeline(shared: Bool, report: (String) -> Void) -> VkOwned<VK.Semaphore>? {
        guard let create = unsafe dispatch.vkCreateSemaphore,
            let destroy = unsafe dispatch.vkDestroySemaphore
        else {
            report("this device makes no semaphores")
            return nil
        }
        var kind = unsafe VkSemaphoreTypeCreateInfo()
        unsafe kind.semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE
        var export = unsafe VkExportSemaphoreCreateInfo()
        unsafe export.handleTypes = VK.bits(semaphoreType)
        var info = unsafe VkSemaphoreCreateInfo()
        var made: VkSemaphore?
        let created =
            if shared {
                unsafe VK.withInput(&info, &kind, &export) {
                    unsafe create(handle, $0.pointer, nil, &made)
                }
            } else {
                unsafe VK.withInput(&info, &kind) {
                    unsafe create(handle, $0.pointer, nil, &made)
                }
            }
        guard created == VK_SUCCESS, let semaphore = unsafe made else {
            report("vkCreateSemaphore for a timeline failed: \(created.rawValue)")
            return nil
        }
        return unsafe VkOwned(
            adopting: VK.Semaphore(semaphore), device: self,
            destroy: { unsafe destroy($0, $1.raw, nil) })
    }

    /// The handle another device imports `timeline` by, which was made shared.
    package func shareTimeline(
        _ timeline: borrowing VkOwned<VK.Semaphore>, report: (String) -> Void
    ) -> SharedHandle? {
        guard let getHandle = unsafe dispatch.vkGetSemaphoreWin32HandleKHR else {
            report("this device shares no semaphores")
            return nil
        }
        var info = unsafe VkSemaphoreGetWin32HandleInfoKHR()
        unsafe info.sType = VK_STRUCTURE_TYPE_SEMAPHORE_GET_WIN32_HANDLE_INFO_KHR
        unsafe info.semaphore = timeline.handle.raw
        unsafe info.handleType = semaphoreType
        var exported: HANDLE?
        let result = unsafe getHandle(handle, &info, &exported)
        guard result == VK_SUCCESS, let exported = unsafe exported else {
            report("vkGetSemaphoreWin32Handle failed: \(result.rawValue)")
            return nil
        }
        return unsafe SharedHandle(adopting: exported)
    }

    /// The timeline another device shares, by its handle, which the caller
    /// keeps.
    package func importTimeline(_ source: UnsafeMutableRawPointer, report: (String) -> Void)
        -> VkOwned<VK.Semaphore>?
    {
        guard let importHandle = unsafe dispatch.vkImportSemaphoreWin32HandleKHR else {
            report("this device imports no semaphores")
            return nil
        }
        guard let timeline = makeTimeline(shared: false, report: report) else { return nil }
        var info = unsafe VkImportSemaphoreWin32HandleInfoKHR()
        unsafe info.sType = VK_STRUCTURE_TYPE_IMPORT_SEMAPHORE_WIN32_HANDLE_INFO_KHR
        unsafe info.semaphore = timeline.handle.raw
        unsafe info.handleType = semaphoreType
        unsafe info.handle = source
        let imported = unsafe importHandle(handle, &info)
        guard imported == VK_SUCCESS else {
            report("vkImportSemaphoreWin32Handle failed: \(imported.rawValue)")
            return nil
        }
        return timeline
    }
}
#endif
