import GPUViewScenes
import GPUViewTestSupport
import Metal
import NucleusGPU
import NucleusGPUView
import NucleusRendering
import NucleusUI
import PaintingMetal
import RenderModel
import Renderer
import RendererMetal
import RendererMetalTestSupport
import Testing

@testable import MacPresentation

private struct IgnoredWake: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

/// The Mac host's renderer, composing offscreen.
@MainActor
private final class MacRenderer: GPUViewTestRenderer {
    private let core: RenderCore<MetalRenderGPU>
    private let scene: ScenePublisher<MetalRenderGPU>
    private let presenter: MetalOffscreenPresenter
    private let session: MacRenderExecutor.Session
    private let clientImages: MacExternalImages

    init() throws {
        let metal = try #require(MTLCreateSystemDefaultDevice())
        let gpu = try #require(MetalRenderGPU(device: metal))
        let host = SwiftResourceHost()
        core = try #require(
            RenderCore(
                gpu: gpu, resourceHost: host, asyncRenderWakeSink: IgnoredWake(),
                makeComposer: { MetalFrameComposer($0, $1) }))
        scene = ScenePublisher(
            store: RetainedTreeStore(resourceHost: host), core: core, wake: IgnoredWake())
        presenter = try #require(
            MetalOffscreenPresenter(gpu: gpu, outputID: 1, width: 64, height: 64))
        let executor = MacRenderExecutor()
        session = MacRenderExecutor.Session(core: core, executor: executor)
        clientImages = MacExternalImages(device: metal, executor: executor)
    }

    var images: any ExternalImageService { clientImages }
    var store: RetainedTreeStore { scene.store }

    func attachOutput() {
        core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: 32, logicalHeight: 32,
            pixelWidth: 64, pixelHeight: 64, fractionalScale: 2)
    }

    func capture() throws -> GPUViewTestPixels {
        session.drain()
        try #require(scene.renderReady(backend: presenter))
        presenter.waitForPresentation()
        let output = try #require(presenter.presentedTexture)
        var bytes = [UInt8](repeating: 0, count: 64 * 64 * 4)
        bytes.withUnsafeMutableBytes {
            unsafe output.getBytes(
                $0.baseAddress!, bytesPerRow: 64 * 4, from: MTLRegionMake2D(0, 0, 64, 64),
                mipmapLevel: 0)
        }
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        return GPUViewTestPixels(bytes: bytes, width: 64)
    }

    func shutDown() {
        session.drain()
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        clientImages.invalidate()
    }
}

/// `GPUView` on Metal. `GPUViewChecks` holds what every platform shares.
@MainActor
@Suite(.serialized) struct GPUViewTests {
    @Test func publicationMatchesAFreshScene() throws {
        try PublicationPixels.compare { try MacRenderer() }
    }

    @Test func aViewDrawsOnceFollowsItsSizeAndRests() async throws {
        try await GPUViewChecks.drawsOnceFollowsItsSizeAndRests(on: MacRenderer())
    }

    @Test func anAnimationEndsOnItsLastFrame() async throws {
        try await GPUViewChecks.animationEndsOnItsLastFrame(on: MacRenderer())
    }

    @Test func framesBindAnyNumberOfTimes() async throws {
        try await GPUViewChecks.framesBindAnyNumberOfTimes(on: MacRenderer())
    }

    @Test(arguments: GPUViewChecks.coverages)
    func softEdgesBlendAsTheWindowDoes(coverage: Float) async throws {
        try await GPUViewChecks.softEdgesBlendAsTheWindowDoes(
            coverage: coverage, on: MacRenderer())
    }

    @Test func aBusyGPUNeverHoldsUpTheUIActor() async throws {
        try await GPUViewChecks.busyGPUNeverHoldsUpTheUIActor(on: MacRenderer())
    }

    @Test func missingShadersFailOncePerAttempt() async throws {
        try await GPUViewChecks.missingShadersFailOncePerAttempt(on: MacRenderer())
    }

    @Test func theDeviceSaysWhenAFrameWouldWait() throws {
        var device = try GPUViewDevice(shaders: .source(GPUViewShaderModules.metal))
        let renderer = try FillRenderer(device: &device)
        let size = GPUViewSize(width: 48, height: 48)
        let targets = try renderer.makeTargets(size: size, device: &device)
        let texture = try device.makeTexture(
            TextureDescriptor(
                "busy", width: 48, height: 48, format: .bgra8UnormSrgb, usage: .renderTarget))
        for _ in 0..<3 {
            let ready = device.canBeginFrameWithoutWaiting
            #expect(ready)
            try renderer.draw(.slow, targets: targets, output: texture, device: &device)
        }
        let last = device.submittedFrame
        let busy = (device.canBeginFrameWithoutWaiting, device.hasCompleted(frame: last))
        #expect(busy == (false, false))
        device.waitIdle()
        let idle = (device.canBeginFrameWithoutWaiting, device.hasCompleted(frame: last))
        #expect(idle == (true, true))
    }
}
