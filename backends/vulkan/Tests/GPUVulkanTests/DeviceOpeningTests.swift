import Foundation
import GPUCore
import GPUVulkan
import Testing

/// A process opens devices on the GPU for as long as it runs, however many it
/// has opened and dropped before.
@Suite struct DeviceOpeningTests {
    /// The render node of the GPU the lane renders on, as a device number.
    static func renderDevice() throws -> UInt64 {
        let path = try #require(
            ProcessInfo.processInfo.environment["BITMEADOW_TEST_DRM_RENDER_NODE"],
            "the DRM lane provisions BITMEADOW_TEST_DRM_RENDER_NODE")
        var node = stat()
        try #require(unsafe stat(path, &node) == 0, "\(path) cannot be read")
        return UInt64(node.st_rdev)
    }

    /// Each device draws and goes before the next opens, so the process
    /// never holds two at once. A driver that a process loads again each
    /// time takes static TLS that glibc never returns, which ran out after
    /// about ten.
    @Test func gpuDRM_devicesKeepOpeningAfterManyAreDropped() throws {
        let renderDevice = try Self.renderDevice()
        for opened in 1...24 {
            var device: VulkanDevice
            do {
                device = try VulkanDevice(
                    renderDevice: renderDevice, modifiers: [0], shaders: [:],
                    uniformBuffers: [:], storageBuffers: [])
            } catch {
                Issue.record("device \(opened) did not open: \(error)")
                return
            }
            let target = try device.makeTexture(
                TextureDescriptor(
                    "opened", width: 16, height: 16, format: .bgra8UnormSrgb,
                    usage: .renderTarget))
            let pass = RenderPassDescriptor(
                width: 16, height: 16,
                colors: [ColorAttachment(target.handle, load: .clear(SIMD4(0.1, 0.2, 0.3, 1)))])
            device.frame { frame in frame.render("opened", pass) { _ in } }
            device.waitIdle()
        }
    }
}
