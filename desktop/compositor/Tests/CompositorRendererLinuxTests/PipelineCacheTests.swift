import Glibc
internal import BitmeadowRendering
import Drm
import PaintingVulkan
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer
@testable import RendererVulkan

private struct IgnoredWakeSink: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

/// The renderer keeps the pipelines it compiled between runs: a render core
/// stores its pipeline cache when it is released, and the next core on the
/// same GPU over the same directory loads it before its warm-up.
@MainActor
@Suite(.serialized) struct PipelineCacheTests {
    @Test func gpuDRM_aSecondRendererLoadsTheFirstsPipelines() throws {
        let renderPath = try requireProvisionedDrmRenderNode()
        guard let drm = DrmDeviceLifetime(openingNode: renderPath) else {
            throw VulkanLaneTestFailure.requirement(
                "could not open required DRM render node \(renderPath)")
        }
        let identity = try ScanoutBufferTests.renderNodeIdentity(drm.fileDescriptor)
        var template = Array("/tmp/bitmeadow-pipeline-cache-XXXXXX".utf8CString)
        let directory = try requireValue(
            template.withUnsafeMutableBufferPointer { buffer in
                unsafe buffer.baseAddress.flatMap { unsafe mkdtemp($0) }.map {
                    unsafe String(cString: $0)
                }
            },
            "could not create a cache directory")
        let cache = VulkanPipelineCache(directory: directory + "/pipelines")

        /// A render core on the provisioned GPU over `cache`, its warm-up
        /// finished and stored.
        func warmedCore() throws -> RenderCore<VulkanRenderGPU> {
            let bootstrap = try requireValue(
                VulkanBootstrap.create(
                    applicationName: "PipelineCacheTests", pipelineCache: cache,
                    presentation: .dmaBuf),
                "Vulkan bootstrap failed")
            let resourceHost = SwiftResourceHost()
            let core = try requireValue(
                unsafe RenderCore<VulkanRenderGPU>.create(
                    bootstrap: bootstrap,
                    qualification: .platformProbe { getProperties, physicalDevice, _ in
                        unsafe ScanoutBufferTests.physicalDevice(
                            physicalDevice,
                            belongsToRenderNode: identity,
                            getProperties: getProperties)
                    },
                    resourceHost: resourceHost,
                    asyncRenderWakeSink: IgnoredWakeSink(),
                    makeComposer: { VulkanFrameComposer($0, $1) }),
                "no Vulkan render core on the provisioned render node")
            core.finishPipelineWarmup()
            return core
        }

        var stored: Int = 0
        do {
            let first = try warmedCore()
            #expect(unsafe first.gpu.graphiteContext.loadedPipelineCacheBytes() == 0)
            let path = try requireValue(
                cache.path(for: first.gpu.deviceIdentity), "no cache path")
            var info = stat()
            #expect(unsafe stat(path, &info) == 0, "the warm-up stored no cache at \(path)")
            stored = Int(info.st_size)
            #expect(stored > 0, "the stored cache is empty")
        }
        let second = try warmedCore()
        let loaded = unsafe second.gpu.graphiteContext.loadedPipelineCacheBytes()
        #expect(loaded == UInt64(stored), "loaded \(loaded) of \(stored) stored bytes")
    }
}
