// The exportable semaphore a frame's submission signals when its rendering
// completes, read out as a sync_file: the fence KMS waits on before scanning
// out a composited frame, and the acquire fence a Wayland client attaches to
// the buffer it commits.

#if os(Linux)
import Glibc
package import Vulkan
package import VulkanC

/// A binary semaphore exportable as a sync_file. A frame target carries it as
/// its signal semaphore; after the submission, ``exportSyncFile()`` takes the
/// fence of that signal. It retains its device, and must outlive the
/// submission that signals it.
@safe package final class RenderCompletionSemaphore {
    package let semaphore: VkSemaphore
    private let device: VulkanDeviceLifetime

    package init?(device: VulkanDeviceLifetime) {
        guard let create = unsafe device.dispatch.vkCreateSemaphore else { return nil }
        var export = unsafe VkExportSemaphoreCreateInfo()
        unsafe export.sType = VK_STRUCTURE_TYPE_EXPORT_SEMAPHORE_CREATE_INFO
        unsafe export.handleTypes = VkExternalSemaphoreHandleTypeFlags(
            VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT.rawValue)
        var info = unsafe VkSemaphoreCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO
        var created: VkSemaphore? = nil
        let result = withUnsafePointer(to: &export) { exportPointer in
            unsafe info.pNext = UnsafeRawPointer(exportPointer)
            return unsafe create(device.handle, &info, nil, &created)
        }
        guard result == VK_SUCCESS, let created = unsafe created else { return nil }
        self.device = device
        unsafe self.semaphore = created
    }

    /// The sync_file of the pending signal, which the caller owns. Exporting
    /// it consumes the signal, so it succeeds once per submission.
    package func exportSyncFile() -> Int32? {
        guard let getFd = unsafe device.dispatch.vkGetSemaphoreFdKHR else { return nil }
        var info = unsafe VkSemaphoreGetFdInfoKHR()
        unsafe info.sType = VK_STRUCTURE_TYPE_SEMAPHORE_GET_FD_INFO_KHR
        unsafe info.semaphore = semaphore
        unsafe info.handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT
        var fd: Int32 = -1
        guard unsafe getFd(device.handle, &info, &fd) == VK_SUCCESS, fd >= 0 else {
            return nil
        }
        return fd
    }

    deinit {
        unsafe device.dispatch.vkDestroySemaphore?(device.handle, semaphore, nil)
    }
}
#endif
