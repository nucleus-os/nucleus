// Direct3D 12 textures and fences as Vulkan images and timeline semaphores.
#if os(Windows)
import NucleusDiagnostics
package import Vulkan
import VulkanC
import WinSDK

/// An imported Direct3D 12 fence, whose values are the timeline's.
@safe package final class VulkanTimeline {
    private let owned: VkOwned<VK.Semaphore>
    package var device: VulkanDeviceLifetime { owned.device }
    var semaphore: VK.Semaphore { owned.handle }

    init(consuming semaphore: consuming VkOwned<VK.Semaphore>) { owned = semaphore }
}

private func logImportFailure(_ stage: String, _ result: VkResult? = nil) {
    NucleusLogger(subsystem: "d3d12-import").error(
        "failed stage=\(stage)" + (result.map { " result=\($0.rawValue)" } ?? ""))
}

extension VulkanRenderGPU {
    /// The adapter this device draws on, by the identifier Direct3D 12 knows
    /// it by. Nil when the device cannot show Direct3D 12 textures.
    package var lentImageAdapter: UInt64? {
        guard showsLentImages,
            let getProperties = unsafe device.instance.dispatch.vkGetPhysicalDeviceProperties2
        else { return nil }
        var identity = unsafe VkPhysicalDeviceIDProperties()
        var properties = unsafe VkPhysicalDeviceProperties2()
        unsafe VK.withOutput(&properties, &identity) {
            unsafe getProperties(device.physicalDevice, $0.pointer)
        }
        guard unsafe identity.deviceLUIDValid != 0 else { return nil }
        return unsafe withUnsafeBytes(of: identity.deviceLUID) {
            unsafe $0.loadUnaligned(as: UInt64.self)
        }
    }
}

