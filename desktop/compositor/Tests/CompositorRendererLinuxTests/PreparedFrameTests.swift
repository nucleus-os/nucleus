import FramePlanning
import NucleusGraphics
internal import NucleusRendering
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

/// A prepared frame is recorded only while what decides on its pixels still
/// holds, and nothing else cancels it: what changes meanwhile is left for the
/// frame after it.
@MainActor
@Suite(.serialized) struct PreparedFrameTests {
    private static let client: UInt64 = 5

    private struct Lane {
        let renderer: CompositorRenderer
        let presenter: OffscreenPresenter
        let scene: ScenePublisher<VulkanRenderGPU>
        var core: RenderCore<VulkanRenderGPU> { renderer.core }

        /// Record `frame` as an output pass does. Whether it was submitted.
        @MainActor
        func record(_ frame: PreparedFrame) throws -> Bool {
            let target = try requireValue(
                presenter.acquireTarget(frame.outputID), "no target to record into")
            let recorded = core.recordFrame(frame, target: target)
            core.waitForGpuIdle()
            if recorded == nil { presenter.discardAcquiredTarget(frame.outputID) }
            return recorded != nil
        }

        /// Give the client surface a new image of one gray.
        @MainActor
        func showClient(_ gray: UInt8) throws {
            var pixels = [UInt8](repeating: gray, count: 16 * 16 * 4)
            for index in 0..<256 { pixels[index * 4 + 3] = 255 }
            let decoded = nucleus.skia.makeRasterImageRGBA(16, 16, pixels.span)
            let driver = try requireValue(core.frameDriver, "no renderer")
            let image = unsafe driver.recorder.makeTextureImage(decoded)
            unsafe driver.registry.register(
                key: .clientSurface(PreparedFrameTests.client), image: image, width: 16,
                height: 16, contentRevision: core.freshContentGeneration())
        }

        @MainActor
        func attach(_ outputID: UInt64) throws {
            try requireTrue(
                presenter.attach(
                    outputID: outputID, pixelWidth: 64, pixelHeight: 64, logicalX: 0,
                    logicalY: 0, logicalWidth: 64, logicalHeight: 64, fractionalScale: 1,
                    color: .sRGBDefault),
                "output \(outputID) did not attach")
        }
    }

