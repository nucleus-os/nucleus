// Hardware buffers and sync files as a window on Vulkan takes them.
#if os(Android)
import Android
import NucleusDiagnostics
package import Vulkan
import VulkanC

extension VulkanRenderGPU {
    /// The identifier of the GPU this device draws on, for an application to
    /// open. Nil when the device cannot show hardware buffers.
    package var lentImageDeviceUUID: [UInt8]? {
        guard showsLentImages,
            let getProperties = unsafe device.instance.dispatch.vkGetPhysicalDeviceProperties2
        else { return nil }
        var identity = unsafe VkPhysicalDeviceIDProperties()
        var properties = unsafe VkPhysicalDeviceProperties2()
        unsafe VK.withOutput(&properties, &identity) {
            unsafe getProperties(device.physicalDevice, $0.pointer)
        }
        return withUnsafeBytes(of: unsafe identity.deviceUUID) { unsafe Array($0) }
    }
}

extension VulkanClientImage {
    /// `buffer`, once the sync file `ready` signals. The caller keeps the
    /// file open until `giveBack`.
    package init(
        buffer: HardwareBuffer, ready: Int32?, giveBack: @escaping () -> Void
    ) {
        unsafe self.init(
            width: buffer.width, height: buffer.height, format: VK_FORMAT_R8G8B8A8_UNORM,
            identity: UInt(bitPattern: buffer.raw),
            makeImage: { device in
                device.importHardwareBuffer(
                    buffer, usage: VK_IMAGE_USAGE_SAMPLED_BIT.rawValue,
                    report: { NucleusLogger(subsystem: "hardware-buffer").error($0) })
            },
            makeAcquire: { VulkanLentAcquire(device: $0, syncFile: ready) },
            giveBack: giveBack)
    }
}

extension VulkanLentAcquire {
    /// A semaphore a duplicate of `syncFile` signals. Without a file the
    /// drawing has already completed, which Vulkan spells -1.
    fileprivate convenience init?(device: VulkanDeviceLifetime, syncFile: Int32?) {
        guard let importFd = unsafe device.dispatch.vkImportSemaphoreFdKHR,
            let semaphore = device.createSemaphore()
        else { return nil }
        let file = syncFile.map { fcntl($0, F_DUPFD_CLOEXEC, 0) } ?? -1
        guard syncFile == nil || file >= 0 else { return nil }
        var info = unsafe VkImportSemaphoreFdInfoKHR()
        unsafe info.sType = VK_STRUCTURE_TYPE_IMPORT_SEMAPHORE_FD_INFO_KHR
        unsafe info.semaphore = semaphore.handle.raw
        unsafe info.flags = VK_SEMAPHORE_IMPORT_TEMPORARY_BIT.rawValue
        unsafe info.handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT
        unsafe info.fd = file
        guard unsafe importFd(device.handle, &info) == VK_SUCCESS else {
            if file >= 0 { close(file) }
            return nil
        }
        self.init(consuming: semaphore)
    }
}
#endif
