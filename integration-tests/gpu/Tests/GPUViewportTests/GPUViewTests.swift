import GPUViewScenes
import GPUViewTestSupport
import Metal
import BitmeadowGPU
import BitmeadowGPUView
import BitmeadowRendering
import BitmeadowUI
import PaintingMetal
import RenderModel
import Renderer
import RendererMetal
import RendererMetalTestSupport
import Testing

@testable import ApplePresentation

private struct IgnoredWake: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

/// The Mac host's renderer, composing offscreen.
@MainActor
private final class MacRenderer: GPUViewTestRenderer {
    private let core: RenderCore<MetalRenderGPU>
    private let scene: ScenePublisher<MetalRenderGPU>
    private(set) var presenter: MetalOffscreenPresenter
    private let session: AppleRenderExecutor.Session
    private let clientImages: AppleExternalImages

    private let side: Int
    private let scale: Double

    init(side: Int = 64, scale: Double = 2, rotatingSurfaces: Bool = false) throws {
        self.side = side
        self.scale = scale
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
            MetalOffscreenPresenter(
                gpu: gpu, outputID: 1, width: side, height: side,
                rotatingSurfaces: rotatingSurfaces))
        let executor = AppleRenderExecutor()
        session = AppleRenderExecutor.Session(core: core, executor: executor)
        clientImages = AppleExternalImages(device: metal, executor: executor)
    }

    var images: any ExternalImageService { clientImages }
    var store: RetainedTreeStore { scene.store }

    func detachOutput() { scene.detachOutput(1) }

    func resize(_ w: Double, _ h: Double) throws {
        let x = Int((w * scale).rounded()), y = Int((h * scale).rounded())
        presenter = try #require(
            MetalOffscreenPresenter(gpu: core.gpu, outputID: 1, width: x, height: y))
        core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: w, logicalHeight: h,
            pixelWidth: UInt32(x), pixelHeight: UInt32(y), fractionalScale: scale)
    }

    func attachOutput() {
        core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: Double(side) / scale,
            logicalHeight: Double(side) / scale, pixelWidth: UInt32(side),
            pixelHeight: UInt32(side),
            fractionalScale: scale)
    }

    func capture() throws -> GPUViewTestPixels {
        session.drain()
        var reused: Bool?
        var rebound = 0
        var candidates = 0
        var glyphs: UInt64 = 0
        var misses: UInt64 = 0
        var repainted: UInt64 = 0
        let rendered = scene.renderReady(backend: presenter) {
            reused = $0.telemetry?.planning.reused
            rebound = $0.telemetry?.planning.rebound ?? 0
            candidates = $0.telemetry?.repairCandidates ?? 0
            glyphs = $0.telemetry?.glyphCount ?? 0
            misses = $0.telemetry?.glyphMissCount ?? 0
            repainted = $0.telemetry?.paintRepaintCount ?? 0
        }
        try #require(rendered)
        presenter.waitForPresentation()
        let output = try #require(presenter.presentedTexture)
        let side = output.width
        var bytes = [UInt8](repeating: 0, count: side * output.height * 4)
        bytes.withUnsafeMutableBytes {
            unsafe output.getBytes(
                $0.baseAddress!, bytesPerRow: side * 4,
                from: MTLRegionMake2D(0, 0, side, output.height),
                mipmapLevel: 0)
        }
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        return GPUViewTestPixels(
            bytes: bytes, width: side, reusedPlan: reused, glyphs: glyphs, glyphMisses: misses,
            repainted: repainted, rebound: rebound, candidates: candidates)
    }

    /// Compose the store's scene without reading it back.
    func render() throws -> (glyphMisses: UInt64, repainted: UInt64) {
        session.drain()
        var work: (glyphMisses: UInt64, repainted: UInt64)?
        let rendered = scene.renderReady(backend: presenter) {
            guard let frame = $0.telemetry else { return }
            work = (frame.glyphMissCount, frame.paintRepaintCount)
        }
        try #require(rendered)
        presenter.waitForPresentation()
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        return try #require(work)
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
    @Test func glyphResidency() throws {
        try TablePixels.compareResidency { try MacRenderer(side: 1024, scale: 2) }
    }

    @Test(arguments: TablePixels.textScales)
    func glyphsMatchIsolatedText(scale: Double) throws {
        try TablePixels.compareText(scale: scale) {
            try MacRenderer(side: Int(512 * scale), scale: scale)
        }
    }

    @Test func resizePublication() throws {
        try TablePixels.resizePublication(MacRenderer())
    }

    @Test(arguments: [1.0, 1.5, 2]) func resizeTable(scale: Double) throws {
        for following in [false, true] {
            try TablePixels.resize(
                following: following, make: { try MacRenderer(scale: scale) },
                attach: { try $0.resize($1, $2) }, detach: { $0.detachOutput() })
        }
    }

    @Test(arguments: [false, true]) func resizeRender(following: Bool) throws {
        try TablePixels.resizeRender(
            following: following, make: { try MacRenderer(scale: 2) },
            attach: { try $0.resize($1, $2) }, render: { try $0.render() })
    }

    @Test(arguments: [1.0, 1.5, 2]) func tableMatchesFreshScene(scale: Double) throws {
        try TablePixels.compare(make: {
            try MacRenderer(side: Int(Double(TablePixels.side) * scale), scale: scale)
        }) {
            $0.detachOutput()
        }
    }

    @Test func mutationMatchesFreshScene() throws {
        try MutationPixels.compare { try MacRenderer(side: MutationPixels.pixelSide) }
    }

    @Test func publicationMatchesAFreshScene() throws {
        try PublicationPixels.compare { try MacRenderer() }
    }

    @Test func rotatingSurfacesMatchFreshScenes() throws {
        // An unconditional redraw would also match the reference.
        try MutationPixels.compare(verify: { renderer in
            #expect(renderer.presenter.repairedSlots == [0, 1, 2])
        }) {
            try MacRenderer(side: MutationPixels.pixelSide, rotatingSurfaces: true)
        }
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
