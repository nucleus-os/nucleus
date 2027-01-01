import RendererVulkan
import Testing
import VulkanC
import WinSDK

/// The file that a window's composer keeps its pipelines in between launches.
@Suite struct ComposerPipelineTests {
    @Test func aLaterLaunchReadsWhatAComposerStored() throws {
        var units = [UInt16](repeating: 0, count: Int(MAX_PATH) + 1)
        let count = unsafe GetTempPathW(DWORD(units.count), &units)
        try #require(count > 0 && Int(count) < units.count)
        let cache = VulkanPipelineCache(
            directory: String(decoding: units[..<Int(count)], as: UTF16.self)
                + "bitmeadow-composition-\(GetCurrentProcessId())")

        let driver = [UInt8](1...16)
        let device = Self.device(driver: driver)
        #expect(cache.composerPipelines(for: device) == [])

        let header =
            [UInt8]([32, 0, 0, 0, 1, 0, 0, 0, 0xde, 0x10, 0, 0, 0x84, 0x26, 0, 0]) + driver
        // The second is shorter: nothing of the first may stay behind it.
        for pipelines in [header + Array(repeating: 7, count: 100_000), header + [8]] {
            cache.storeComposerPipelines(pipelines, for: device)
            #expect(cache.composerPipelines(for: device) == pipelines)
        }
        #expect(cache.composerPipelines(for: Self.device(driver: [UInt8](101...116))) == [])
    }

    private static func device(driver: [UInt8]) -> VulkanDeviceIdentity {
        var properties = VkPhysicalDeviceProperties()
        properties.vendorID = 0x10de
        properties.deviceID = 0x2684
        withUnsafeMutableBytes(of: &properties.pipelineCacheUUID) { bytes in
            for (index, byte) in driver.enumerated() { unsafe bytes[index] = byte }
        }
        return unsafe VulkanDeviceIdentity(
            properties: properties, driver: VkPhysicalDeviceDriverProperties())
    }
}
