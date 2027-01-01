import Testing
import Vulkan
import VulkanC

@testable import RendererVulkan

#if canImport(Glibc)
import Glibc
#endif

/// Which stored cache a new context starts from.
@Suite struct VulkanPipelineCacheTests {
    private static let driver: [UInt8] = Array(1...16)
    private static let laterDriver: [UInt8] = Array(101...116)

    /// A device identity for vendor `0x10de`, device `0x2684`, whose driver
    /// writes `driver` into its caches.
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

    /// An empty cache directory.
    private static func directory() throws -> VulkanPipelineCache {
        var template = Array("/tmp/bitmeadow-pipeline-source-XXXXXX".utf8CString)
        let made = template.withUnsafeMutableBufferPointer { buffer in
            unsafe buffer.baseAddress.flatMap { unsafe mkdtemp($0) }.map {
                unsafe String(cString: $0)
            }
        }
        return VulkanPipelineCache(directory: try #require(made))
    }

    /// Store a cache at `path` as the driver that writes `driver` would for
    /// `deviceID`, last modified `age` seconds ago.
    private static func store(
        at path: String, driver: [UInt8], deviceID: UInt32 = 0x2684, age: Int = 0
    ) throws {
        func word(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(value >> (8 * $0) & 0xff) } }
        let bytes = word(32) + word(1) + word(0x10de) + word(deviceID) + driver + [7, 7, 7, 7]
        let descriptor = unsafe open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        let written = bytes.withUnsafeBytes {
            unsafe write(descriptor, $0.baseAddress, $0.count)
        }
        try #require(written == bytes.count)
        var now = timespec()
        unsafe clock_gettime(CLOCK_REALTIME, &now)
        let stamp = timespec(tv_sec: now.tv_sec - age, tv_nsec: 0)
        let times = [stamp, stamp]
        try #require(unsafe futimens(descriptor, times) == 0)
    }

    @Test func aProgramWithoutACacheStartsFromTheNewestAnotherProgramStored() throws {
        let cache = try Self.directory()
        let device = Self.device(driver: Self.driver)
        #expect(cache.source(for: device) == nil)

        let older = cache.directory + "/Older-10de-2684.vkpipelines"
        let newer = cache.directory + "/Newer-10de-2684.vkpipelines"
        try Self.store(at: older, driver: Self.driver, age: 60)
        try Self.store(at: newer, driver: Self.driver, age: 10)
        // Another GPU's cache, and one a store left unfinished, are not
        // this device's.
        try Self.store(
            at: cache.directory + "/Newer-10de-2782.vkpipelines", driver: Self.driver,
            deviceID: 0x2782)
        try Self.store(at: newer + ".4242.tmp", driver: Self.driver)

        #expect(cache.source(for: device) == newer)
    }

    @Test func aProgramStartsFromItsOwnCacheWhileItsDriverWroteIt() throws {
        let cache = try Self.directory()
        let device = Self.device(driver: Self.driver)
        let own = try #require(cache.path(for: device))
        try Self.store(at: own, driver: Self.driver, age: 60)
        try Self.store(
            at: cache.directory + "/Other-10de-2684.vkpipelines", driver: Self.driver)

        #expect(cache.source(for: device) == own)
    }

    /// Programs share what their composers stored, apart from Graphite's caches,
    /// for as long as the driver that wrote it stays.
    @Test func composersShareWhatOneOfThemStored() throws {
        let cache = VulkanPipelineCache(directory: try Self.directory().directory + "/pipelines")
        let device = Self.device(driver: Self.driver)
        #expect(cache.composerPipelines(for: device) == [])

        let header =
            [UInt8]([32, 0, 0, 0, 1, 0, 0, 0, 0xde, 0x10, 0, 0, 0x84, 0x26, 0, 0]) + Self.driver
        for pipelines in [header + Array(repeating: 7, count: 100_000), header + [8]] {
            cache.storeComposerPipelines(pipelines, for: device)
            #expect(cache.composerPipelines(for: device) == pipelines)
        }
        #expect(cache.source(for: device) == nil)
        #expect(cache.composerPipelines(for: Self.device(driver: Self.laterDriver)) == [])
    }

    @Test func afterADriverUpdateAProgramStartsFromTheFirstCacheTheNewDriverStored() throws {
        let cache = try Self.directory()
        let updated = Self.device(driver: Self.laterDriver)
        let own = try #require(cache.path(for: updated))
        let other = cache.directory + "/Other-10de-2684.vkpipelines"
        try Self.store(at: own, driver: Self.driver)
        try Self.store(at: other, driver: Self.driver)
        // Every cache is the old driver's: the new one loads none of them.
        #expect(cache.source(for: updated) == nil)

        try Self.store(at: other, driver: Self.laterDriver)
        #expect(cache.source(for: updated) == other)
    }
}
