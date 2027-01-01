// Android's hardware buffers as Vulkan images. An application's device draws
// to one, and the window's renderer samples it.
#if os(Android)
internal import HardwareBufferC
package import VulkanC

/// A reference to an RGBA8 `AHardwareBuffer`. Its reference count is atomic,
/// and only the GPU touches the contents.
@safe package final class HardwareBuffer: @unchecked Sendable {
    package let raw: UnsafeMutableRawPointer
    package let width: Int
    package let height: Int

    /// Allocate a buffer the GPU draws to and samples.
    package init?(width: Int, height: Int) {
        guard let raw = unsafe bitmeadow_hardware_buffer_allocate(UInt32(width), UInt32(height))
        else { return nil }
        unsafe self.raw = raw
        self.width = width
        self.height = height
    }

    /// Take a reference to a buffer the caller holds.
    package init(acquiring raw: UnsafeMutableRawPointer, width: Int, height: Int) {
        unsafe bitmeadow_hardware_buffer_acquire(raw)
        unsafe self.raw = raw
        self.width = width
        self.height = height
    }

    deinit { unsafe bitmeadow_hardware_buffer_release(raw) }
}

extension VulkanDeviceLifetime {
    /// The buffer as an `R8G8B8A8_UNORM` image, which keeps its memory. With
    /// `.mutableFormatBit` a view may treat it as sRGB.
    package func importHardwareBuffer(
        _ buffer: HardwareBuffer, usage: VkImageUsageFlags, flags: VkImageCreateFlags = 0,
        report: (String) -> Void
    ) -> VkOwnedImageBox? {
        guard let createImage = unsafe dispatch.vkCreateImage,
            let destroyImage = unsafe dispatch.vkDestroyImage,
            let propertiesOf = unsafe dispatch.vkGetAndroidHardwareBufferPropertiesANDROID,
            let allocate = unsafe dispatch.vkAllocateMemory,
            let free = unsafe dispatch.vkFreeMemory,
            let bind = unsafe dispatch.vkBindImageMemory
        else {
            report("this device imports no hardware buffers")
            return nil
        }
        let native = unsafe OpaquePointer(buffer.raw)
        var offered = unsafe VkAndroidHardwareBufferPropertiesANDROID()
        unsafe offered.sType = VK_STRUCTURE_TYPE_ANDROID_HARDWARE_BUFFER_PROPERTIES_ANDROID
        let queried = unsafe propertiesOf(handle, native, &offered)
        guard queried == VK_SUCCESS, unsafe offered.memoryTypeBits != 0 else {
            report("vkGetAndroidHardwareBufferProperties failed: \(queried.rawValue)")
            return nil
        }

        var external = unsafe VkExternalMemoryImageCreateInfo()
        unsafe external.handleTypes =
            VK_EXTERNAL_MEMORY_HANDLE_TYPE_ANDROID_HARDWARE_BUFFER_BIT_ANDROID.rawValue
        var info = unsafe VkImageCreateInfo()
        unsafe info.flags = flags
        unsafe info.imageType = VK_IMAGE_TYPE_2D
        unsafe info.format = VK_FORMAT_R8G8B8A8_UNORM
        unsafe info.extent = VkExtent3D(
            width: UInt32(buffer.width), height: UInt32(buffer.height), depth: 1)
        unsafe info.mipLevels = 1
        unsafe info.arrayLayers = 1
        unsafe info.samples = VK_SAMPLE_COUNT_1_BIT
        unsafe info.tiling = VK_IMAGE_TILING_OPTIMAL
        unsafe info.usage = usage
        unsafe info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
        unsafe info.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED
        var made: VkImage?
        let created = unsafe VK.withInput(&info, &external) {
            unsafe createImage(handle, $0.pointer, nil, &made)
        }
        guard created == VK_SUCCESS, let image = unsafe made else {
            report("vkCreateImage for a hardware buffer failed: \(created.rawValue)")
            return nil
        }
        var dedicated = unsafe VkMemoryDedicatedAllocateInfo()
        unsafe dedicated.image = image
        var source = unsafe VkImportAndroidHardwareBufferInfoANDROID()
        unsafe source.buffer = native
        var allocation = unsafe VkMemoryAllocateInfo()
        unsafe allocation.allocationSize = offered.allocationSize
        unsafe allocation.memoryTypeIndex = UInt32(offered.memoryTypeBits.trailingZeroBitCount)
        var allocated: VkDeviceMemory?
        let imported = unsafe VK.withInput(&allocation, &source, &dedicated) {
            unsafe allocate(handle, $0.pointer, nil, &allocated)
        }
        guard imported == VK_SUCCESS, let memory = unsafe allocated else {
            report("vkAllocateMemory for a hardware buffer failed: \(imported.rawValue)")
            unsafe destroyImage(handle, image, nil)
            return nil
        }
        let bound = unsafe bind(handle, image, memory, 0)
        guard bound == VK_SUCCESS else {
            report("vkBindImageMemory for a hardware buffer failed: \(bound.rawValue)")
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
                }))
    }
}
#endif
