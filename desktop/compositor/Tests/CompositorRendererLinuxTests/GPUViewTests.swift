internal import DmaBufLayout
import Drm
import GPUViewScenes
import GPUViewTestSupport
import BitmeadowGPUView
import BitmeadowUI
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
    private var output: ScanoutBuffer

    private var side: Int
    private var height: Int
    private let scale: Double

    init(side: Int = 64, scale: Double = 2) throws {
        self.side = side
        height = side
        self.scale = scale
        node = try ExternalImageDmaBufTests.NodeCore(applicationName: "GPUViewTests")
        let core = node.core
        let images = WindowClientExternalImages(core: core, renderDevice: node.renderDevice)
        clientImages = images
        core.onSurfaceReleaseSync = { [weak images] in images?.surfaceReleased($0) }
        output = try requireValue(
            ScanoutBuffer.allocate(
                gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: UInt32(side),
                height: UInt32(side),
                modifiers: node.renderableAdvertisedModifiers(images), usage: .renderableOnly,
                device: core.gpu.device, keepDmaBufFdForKms: false),
            "could not allocate the composition's target")
    }

    var images: any ExternalImageService { clientImages }
    var store: RetainedTreeStore { node.scene.store }

    func detachOutput() { node.scene.detachOutput(1) }

    func resize(_ w: Double, _ h: Double) throws {
        side = Int((w * scale).rounded())
        height = Int((h * scale).rounded())
        output = try requireValue(
            ScanoutBuffer.allocate(
                gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: UInt32(side),
                height: UInt32(height), modifiers: node.renderableAdvertisedModifiers(clientImages),
                usage: .renderableOnly, device: node.core.gpu.device, keepDmaBufFdForKms: false),
            "resize target")
        node.core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: w, logicalHeight: h,
            pixelWidth: UInt32(side), pixelHeight: UInt32(height), fractionalScale: scale)
    }

    func attachOutput() {
        node.core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: Double(side) / scale,
            logicalHeight: Double(side) / scale, pixelWidth: UInt32(side),
            pixelHeight: UInt32(side),
            fractionalScale: scale)
    }

    func capture() throws -> GPUViewTestPixels {
        var reused: Bool?
        var rebound = 0
        var candidates = 0
        var glyphs: UInt64 = 0
        var misses: UInt64 = 0
        var repainted: UInt64 = 0
        let image = try ExternalImageDmaBufTests().captureComposition(
            scene: node.scene, target: output.frameTarget(on: node.core.gpu), side: side,
            height: height
        ) {
            reused = $0.telemetry?.planning.reused
            rebound = $0.telemetry?.planning.rebound ?? 0
            candidates = $0.telemetry?.repairCandidates ?? 0
            glyphs = $0.telemetry?.glyphCount ?? 0
            misses = $0.telemetry?.glyphMissCount ?? 0
            repainted = $0.telemetry?.paintRepaintCount ?? 0
        }
        node.core.waitForGpuIdle()
        node.core.releaseRetiredGpuResources()
        return .init(
            bytes: image.pixels, width: image.width, reusedPlan: reused, glyphs: glyphs,
            glyphMisses: misses, repainted: repainted, rebound: rebound, candidates: candidates)
    }

    /// Compose the store's scene without reading it back.
    func render() throws -> (glyphMisses: UInt64, repainted: UInt64) {
        var work: (glyphMisses: UInt64, repainted: UInt64)?
        let rendered = node.scene.renderWithScanout(
            backend: DmaBufTestPresenter(target: output.frameTarget(on: node.core.gpu))
        ) {
            guard let frame = $0.telemetry else { return }
            work = (frame.glyphMissCount, frame.paintRepaintCount)
        }
        try #require(rendered)
        node.core.waitForGpuIdle()
        node.core.releaseRetiredGpuResources()
        return try #require(work)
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
    @Test func gpuDRM_interactiveWindow() async throws {
        try await InteractionPixels.compare(LinuxRenderer(scale: 1)) {
            try $0.resize($1, $2)
        }
    }

    @Test func gpuDRM_glyphResidency() throws {
        try TablePixels.compareResidency { try LinuxRenderer(side: 1024, scale: 2) }
    }

    @Test(arguments: TablePixels.textScales)
    func gpuDRM_glyphsMatchIsolatedText(scale: Double) throws {
        try TablePixels.compareText(scale: scale) {
            try LinuxRenderer(side: Int(512 * scale), scale: scale)
        }
    }

    @Test func gpuDRM_resizePublication() throws {
        try TablePixels.resizePublication(LinuxRenderer())
    }

    @Test(arguments: [1.0, 1.5, 2]) func gpuDRM_resizeTable(scale: Double) throws {
        for following in [false, true] {
            try TablePixels.resize(
                following: following, make: { try LinuxRenderer(scale: scale) },
                attach: { try $0.resize($1, $2) }, detach: { $0.detachOutput() })
        }
    }

    @Test(arguments: [false, true]) func gpuDRM_resizeRender(following: Bool) throws {
        try TablePixels.resizeRender(
            following: following, make: { try LinuxRenderer(scale: 2) },
            attach: { try $0.resize($1, $2) }, render: { try $0.render() })
    }

    @Test(arguments: [1.0, 1.5, 2]) func gpuDRM_tableMatchesFreshScene(scale: Double) throws {
        try TablePixels.compare(make: {
            try LinuxRenderer(side: Int(Double(TablePixels.side) * scale), scale: scale)
        }) {
            $0.detachOutput()
        }
    }

    @Test func gpuDRM_mutationMatchesFreshScene() throws {
        try MutationPixels.compare { try LinuxRenderer(side: MutationPixels.pixelSide) }
    }

    @Test func gpuDRM_publicationMatchesAFreshScene() throws {
        try PublicationPixels.compare { try LinuxRenderer() }
    }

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
