import CompositorDrmC
internal import DmaBufLayout
import Drm
import Glibc
import Testing

@testable import CompositorRendererLinux

/// The display shows unrelated memory for a framebuffer it cannot read, and
/// the driver makes one all the same.
@Suite struct NvidiaDisplayMemoryTests {
    @Test func gpuDRM_onlyMemoryInOneBlockIsReadable() throws {
        let path = try requireProvisionedDrmRenderNode()
        let device = try requireValue(DrmDeviceLifetime(openingNode: path), "no render node")
        let version = try unsafe requireValue(
            unsafe drmGetVersion(device.fileDescriptor), "no driver")
        defer { unsafe drmFreeVersion(version) }
        guard unsafe String(cString: version.pointee.name) == "nvidia-drm" else { return }
        let memory = try requireValue(
            NvidiaDisplayMemory(display: device), "the driver answers its own memory wrongly")
        let table = GemHandleTable(device: device)
        let policy = ClientScanoutPolicy.checked(memory)

        let gbm = try requireValue(
            DrmDeviceLifetime(openingNode: path).flatMap(GbmDeviceLifetime.init), "no GBM")
        /// A descriptor of a new buffer, which keeps its memory.
        func allocate(_ usage: UInt32) throws -> Int32 {
            let allocated = unsafe gbm.makeBuffer {
                unsafe gbm_bo_create($0, 3840, 2160, DrmFourcc.xrgb8888, usage)
            }
            let buffer = try requireValue(allocated, "GBM allocated no buffer")
            let descriptor = unsafe gbm_bo_get_fd(buffer.handle)
            try #require(descriptor >= 0)
            return descriptor
        }
        let rendering = GBM_BO_USE_RENDERING.rawValue
        let readable = try allocate(rendering | GBM_BO_USE_SCANOUT.rawValue)
        defer { close(readable) }
        #expect(policy.reads([readable], through: table))
        #expect(policy.reads([readable], through: table), "asking changes nothing")

        // The driver spreads what is only rendered to.
        let scattered = try allocate(rendering)
        defer { close(scattered) }
        #expect(!policy.reads([scattered], through: table))
        #expect(!policy.reads([readable, scattered], through: table))

        var ends: [Int32] = [-1, -1]
        try #require(unsafe pipe(&ends) == 0)
        defer { for end in ends { close(end) } }
        #expect(!policy.reads([ends[0]], through: table), "a descriptor of no buffer")
    }
}
