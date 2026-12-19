// The exportable semaphore a frame's submission signals when its rendering
// completes, read out as a sync_file: the fence KMS waits on before scanning
// out a composited frame, and the acquire fence a Wayland client attaches to
// the buffer it commits.

#if os(Linux)
import Glibc
package import Vulkan
internal import VulkanC

/// A binary semaphore exportable as a sync_file. A frame target carries it as
/// its signal semaphore; after the submission, ``exportSyncFile()`` takes the
/// fence of that signal. It retains its device, and must outlive the
/// submission that signals it.
@safe package final class RenderCompletionSemaphore {
    package let semaphore: VkBorrowed<VK.Semaphore>
    private let destroy: PFN_vkDestroySemaphore
    private let getFd: PFN_vkGetSemaphoreFdKHR
    private let device: VulkanDeviceLifetime

    package init?(device: VulkanDeviceLifetime) {
        guard let destroy = unsafe device.dispatch.vkDestroySemaphore,
            let getFd = unsafe device.dispatch.vkGetSemaphoreFdKHR,
            let create = unsafe device.dispatch.vkCreateSemaphore
        else { return nil }
        var export = unsafe VkExportSemaphoreCreateInfo()
        unsafe export.handleTypes = VkExternalSemaphoreHandleTypeFlags(
            VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT.rawValue)
        var info = unsafe VkSemaphoreCreateInfo()
        var created: VkSemaphore? = nil
        let result = unsafe VK.withInput(&info, &export) {
            unsafe create(device.handle, $0.pointer, nil, &created)
        }
        guard result == VK_SUCCESS, let created = unsafe created else { return nil }
        self.device = device
        unsafe self.destroy = destroy
        unsafe self.getFd = getFd
        unsafe self.semaphore = VkBorrowed(VK.Semaphore(created), device: device)
    }

    /// The sync_file of the pending signal, which the caller owns. Exporting
    /// it consumes the signal, so it succeeds once per submission.
    package func exportSyncFile() -> Int32? {
        var info = unsafe VkSemaphoreGetFdInfoKHR()
        unsafe info.sType = VK_STRUCTURE_TYPE_SEMAPHORE_GET_FD_INFO_KHR
        unsafe info.semaphore = semaphore.handle.raw
        unsafe info.handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT
        var fd: Int32 = -1
        guard unsafe getFd(device.handle, &info, &fd) == VK_SUCCESS, fd >= 0 else {
            return nil
        }
        return fd
    }

    deinit {
        unsafe destroy(device.handle, semaphore.handle.raw, nil)
    }
}
#endif
