import Testing
import Vulkan
import VulkanC

@testable import NucleusRendererVulkan

/// Writes `text` into a fixed-size C character array, NUL-terminated.
private func store<Storage>(_ text: String, in storage: inout Storage) {
    withUnsafeMutableBytes(of: &storage) { bytes in
        let utf8 = Array(text.utf8)
        precondition(utf8.count < bytes.count)
        for (index, byte) in utf8.enumerated() { unsafe bytes[index] = byte }
        unsafe bytes[utf8.count] = 0
    }
}

@Suite struct VulkanDeviceIdentityTests {
    @Test func identityRecordsTheDeviceAndItsDriverWithoutDecodingVendorVersions() {
        var properties = VkPhysicalDeviceProperties()
        properties.apiVersion = VkVersion(major: 1, minor: 4, patch: 321).raw
        properties.driverVersion = 0x9b12_4100
        properties.vendorID = 0x10de
        properties.deviceID = 0x2782
        store("NVIDIA GeForce RTX 4070 Ti", in: &properties.deviceName)
        var driver = unsafe VkPhysicalDeviceDriverProperties()
        unsafe driver.driverID = VK_DRIVER_ID_NVIDIA_PROPRIETARY
        unsafe store("NVIDIA", in: &driver.driverName)
        unsafe store("620.73.04", in: &driver.driverInfo)
        unsafe driver.conformanceVersion = VkConformanceVersion(
            major: 1, minor: 4, subminor: 1, patch: 2)

        let identity = unsafe VulkanDeviceIdentity(properties: properties, driver: driver)

        #expect(identity.deviceName == "NVIDIA GeForce RTX 4070 Ti")
        #expect(identity.vendorID == 0x10de)
        #expect(identity.deviceID == 0x2782)
        #expect(identity.driverID == VK_DRIVER_ID_NVIDIA_PROPRIETARY.rawValue)
        #expect(identity.driverName == "NVIDIA")
        #expect(identity.driverInfo == "620.73.04")
        #expect(identity.driverVersion == 0x9b12_4100)
        #expect(identity.conformanceVersion == "1.4.1.2")
        #expect(identity.apiVersion == "1.4.321")
        #expect(
            String(describing: identity)
                == "NVIDIA GeForce RTX 4070 Ti [10de:2782] driver NVIDIA 620.73.04 "
                + "(version 9b124100, id \(VK_DRIVER_ID_NVIDIA_PROPRIETARY.rawValue)) "
                + "Vulkan 1.4.321 conformance 1.4.1.2")
    }

    @Test func aFullLengthNameWithoutATerminatorKeepsEveryByte() {
        var properties = VkPhysicalDeviceProperties()
        withUnsafeMutableBytes(of: &properties.deviceName) { bytes in
            for index in bytes.indices { unsafe bytes[index] = UInt8(ascii: "x") }
        }
        let identity = unsafe VulkanDeviceIdentity(
            properties: properties, driver: VkPhysicalDeviceDriverProperties())
        #expect(identity.deviceName.count == Int(VK_MAX_PHYSICAL_DEVICE_NAME_SIZE))
    }
}
