// Linear transfer destination for a display on another device.
#if os(Linux)
import Glibc
import NucleusDiagnostics
package import DmaBufLayout
package import Vulkan
internal import VulkanC

/// A Vulkan image exported as a DMA-BUF in a modifier chosen from an explicit
/// list.
@safe package final class ExportedDmaBufImage: Sendable {
    private let image: VulkanDmaBuf
    /// The copy retains the image independently of the exported descriptor.
    package var owner: VkOwnedImageBox { image.owner }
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
        image: VulkanDmaBuf, width: UInt32, height: UInt32, drmFormat: UInt32
    ) {
        self.image = image
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = image.modifier
        self.planes = image.planes.map { DmaBufPlane(offset: $0.offset, rowPitch: $0.rowPitch) }
        self.fileDescriptor = image.fileDescriptor
    }

    /// Export host-cached storage for a different display device to read.
    package static func allocate(
        device: VulkanDeviceLifetime,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        modifiers: [UInt64]
    ) -> ExportedDmaBufImage? {
        let log = NucleusLogger(subsystem: "vulkan-export")
        let format = vulkanFormatForDrm(drmFormat)
        guard
            let image = VulkanDmaBuf.allocate(
                device: device, width: width, height: height, format: format,
                usage: DmaBufImageUse.copyDestination.usage.rawValue, modifiers: modifiers,
                hostCached: true,
                report: { log.error($0) })
        else { return nil }
        return ExportedDmaBufImage(
            image: image, width: width, height: height, drmFormat: drmFormat)
    }

    /// The same memory as a copy destination of `device`, which replaced the
    /// device that exported it; nil when `device` refuses it. The exporting
    /// device keeps the memory, and the display device keeps reading it.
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
