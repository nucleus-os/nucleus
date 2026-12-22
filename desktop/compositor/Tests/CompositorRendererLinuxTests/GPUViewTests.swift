internal import DmaBufLayout
import Drm
import GPUViewScenes
import GPUViewTestSupport
import NucleusGPUView
import NucleusUI
import RenderModel
import Testing
import VulkanC
import WindowClientRender

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

/// The Linux window client's renderer on the provisioned GPU.
@MainActor
private final class LinuxRenderer: GPUViewTestRenderer {
    private let node: ExternalImageDmaBufTests.NodeCore
    private let clientImages: WindowClientExternalImages
    private let output: ScanoutBuffer

    init() throws {
        node = try ExternalImageDmaBufTests.NodeCore(applicationName: "GPUViewTests")
        let core = node.core
        let images = WindowClientExternalImages(core: core, renderDevice: node.renderDevice)
        clientImages = images
        core.onSurfaceReleaseSync = { [weak images] in images?.surfaceReleased($0) }
        output = try requireValue(
            ScanoutBuffer.allocate(
                gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                modifiers: node.renderableAdvertisedModifiers(images), usage: .renderableOnly,
                device: core.gpu.device, keepDmaBufFdForKms: false),
            "could not allocate the composition's target")
    }

    var images: any ExternalImageService { clientImages }
    var store: RetainedTreeStore { node.scene.store }

    func attachOutput() {
        node.core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: 32, logicalHeight: 32,
            pixelWidth: 64, pixelHeight: 64, fractionalScale: 2)
    }

    func capture() throws -> GPUViewTestPixels {
        let target = VulkanFrameTarget(
            image: output.imageHandle, width: 64, height: 64,
            format: vulkanFormatForDrm(output.drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: node.core.gpu.device.graphicsQueueFamily, hasAlpha: true,
            kind: .clientBackingStore)
        let image = try ExternalImageDmaBufTests().captureComposition(
            scene: node.scene, target: target)
        node.core.waitForGpuIdle()
        node.core.releaseRetiredGpuResources()
        return .init(bytes: image.pixels, width: image.width)
    }

    func shutDown() {
        node.core.waitForGpuIdle()
        node.core.shutdownRenderResources()
        clientImages.invalidate()
    }
}

/// `GPUView` on Vulkan. `GPUViewChecks` holds what every platform shares.
@MainActor
@Suite(.serialized) struct GPUViewTests {
    @Test func gpuDRM_aViewDrawsOnceFollowsItsSizeAndRests() async throws {
        try await GPUViewChecks.drawsOnceFollowsItsSizeAndRests(on: LinuxRenderer())
    }

    @Test func gpuDRM_anAnimationEndsOnItsLastFrame() async throws {
        try await GPUViewChecks.animationEndsOnItsLastFrame(on: LinuxRenderer())
    }

    @Test func gpuDRM_framesBindAnyNumberOfTimes() async throws {
        try await GPUViewChecks.framesBindAnyNumberOfTimes(on: LinuxRenderer())
    }

    @Test(arguments: GPUViewChecks.coverages)
    func gpuDRM_softEdgesBlendAsTheWindowDoes(coverage: Float) async throws {
        try await GPUViewChecks.softEdgesBlendAsTheWindowDoes(
            coverage: coverage, on: LinuxRenderer())
    }

    @Test func gpuDRM_aBusyGPUNeverHoldsUpTheUIActor() async throws {
        try await GPUViewChecks.busyGPUNeverHoldsUpTheUIActor(on: LinuxRenderer())
    }

    @Test func gpuDRM_missingShadersFailOncePerAttempt() async throws {
        try await GPUViewChecks.missingShadersFailOncePerAttempt(on: LinuxRenderer())
    }

    @Test func gpuDRM_theDeviceSaysWhenAFrameWouldWait() throws {
        let node = try ExternalImageDmaBufTests.NodeCore(applicationName: "GPUViewTests")
        var device = try GPUViewDevice(
            renderDevice: node.renderDevice, shaders: GPUViewShaderModules.spirv,
            uniformBuffers: [0: MemoryLayout<FillRenderer.Uniforms>.size], storageBuffers: [])
        let renderer = try FillRenderer(device: &device)
        let size = GPUViewSize(width: 48, height: 48)
        let targets = try renderer.makeTargets(size: size, device: &device)
        let texture = try device.makeTexture(
            TextureDescriptor(
                "busy", width: 48, height: 48, format: .bgra8UnormSrgb, usage: .renderTarget))
        let untouched = device.hasCompletedWork(on: texture)
        #expect(untouched, "nothing has drawn it")
        for _ in 0..<3 {
            let ready = device.canBeginFrameWithoutWaiting
            #expect(ready)
            try renderer.draw(.slow, targets: targets, output: texture, device: &device)
        }
        let busy = (device.canBeginFrameWithoutWaiting, device.hasCompletedWork(on: texture))
        #expect(busy == (false, false))
        device.waitIdle()
        let idle = (device.canBeginFrameWithoutWaiting, device.hasCompletedWork(on: texture))
        #expect(idle == (true, true))
    }
}
