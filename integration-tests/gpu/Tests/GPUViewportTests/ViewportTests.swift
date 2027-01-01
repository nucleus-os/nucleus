import Metal
import BitmeadowGPU
import BitmeadowGraphics
import BitmeadowMetal
import BitmeadowRendering
import PaintingMetal
import RenderModel
import Renderer
import RendererMetal
import RendererMetalTestSupport
import Testing

@testable import ApplePresentation

private struct OffscreenWake: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

@MainActor
@Test func viewportSamplesTheProducerAndReturnsItsLastImage() throws {
    let metal = try #require(MTLCreateSystemDefaultDevice())
    let gpu = try #require(MetalRenderGPU(device: metal))
    let host = SwiftResourceHost()
    let core = try #require(
        RenderCore(
            gpu: gpu, resourceHost: host, asyncRenderWakeSink: OffscreenWake(),
            makeComposer: { MetalFrameComposer($0, $1) }))
    let scene = ScenePublisher(
        store: RetainedTreeStore(resourceHost: host), core: core, wake: OffscreenWake())
    let presenter = try #require(
        MetalOffscreenPresenter(gpu: gpu, outputID: 1, width: 16, height: 16))
    core.attachOutputGeometry(
        outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: 16, logicalHeight: 16,
        pixelWidth: 16, pixelHeight: 16, fractionalScale: 1)
    let executor = AppleRenderExecutor()
    let session = AppleRenderExecutor.Session(core: core, executor: executor)
    let images = AppleExternalImages(device: metal, executor: executor)
    let surface = images.makeSurface()
    var producer = try MetalDevice(
        device: images.device, shaders: .source("kernel void unused() {}"))
    let event = try #require(metal.makeSharedEvent())
    do {
        let color = try producer.makeTexture(
            TextureDescriptor(
                "viewport", width: 16, height: 16, format: .bgra8Unorm,
                usage: [.renderTarget, .sampled]))
        let target = RenderPassDescriptor(
            width: 16, height: 16,
            colors: [ColorAttachment(color.handle, load: .clear(SIMD4(0, 1, 0, 1)))])
        producer.frame { frame in
            frame.render("clear", target) { _ in }
        }
        producer.signalPresentationReady(event, value: 1)
        let image = MetalImageFrame(
            texture: producer.presentationTexture(color), event: event,
            readyValue: 1, releaseValue: 2)
        try #require(images.present(image, on: surface))
        session.drain()
        var layer = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 16, h: 16))
        layer.initialContent = .external(ClientSurfaceID(raw: UInt32(surface)))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [layer]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        guard case .success = scene.store.ingest(transaction) else {
            Issue.record("viewport transaction rejected")
            return
        }
        try #require(scene.renderReady(backend: presenter))
        images.releaseSurface(surface)
        session.drain()
        core.releaseRetiredGpuResources(completedSubmissionSerial: 0)
        #expect(event.signaledValue < 2)
        presenter.waitForPresentation()
        let output = try #require(presenter.presentedTexture)
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes {
            unsafe output.getBytes(
                $0.baseAddress!, bytesPerRow: 4, from: MTLRegionMake2D(8, 8, 1, 1),
                mipmapLevel: 0)
        }
        #expect(pixel == [0, 255, 0, 255])
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        #expect(event.signaledValue == 2)
        #expect(!core.gpu.hasRetiredClientImages)
        images.invalidate()
        #expect(!images.present(image, on: surface))
        #expect(producer.liveTextureCount == 1)
    }
    producer.waitIdle()
    #expect(producer.liveTextureCount == 0)
}

@MainActor
@Test func delayedDeviceCannotPublishIntoAnInvalidatedHost() async throws {
    let metal = try #require(MTLCreateSystemDefaultDevice())
    let gpu = try #require(MetalRenderGPU(device: metal))
    let host = SwiftResourceHost()
    let core = try #require(
        RenderCore(
            gpu: gpu, resourceHost: host, asyncRenderWakeSink: OffscreenWake(),
            makeComposer: { MetalFrameComposer($0, $1) }))
    let executor = AppleRenderExecutor()
    let session = AppleRenderExecutor.Session(core: core, executor: executor)
    let images = AppleExternalImages(device: metal, executor: executor)
    let surface = images.makeSurface()
    // Resume device delivery after the host disappears. No timer decides the ordering.
    let delivered: any MTLDevice = await withCheckedContinuation { continuation in
        Task { @MainActor in
            images.invalidate()
            continuation.resume(returning: metal)
        }
    }
    var producer = try MetalDevice(
        device: delivered, shaders: .source("kernel void unused() {}"))
    let event = try #require(delivered.makeSharedEvent())
    do {
        let texture = try producer.makeTexture(
            TextureDescriptor(
                "late", width: 8, height: 8, format: .bgra8Unorm, usage: .sampled))
        let image = MetalImageFrame(
            texture: producer.presentationTexture(texture), event: event,
            readyValue: 1, releaseValue: 2)
        #expect(!images.present(image, on: surface))
        session.drain()
        #expect(!gpu.hasPendingAcquire(forClientSurface: surface))
        #expect(event.signaledValue == 0)
    }
    producer.waitIdle()
    #expect(producer.liveTextureCount == 0)
}