extension VulkanDeviceLifetime {
    /// The BGRA8 texture behind an NT handle, which the caller keeps. The
    /// image keeps the texture's memory.
    package func importD3D12Texture(
        _ texture: UnsafeMutableRawPointer, width: Int, height: Int
    ) -> VkOwnedImageBox? {
        guard let createImage = unsafe dispatch.vkCreateImage,
            let destroyImage = unsafe dispatch.vkDestroyImage,
            let requirementsOf = unsafe dispatch.vkGetImageMemoryRequirements,
            let propertiesOf = unsafe dispatch.vkGetMemoryWin32HandlePropertiesKHR,
            let allocate = unsafe dispatch.vkAllocateMemory,
            let free = unsafe dispatch.vkFreeMemory,
            let bind = unsafe dispatch.vkBindImageMemory
        else { return nil }
        let type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_D3D12_RESOURCE_BIT

        var external = unsafe VkExternalMemoryImageCreateInfo()
        unsafe external.handleTypes = VK.ExternalMemoryHandleTypeFlags.d3d12ResourceBit.rawValue
        var info = unsafe VkImageCreateInfo()
        unsafe info.imageType = VK_IMAGE_TYPE_2D
        unsafe info.format = VK_FORMAT_B8G8R8A8_UNORM
        unsafe info.extent = VkExtent3D(width: UInt32(width), height: UInt32(height), depth: 1)
        unsafe info.mipLevels = 1
        unsafe info.arrayLayers = 1
        unsafe info.samples = VK_SAMPLE_COUNT_1_BIT
        unsafe info.tiling = VK_IMAGE_TILING_OPTIMAL
        // The texture's own uses, which its layout in memory follows.
        unsafe info.usage = VK.ImageUsageFlags([.sampledBit, .colorAttachmentBit]).rawValue
        unsafe info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
        unsafe info.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED
        var made: VkImage?
        let created = unsafe VK.withInput(&info, &external) {
            unsafe createImage(handle, $0.pointer, nil, &made)
        }
        guard created == VK_SUCCESS, let image = unsafe made else {
            logImportFailure("vkCreateImage", created)
            return nil
        }
        var requirements = VkMemoryRequirements()
        unsafe requirementsOf(handle, image, &requirements)
        var offered = unsafe VkMemoryWin32HandlePropertiesKHR()
        unsafe offered.sType = VK_STRUCTURE_TYPE_MEMORY_WIN32_HANDLE_PROPERTIES_KHR
        var types = requirements.memoryTypeBits
        // Some drivers answer nothing for a Direct3D 12 handle.
        if unsafe propertiesOf(handle, type, texture, &offered) == VK_SUCCESS,
            unsafe offered.memoryTypeBits & types != 0
        {
            types &= unsafe offered.memoryTypeBits
        }
        var dedicated = unsafe VkMemoryDedicatedAllocateInfo()
        unsafe dedicated.image = image
        var source = unsafe VkImportMemoryWin32HandleInfoKHR()
        unsafe source.handleType = type
        unsafe source.handle = texture
        var allocation = unsafe VkMemoryAllocateInfo()
        unsafe allocation.allocationSize = requirements.size
        unsafe allocation.memoryTypeIndex = UInt32(types.trailingZeroBitCount)
        var allocated: VkDeviceMemory?
        let imported = unsafe VK.withInput(&allocation, &source, &dedicated) {
            unsafe allocate(handle, $0.pointer, nil, &allocated)
        }
        guard types != 0, imported == VK_SUCCESS, let memory = unsafe allocated else {
            logImportFailure("vkAllocateMemory", imported)
            unsafe destroyImage(handle, image, nil)
            return nil
        }
        let bound = unsafe bind(handle, image, memory, 0)
        guard bound == VK_SUCCESS else {
            logImportFailure("vkBindImageMemory", bound)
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

    /// The fence behind an NT handle, which the caller keeps.
    package func importD3D12Fence(_ fence: UnsafeMutableRawPointer) -> VulkanTimeline? {
        guard let create = unsafe dispatch.vkCreateSemaphore,
            let destroy = unsafe dispatch.vkDestroySemaphore,
            let importHandle = unsafe dispatch.vkImportSemaphoreWin32HandleKHR
        else { return nil }
        var kind = unsafe VkSemaphoreTypeCreateInfo()
        unsafe kind.semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE
        var info = unsafe VkSemaphoreCreateInfo()
        var made: VkSemaphore?
        let created = unsafe VK.withInput(&info, &kind) {
            unsafe create(handle, $0.pointer, nil, &made)
        }
        guard created == VK_SUCCESS, let semaphore = unsafe made else {
            logImportFailure("vkCreateSemaphore", created)
            return nil
        }
        let owned = unsafe VkOwned(
            adopting: VK.Semaphore(semaphore), device: self,
            destroy: { unsafe destroy($0, $1.raw, nil) })
        var source = unsafe VkImportSemaphoreWin32HandleInfoKHR()
        unsafe source.sType = VK_STRUCTURE_TYPE_IMPORT_SEMAPHORE_WIN32_HANDLE_INFO_KHR
        unsafe source.semaphore = semaphore
        unsafe source.handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_D3D12_FENCE_BIT
        unsafe source.handle = fence
        let imported = unsafe importHandle(handle, &source)
        guard imported == VK_SUCCESS else {
            logImportFailure("vkImportSemaphoreWin32Handle", imported)
            return nil
        }
        return VulkanTimeline(consuming: owned)
    }

    /// Queue the signal of a new binary semaphore for when `timeline` reaches
    /// `value`. The render thread owns the queue.
    package func signalAfter(_ timeline: VulkanTimeline, reaches value: UInt64)
        -> VulkanLentAcquire?
    {
        guard let submit = unsafe dispatch.vkQueueSubmit2, let signal = createSemaphore() else {
            return nil
        }
        var wait = unsafe VkSemaphoreSubmitInfo()
        unsafe wait.sType = VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO
        unsafe wait.semaphore = timeline.semaphore.raw
        unsafe wait.value = value
        unsafe wait.stageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
        var done = unsafe VkSemaphoreSubmitInfo()
        unsafe done.sType = VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO
        unsafe done.semaphore = signal.handle.raw
        unsafe done.stageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
        let result = withUnsafePointer(to: &wait) { wait in
            withUnsafePointer(to: &done) { done in
                var info = unsafe VkSubmitInfo2()
                unsafe info.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO_2
                unsafe info.waitSemaphoreInfoCount = 1
                unsafe info.pWaitSemaphoreInfos = wait
                unsafe info.signalSemaphoreInfoCount = 1
                unsafe info.pSignalSemaphoreInfos = done
                return unsafe submit(graphicsQueue.raw, 1, &info, nil)
            }
        }
        guard result == VK_SUCCESS else {
            logImportFailure("vkQueueSubmit2", result)
            if result == VK_ERROR_DEVICE_LOST { markLost() }
            return nil
        }
        return VulkanLentAcquire(consuming: signal)
    }
}
#endif
