#if os(Linux) || os(Android)
import Vulkan
package import VulkanC

/// The selected GPU and the driver behind it: qualification evidence that a
/// session reports. Nucleus never branches on any of it.
package struct VulkanDeviceIdentity: Sendable, Equatable, CustomStringConvertible {
    package var deviceName: String
    package var vendorID: UInt32
    package var deviceID: UInt32
    /// `VkDriverId`'s raw value.
    package var driverID: UInt32
    package var driverName: String
    /// The driver's own version text, such as NVIDIA's release number or Mesa's
    /// version, which `driverVersion`'s vendor-specific encoding would need a
    /// vendor branch to decode.
    package var driverInfo: String
    package var driverVersion: UInt32
    package var conformanceVersion: String
    package var apiVersion: String
    /// The sixteen bytes the driver writes into every pipeline cache it
    /// makes; it loads nothing from a cache that carries others.
    package var pipelineCacheUUID: [UInt8]

    /// The identity a device reports through its properties and driver properties.
    package init(
        properties: VkPhysicalDeviceProperties,
        driver: VkPhysicalDeviceDriverProperties
    ) {
        var properties = properties
        var driver = unsafe driver
        deviceName = unsafe fixedString(&properties.deviceName)
        vendorID = properties.vendorID
        deviceID = properties.deviceID
        driverID = unsafe driver.driverID.rawValue
        driverName = unsafe fixedString(&driver.driverName)
        driverInfo = unsafe fixedString(&driver.driverInfo)
        driverVersion = properties.driverVersion
        let conformance = unsafe driver.conformanceVersion
        conformanceVersion =
            "\(conformance.major).\(conformance.minor).\(conformance.subminor)."
            + "\(conformance.patch)"
        let api = VkVersion(raw: properties.apiVersion)
        apiVersion = "\(api.major).\(api.minor).\(api.patch)"
        pipelineCacheUUID = withUnsafeBytes(of: properties.pipelineCacheUUID) {
            unsafe Array($0)
        }
    }

    package var description: String {
        "\(deviceName) [\(hex(vendorID)):\(hex(deviceID))] driver \(driverName) "
            + "\(driverInfo) (version \(hex(driverVersion)), id \(driverID)) "
            + "Vulkan \(apiVersion) conformance \(conformanceVersion)"
    }

    /// Query `physicalDevice`'s identity through the core Vulkan 1.2 driver
    /// properties, well below the required API floor.
    @unsafe static func query(
        physicalDevice: VkPhysicalDevice,
        dispatch: VK.InstanceDispatch
    ) -> VulkanDeviceIdentity? {
        guard let getProperties2 = unsafe dispatch.vkGetPhysicalDeviceProperties2 else {
            return nil
        }
        var driver = unsafe VkPhysicalDeviceDriverProperties()
        unsafe driver.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES
        var properties = unsafe VkPhysicalDeviceProperties2()
        unsafe properties.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2
        return withUnsafeMutablePointer(to: &driver) { driverPointer in
            unsafe properties.pNext = UnsafeMutableRawPointer(driverPointer)
            unsafe getProperties2(physicalDevice, &properties)
            unsafe properties.pNext = nil
            return unsafe VulkanDeviceIdentity(
                properties: properties.properties, driver: driverPointer.pointee)
        }
    }
}

private func hex(_ value: UInt32) -> String {
    String(value, radix: 16)
}

/// The text of a fixed-size, NUL-terminated C character array.
@unsafe private func fixedString<Storage>(_ storage: inout Storage) -> String {
    withUnsafeBytes(of: &storage) { bytes in
        let end = unsafe bytes.firstIndex(of: 0) ?? bytes.endIndex
        return unsafe String(decoding: bytes[..<end], as: UTF8.self)
    }
}
#endif
