#if canImport(Metal)
import Metal
import NucleusAppHostProtocols
import NucleusPresentationBackendContractTestSupport
import NucleusRenderModel
import NucleusRenderer
import NucleusRendererMetal
import NucleusRendererMetalTestSupport
import NucleusTypes
import Testing

private struct IgnoredWakeSink: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

/// The render core over the Metal GPU: a retained tree recorded through
/// Graphite into offscreen Metal targets, and the offscreen presentation
/// backend's lifecycle.
@MainActor
@Suite struct MetalRenderCoreTests {
    static let outputID: UInt64 = 1
    static let size = 64

    let core: RenderCore<MetalRenderGPU>
    let presenter: MetalOffscreenPresenter

    init() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let gpu = try #require(MetalRenderGPU(device: device))
        let resourceHost = SwiftResourceHost()
        core = try #require(
            RenderCore(
                gpu: gpu,
                store: RetainedTreeStore(resourceHost: resourceHost),
                resourceHost: resourceHost,
                asyncRenderWakeSink: IgnoredWakeSink()))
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
        guard case .success = core.store.ingest(transaction) else {
            throw MetalRenderCoreTestFailure.treeRejected
        }
    }

    private func teardown() {
        core.waitForGpuIdle()
        core.shutdownRenderResources()
        core.teardownDevice()
    }

    @Test func aRetainedTreeRendersIntoAnOffscreenMetalTarget() throws {
        defer { teardown() }
        try commitSolidAndRoundedRect()
        try #require(core.renderReady(backend: presenter))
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
        #expect(!core.renderReady(backend: presenter))
    }

    @Test func theCompositedAccumulatorReadsBackThroughGraphite() throws {
        defer { teardown() }
        try commitSolidAndRoundedRect()
        try #require(core.renderReady(backend: presenter))

        var capture: RenderCorePixelCapture?
        var completed = false
        try #require(
            core.beginCaptureOutputBGRA(outputID: Self.outputID) {
                capture = $0
                completed = true
            } != nil)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !completed, ContinuousClock.now < deadline {
            core.pollCaptureWork()
        }
        let pixels = try #require(capture)
        #expect(pixels.width == Self.size && pixels.height == Self.size)
        let offset = (32 * Self.size + 32) * 4
        #expect(Array(pixels.pixels[offset..<offset + 4]) == [0, 0, 255, 255])
    }

    @Test func theOffscreenBackendSatisfiesThePresentationContract() {
        defer { teardown() }
        let adapter = MetalOffscreenContractAdapter(
            core: core, presenter: presenter, outputID: Self.outputID)
        #expect(validatePresentationBackendContract(adapter).isEmpty)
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
    let core: RenderCore<MetalRenderGPU>
    let presenter: MetalOffscreenPresenter
    let outputID: UInt64
    private var tracked: (any MTLTexture)?
    private var acquired: MetalFrameTarget?

    init(core: RenderCore<MetalRenderGPU>, presenter: MetalOffscreenPresenter, outputID: UInt64) {
        self.core = core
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
        guard core.recordFrame(outputID: outputID, target: target, forceFullDamage: true),
            presenter.didSubmitTarget(outputID)
        else {
            presenter.discardAcquiredTarget(outputID)
            return
        }
        _ = presenter.present(outputID)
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
