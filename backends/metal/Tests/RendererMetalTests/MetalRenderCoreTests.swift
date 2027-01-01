#if canImport(Metal)
import FrameExecution
import Metal
import BitmeadowGraphics
import BitmeadowRendering
import PaintingMetal
import PresentationBackendContractTestSupport
import RenderModel
import Renderer
import RendererMetal
import RendererMetalTestSupport
import Testing

private struct IgnoredWakeSink: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

/// The render core over the Metal GPU: a retained tree composed into offscreen
/// Metal targets, and the offscreen presentation backend's lifecycle.
@MainActor
@Suite struct MetalRenderCoreTests {
    static let outputID: UInt64 = 1
    static let size = 64

    let scene: ScenePublisher<MetalRenderGPU>
    let core: RenderCore<MetalRenderGPU>
    let presenter: MetalOffscreenPresenter

    init() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let gpu = try #require(MetalRenderGPU(device: device))
        let resourceHost = SwiftResourceHost()
        core = try #require(
            RenderCore(
                gpu: gpu, resourceHost: resourceHost, asyncRenderWakeSink: IgnoredWakeSink(),
                makeComposer: { MetalFrameComposer($0, $1) }))
        scene = ScenePublisher(
            store: RetainedTreeStore(resourceHost: resourceHost), core: core,
            wake: IgnoredWakeSink())
        presenter = try #require(
            MetalOffscreenPresenter(
                gpu: gpu, outputID: Self.outputID, width: Self.size, height: Self.size))
        core.attachOutputGeometry(
            outputID: Self.outputID, logicalX: 0, logicalY: 0,
            logicalWidth: Double(Self.size), logicalHeight: Double(Self.size),
            pixelWidth: UInt32(Self.size), pixelHeight: UInt32(Self.size),
            fractionalScale: 1)
    }

    /// A blue layer filling the output with a red rounded rectangle inset 16
    /// pixels on every side.
    private func commitSolidAndRoundedRect() throws {
        var background = LayerCreated(
            nodeId: 1, kind: .container,
            position: Point2D(x: 0, y: 0), anchorPoint: Point2D(x: 0, y: 0),
            bounds: Bounds(w: Float(Self.size), h: Float(Self.size)))
        background.visualStyle = VisualStyle(backgroundColor: Color(0, 0, 1, 1))
        var rounded = LayerCreated(
            nodeId: 2, kind: .container,
            position: Point2D(x: 16, y: 16), anchorPoint: Point2D(x: 0, y: 0),
            bounds: Bounds(w: 32, h: 32))
        rounded.visualStyle = VisualStyle(
            backgroundColor: Color(1, 0, 0, 1), cornerRadii: (8, 8, 8, 8))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [background, rounded]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
        ]
        guard case .success = scene.store.ingest(transaction) else {
            throw MetalRenderCoreTestFailure.treeRejected
        }
    }

    @Test func aRetainedTreeRendersIntoAnOffscreenMetalTarget() throws {
        try commitSolidAndRoundedRect()
        try #require(scene.renderReady(backend: presenter))
        presenter.waitForPresentation()
        let texture = try #require(presenter.presentedTexture)

        let blue: [UInt8] = [255, 0, 0, 255]
        let red: [UInt8] = [0, 0, 255, 255]
        #expect(bgraPixel(texture, x: 2, y: 2) == blue)
        #expect(bgraPixel(texture, x: 61, y: 61) == blue)
        #expect(bgraPixel(texture, x: 32, y: 32) == red)
        #expect(bgraPixel(texture, x: 24, y: 17) == red)
        // The rounded corner leaves the background visible at the rectangle's
        // corner pixel, and its square edge is drawn beside it.
        #expect(bgraPixel(texture, x: 16, y: 16) == blue)
        #expect(bgraPixel(texture, x: 47, y: 47) == blue)
        #expect(bgraPixel(texture, x: 16, y: 32) == red)

        // Nothing changed, so the next pass presents nothing.
        #expect(!scene.renderReady(backend: presenter))
        #expect(core.resourceConsumers() == [])
    }

    /// A frame copy asked for before a pass is taken by that pass's frame and
    /// holds its pixels; one asked for when nothing changes copies what the
    /// output shows.
    @Test func aFrameCopyHoldsTheFrameThatTookIt() throws {
        try commitSolidAndRoundedRect()
        let shown = try copyNextFrame(as: 1)
        #expect(shown.report.outcome == .submitted)
        #expect(shown.report.copies?.ids == [1])
        let unchanged = try copyNextFrame(as: 2)
        #expect(unchanged.report.outcome == .unchanged)
        #expect(unchanged.report.copies?.ids == [2])
        #expect(unchanged.report.copies?.frame == shown.report.copies?.frame)
        for pixels in [shown.pixels, unchanged.pixels] {
            #expect(pixels.width == Self.size && pixels.height == Self.size)
            let offset = (32 * Self.size + 32) * 4
            #expect(Array(pixels.pixels[offset..<offset + 4]) == [0, 0, 255, 255])
        }
    }

    /// Ask for a copy of the output's next frame, draw that, and wait for the
    /// copy: what the frame came to, and the copy's pixels.
    private func copyNextFrame(
        as id: UInt64
    ) throws -> (report: OutputFrameReport, pixels: RenderCorePixelCapture) {
        var capture: RenderCorePixelCapture?
        var completed = false
        try #require(
            core.requestFrameCopy(
                id,
                FrameCopyRequest(
                    outputID: Self.outputID, width: Int32(Self.size), height: Int32(Self.size),
                    destination: .pixels)
            ) { outcome in
                if case .copied(let pixels?) = outcome {
                    capture = pixels.bytes().map {
                        RenderCorePixelCapture(
                            pixels: $0, width: pixels.width, height: pixels.height)
                    }
                }
                completed = true
            })
        let publication = try #require(scene.publish())
        var report: OutputFrameReport?
        core.renderReady(backend: presenter, adopted: publication) { report = $0 }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !completed, ContinuousClock.now < deadline {
            core.pollWork()
        }
        return (try #require(report), try #require(capture))
    }

    /// The presented target holds what the scene draws: 8-bit sRGB for sRGB
    /// colors, half-float extended sRGB from the frame that draws a Display
    /// P3 color beyond sRGB, keeping that color, and 8-bit again once the
    /// color is gone.
    @Test func theTargetFollowsTheRangeOfTheColorsDrawn() throws {
        var layer = LayerCreated(
            nodeId: 1, kind: .container,
            position: Point2D(x: 0, y: 0), anchorPoint: Point2D(x: 0, y: 0),
            bounds: Bounds(w: Float(Self.size), h: Float(Self.size)))
        layer.visualStyle = VisualStyle(backgroundColor: Color(0.9, 0.5, 0.1, 1))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [layer]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        guard case .success = scene.store.ingest(transaction) else {
            throw MetalRenderCoreTestFailure.treeRejected
        }

        func present(_ color: Color?) throws -> any MTLTexture {
            if let color {
                var update = LayerPropertyUpdate(nodeId: 1)
                update.backgroundColor = color
                var transaction = Transaction(contextId: compositorContextId)
                transaction.propertyUpdates = [update]
                guard case .success = scene.store.ingest(transaction) else {
                    throw MetalRenderCoreTestFailure.treeRejected
                }
            }
            try #require(scene.renderReady(backend: presenter))
            presenter.waitForPresentation()
            return try #require(presenter.presentedTexture)
        }

        let srgb = try present(nil)
        #expect(srgb.pixelFormat == .bgra8Unorm)

        let wide = try present(Color(1, 0, 0, 1, in: .displayP3))
        #expect(wide.pixelFormat == .rgba16Float)
        // Display P3 red in extended sRGB: red above one, green and blue
        // below zero.
        let red = halfFloatPixel(wide, x: 32, y: 32)
        let expected = Color(1, 0, 0, 1, in: .displayP3)
        #expect(abs(red[0] - expected.r) < 0.01 && red[0] > 1, "\(red)")
        #expect(abs(red[1] - expected.g) < 0.01 && red[1] < 0, "\(red)")
        #expect(abs(red[2] - expected.b) < 0.01 && red[2] < 0, "\(red)")

        let again = try present(Color(0.9, 0.5, 0.1, 1))
        #expect(again.pixelFormat == .bgra8Unorm)
        #expect(bgraPixel(again, x: 32, y: 32) == bgraPixel(srgb, x: 32, y: 32))
    }

    @Test func theOffscreenBackendSatisfiesThePresentationContract() {
        let adapter = MetalOffscreenContractAdapter(
            scene: scene, presenter: presenter, outputID: Self.outputID)
        #expect(validatePresentationBackendContract(adapter).isEmpty)
    }

    private func halfFloatPixel(_ texture: any MTLTexture, x: Int, y: Int) -> [Float] {
        var halves: [Float16] = [0, 0, 0, 0]
        halves.withUnsafeMutableBytes {
            unsafe texture.getBytes(
                $0.baseAddress!, bytesPerRow: 8 * texture.width,
                from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        }
        return halves.map(Float.init)
    }

    private func bgraPixel(_ texture: any MTLTexture, x: Int, y: Int) -> [UInt8] {
        var bytes: [UInt8] = [0, 0, 0, 0]
        bytes.withUnsafeMutableBytes {
            unsafe texture.getBytes(
                $0.baseAddress!, bytesPerRow: 4 * texture.width,
                from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        }
        return bytes
    }
}

private enum MetalRenderCoreTestFailure: Error {
    case treeRejected
}

/// Drives the offscreen backend through real frames: each submission records
/// the retained tree through the render core before the backend closes the
/// frame.
@MainActor
private struct MetalOffscreenContractAdapter: @MainActor PresentationBackendContractState {
    let scene: ScenePublisher<MetalRenderGPU>
    let presenter: MetalOffscreenPresenter
    let outputID: UInt64
    private var tracked: (any MTLTexture)?
    private var acquired: MetalFrameTarget?

    init(
        scene: ScenePublisher<MetalRenderGPU>, presenter: MetalOffscreenPresenter, outputID: UInt64
    ) {
        self.scene = scene
        self.presenter = presenter
        self.outputID = outputID
    }

    var exposesOutput: Bool {
        presenter.presentableOutputIDs().contains(outputID)
    }

    var acceptsFrame: Bool {
        presenter.isReadyToPresent(outputID)
    }

    var resourceIsReusable: Bool {
        tracked.map { presenter.isReusable($0) } ?? false
    }

    mutating func acquire() {
        acquired = presenter.acquireTarget(outputID)
        tracked = acquired?.texture
    }

    mutating func submit() {
        guard let target = acquired else { return }
        acquired = nil
        guard let published = scene.publish(),
            let planned = scene.core.prepareFrame(
                outputID: outputID, adopted: published, isWhole: true),
            let frame = scene.core.recordFrame(planned, target: target),
            presenter.didSubmitTarget(frame)
        else {
            presenter.discardAcquiredTarget(outputID)
            return
        }
        _ = presenter.present(frame)
    }

    mutating func completePresentation() {
        presenter.waitForPresentation()
    }

    mutating func replacePresentedResource() {
        acquired = presenter.acquireTarget(outputID)
        submit()
    }

    mutating func pause() { presenter.pauseSession() }

    mutating func resume() { presenter.resumeSession() }

    mutating func removeOutput() { presenter.removeOutput() }
}
#endif
