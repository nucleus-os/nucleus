#if os(Linux) || os(Android)
import NucleusSkiaGraphiteBridge
import Vulkan
import VulkanC

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#endif

/// Owns one imported client acquire semaphore. The sync fd is consumed on
/// every initializer path and the Vulkan semaphore is destroyed exactly once.
/// The render actor serializes use; the semaphore retains the device it was
/// created on, which outlives it.
@safe final class ClientAcquireSemaphore {
    private let owned: VkOwned<VkSemaphore>
    var semaphore: VkSemaphore { unsafe owned.handle }

    init?(device: VulkanDeviceLifetime, consumingSyncFd fd: Int32) {
        guard fd >= 0, let importFd = unsafe device.dispatch.vkImportSemaphoreFdKHR,
            let created = unsafe device.createSemaphore()
        else {
            if fd >= 0 { close(fd) }
            return nil
        }
        var importInfo = unsafe VkImportSemaphoreFdInfoKHR()
        unsafe importInfo.sType = VK_STRUCTURE_TYPE_IMPORT_SEMAPHORE_FD_INFO_KHR
        unsafe importInfo.semaphore = created.handle
        unsafe importInfo.flags = VK_SEMAPHORE_IMPORT_TEMPORARY_BIT.rawValue
        unsafe importInfo.handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT
        unsafe importInfo.fd = fd
        guard unsafe importFd(device.handle, &importInfo) == VK_SUCCESS else {
            close(fd)
            return nil
        }
        unsafe owned = created
    }
}
#endif