    /// One output, or two, over a gray window whose client shows an image.
    private func makeLane(outputs: ClosedRange<UInt64> = 1...1) throws -> Lane {
        let resourceHost = SwiftResourceHost()
        let renderNode = try requireProvisionedDrmRenderNode()
        let renderer = try requireValue(
            CompositorRenderer.create(
                renderNode: renderNode, enableValidation: true,
                resourceHost: resourceHost, asyncRenderWakeSink: RendererTestWakeSink()),
            "no renderer")
        let lane = Lane(
            renderer: renderer,
            presenter: try requireValue(
                OffscreenPresenter.create(renderer: renderer), "no offscreen presenter"),
            scene: ScenePublisher(
                store: RetainedTreeStore(resourceHost: resourceHost), core: renderer.core,
                wake: RendererTestWakeSink()))
        for output in outputs { try lane.attach(output) }
        try lane.showClient(90)
        var window = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: 8, y: 8),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 32, h: 32))
        window.initialContent = .external(ClientSurfaceID(raw: UInt32(Self.client)))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [window]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        try lane.scene.store.ingest(transaction).get()
        return lane
    }

    private func move(to x: Float, in lane: Lane) throws {
        var update = LayerPropertyUpdate(nodeId: 1)
        update.position = Point2D(x: x, y: 8)
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates = [update]
        try lane.scene.store.ingest(transaction).get()
    }

    @Test(arguments: FrameGenerations.Staleness.allCases)
    func gpuDRM_aFrameIsDiscardedOnceAGenerationMovesOn(
        _ staleness: FrameGenerations.Staleness
    ) throws {
        let lane = try makeLane()
        let core = lane.core
        func prepare() throws -> PreparedFrame {
            let published = try requireValue(lane.scene.publish(), "no room for the scene")
            return try requireValue(
                core.prepareFrame(outputID: 1, adopted: published), "no frame was prepared")
        }
        // Copies ask for the frame before it is prepared, so it may serve them.
        try requireTrue(
            core.requestFrameCopy(
                7, FrameCopyRequest(outputID: 1, width: 64, height: 64, destination: .pixels)
            ) { _ in }, "the copy was refused")
        let frame = try prepare()
        #expect(frame.copies == [7])
        #expect(core.staleness(of: frame) == nil)

        switch staleness {
        case .device:
            try requireTrue(core.recreateGraphiteRenderer(), "the renderer was not replaced")
        case .topology:
            // The binding stays, but the output is no longer where it was.
            try requireTrue(
                lane.presenter.reconfigure(
                    outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: 32, logicalHeight: 32,
                    fractionalScale: 2, color: .sRGBDefault), "the output did not change")
        case .lock:
            core.adopt(
                try requireValue(
                    lane.scene.store.publishScene(lockComposition: [:], lockGeneration: 1),
                    "no room for the locked scene"))
        case .resources:
            try lane.showClient(120)
        case .history:
            // The same preparation cannot repair the composition twice.
            #expect(try lane.record(frame))
        }

        #expect(core.staleness(of: frame) == staleness)
        let submitted = core.lastSubmittedSerial
        #expect(try !lane.record(frame), "a stale frame was recorded")
        #expect(core.lastSubmittedSerial == submitted)
        // The copy waits for a frame that shows something current.
        #expect(core.hasPendingFrameCopies(1) == (staleness != .history))
    }

    /// The red of the pixels at `places` in output 1's next frame, which it
    /// shows whether or not anything changed.
    private func nextFrame(
        in lane: Lane, on display: ConvertingPresenter, at places: [(x: Int, y: Int)]
    ) throws -> [UInt8] {
        var pixels: [UInt8]?
        try requireTrue(
            lane.core.requestFrameCopy(
                9, FrameCopyRequest(outputID: 1, width: 64, height: 64, destination: .pixels)
            ) { if case .copied(let copied) = $0 { pixels = copied?.bytes() } },
            "the copy was refused")
        try requireTrue(lane.scene.renderReady(backend: display), "no frame was shown")
        lane.core.waitForGpuIdle()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while pixels == nil, ContinuousClock.now < deadline { lane.core.pollCaptureWork() }
        let shown = try requireValue(pixels, "the copy did not finish")
        return places.map { shown[($0.y * 64 + $0.x) * 4 + 2] }
    }

    /// The scene moves on while a frame is prepared. The frame shows the
    /// scene it was asked for, and the next one shows the later scene whole.
    /// Where a client's content moved on as well, the frame would mix the two,
    /// so it comes to nothing and leaves its damage.
    @Test(arguments: [false, true])
    func gpuDRM_whatChangesDuringPreparationIsLeftForTheNextFrame(content: Bool) throws {
        let lane = try makeLane()
        let core = lane.core
        let display = ConvertingPresenter(lane.presenter, converts: false)
        #expect(lane.scene.renderReady(backend: display))
        core.waitForGpuIdle()

        try move(to: 14, in: lane)
        let published = try requireValue(lane.scene.publish(), "no room for the scene")
        let claim = try requireValue(
            core.claimFrame(outputID: 1, adopted: published), "no frame was claimed")
        #expect(lane.scene.renderReady(backend: display) == false, "two frames at once")
        try move(to: 26, in: lane)
        if content { try lane.showClient(200) }
        _ = try requireValue(lane.scene.publish(), "no room for the scene")

        let report = core.completeFrame(claim.draft(), of: claim, backend: display)
        core.waitForGpuIdle()
        #expect(report?.outcome == (content ? nil : .submitted))
        #expect(!core.everyOutputShows(core.adoptedRevision))

        let gray: UInt8 = content ? 200 : 90
        let shown = try nextFrame(
            in: lane, on: display, at: [(10, 20), (20, 20), (30, 20), (55, 20), (60, 20)])
        #expect(shown == [0, 0, gray, gray, 0])
        #expect(core.everyOutputShows(core.adoptedRevision))
    }

    /// A display that converts the colors itself skips a revision that changes
    /// nothing it shows, as one the renderer converts for does.
    @Test(arguments: [false, true])
    func gpuDRM_anOutputWithItsOwnColorsSkipsAnUnchangedFrame(displayConverts: Bool) throws {
        let lane = try makeLane()
        lane.core.setColorAdjustment(
            outputID: 1, OutputColorAdjustment(nightLightKelvin: 4000))
        try requireTrue(lane.core.colorPipeline(outputID: 1) != nil, "nothing to convert")
        let display = ConvertingPresenter(lane.presenter, converts: displayConverts)
        #expect(lane.scene.renderReady(backend: display))
        lane.core.waitForGpuIdle()
        #expect(display.presented == 1)

        // The window is set where it already is: a revision without a change.
        try move(to: 8, in: lane)
        #expect(!lane.scene.renderReady(backend: display))
        #expect(display.presented == 1, "an unchanged frame was presented")

        try move(to: 20, in: lane)
        #expect(lane.scene.renderReady(backend: display))
        lane.core.waitForGpuIdle()
        #expect(display.presented == 2)
    }

    /// Outputs prepare apart: what one draws neither cancels nor changes the
    /// frame another prepared before it.
    @Test func gpuDRM_anotherOutputsFrameDoesNotCancelThisOne() throws {
        let lane = try makeLane(outputs: 1...2)
        let published = try requireValue(lane.scene.publish(), "no room for the scene")
        let frames = try (1...2).map { output in
            try requireValue(
                lane.core.prepareFrame(outputID: output, adopted: published),
                "output \(output) prepared no frame")
        }
        for frame in frames {
            #expect(lane.core.staleness(of: frame) == nil)
            #expect(try lane.record(frame), "output \(frame.outputID) was not recorded")
        }
        let validation = try #require(lane.core.gpu.device.instance.validation)
        #expect(validation.errorCount == 0)
    }
}

/// Presents output 1 into an offscreen target and accepts each frame, as a
/// display that converts its colors itself, or leaves that to the renderer.
private final class ConvertingPresenter: PresentationBackend {
    private let offscreen: OffscreenPresenter
    private let converts: Bool
    private(set) var presented = 0

    init(_ offscreen: OffscreenPresenter, converts: Bool) {
        self.offscreen = offscreen
        self.converts = converts
    }

    func presentableOutputIDs() -> [UInt64] { [1] }
    func isReadyToPresent(_ outputID: UInt64) -> Bool { true }
    func convertsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool { converts }
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}
    func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? {
        offscreen.acquireTarget(outputID)
    }
    func present(_ frame: RecordedFrame) -> PresentationAnswer {
        presented += 1
        return .accepted
    }
    func didPresentFrame() {}
}
