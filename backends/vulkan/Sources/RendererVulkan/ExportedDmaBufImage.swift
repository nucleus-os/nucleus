// Linear transfer destination for a display on another device.
#if os(Linux)
import Glibc
import BitmeadowDiagnostics
package import DmaBufLayout
package import Vulkan
internal import VulkanC

/// Host memory a Vulkan device exported as a DMA-BUF image, in a modifier
/// chosen from an explicit list, for a display on another device to read.
/// It belongs to no Vulkan device: the DMA-BUF keeps the memory, and each
/// device that copies into it does so through an image of its own. Memory a
/// lost device allocated stays, and the device that replaces it imports it.
@safe package final class ExportedDmaBufImage: Sendable {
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

    private init(
        fileDescriptor: Int32, width: UInt32, height: UInt32, drmFormat: UInt32,
        modifier: UInt64, planes: [DmaBufPlane]
    ) {
        self.fileDescriptor = fileDescriptor
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
    }

    deinit { close(fileDescriptor) }

    /// Export host-cached storage for a different display device to read,
    /// with `device`'s image of it, which `device` copies frames into.
    package static func allocate(
        device: VulkanDeviceLifetime,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        modifiers: [UInt64]
    ) -> (exported: ExportedDmaBufImage, image: VkOwnedImageBox)? {
        let log = BitmeadowLogger(subsystem: "vulkan-export")
        let format = vulkanFormatForDrm(drmFormat)
        guard
            let allocated = VulkanDmaBuf.allocate(
                device: device, width: width, height: height, format: format,
                usage: DmaBufImageUse.copyDestination.usage.rawValue, modifiers: modifiers,
                hostCached: true,
                report: { log.error($0) })
        else { return nil }
        // The allocation closes its own descriptor.
        let descriptor = fcntl(allocated.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard descriptor >= 0 else { return nil }
        let exported = ExportedDmaBufImage(
            fileDescriptor: descriptor, width: width, height: height, drmFormat: drmFormat,
            modifier: allocated.modifier,
            planes: allocated.planes.map { DmaBufPlane(offset: $0.offset, rowPitch: $0.rowPitch) })
        return (exported, allocated.owner)
    }

    /// The same memory as a copy destination of `device`, which replaced the
    /// device that allocated it; nil when `device` refuses it. The display
    /// device keeps reading it.
    package func imported(into device: VulkanDeviceLifetime) -> VkOwnedImageBox? {
        let descriptor = dup(fileDescriptor)
        guard descriptor >= 0 else { return nil }
        // The importer closes the descriptor on every path.
        guard
            let image = importDmaBufImage(
                device: device,
                descriptor: DmaBufImageDescriptor(
                    fd: descriptor, width: width, height: height, drmFormat: drmFormat,
                    modifier: modifier, planes: planes, use: .copyDestination))
        else { return nil }
        return VkOwnedImageBox(consuming: image)
    }
}
#endif
