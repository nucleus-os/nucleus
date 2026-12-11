import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import NucleusTypes
import Testing

@testable import NucleusRenderer

// The Graphite context counts the pipelines it compiles for frames' recordings:
// the first frame that draws something compiles its pipelines, a frame that
// draws the same things again, moved, compiles none, and after the renderer's
// pipeline warm-up a first frame compiles none either.
@Suite struct PipelineCompileTests {
    private static let target = RenderTarget(
        outputId: 1,
        logicalRect: LogicalRect(x: 0, y: 0, width: 64, height: 64),
        pixelSize: PixelSize(width: 64, height: 64),
        scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())

    /// A rounded, translucent 48 × 48 layer with a border of two colors.
    private static func scene() -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [
            LayerCreated(
                nodeId: 1, kind: .container, position: Point2D(x: 8, y: 8),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 48, h: 48))
        ]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        var update = LayerPropertyUpdate(nodeId: 1)
        update.backgroundColor = Color(0.2, 0.6, 0.9, 1)
        update.cornerRadii = Float4(12, 12, 12, 12)
        update.opacity = 0.75
        update.borderTop = BorderEdge(width: 2, color: Color(1, 1, 1, 0.5))
        update.borderRight = BorderEdge(width: 2, color: Color(1, 1, 1, 0.5))
        update.borderBottom = BorderEdge(width: 3, color: Color(0, 0, 0, 0.5))
        update.borderLeft = BorderEdge(width: 2, color: Color(1, 1, 1, 0.5))
        transaction.propertyUpdates = [update]
        return transaction
    }

    /// The layer moved to `x`.
    private static func move(to x: Float) -> Transaction {
        var update = LayerPropertyUpdate(nodeId: 1)
        update.position = Point2D(x: x, y: 8)
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates = [update]
        return transaction
    }

    @Test @MainActor
    func gpuHeadless_aRepeatedFrameCompilesNoPipelines() throws {
        var tree = LayerTree()
        guard case .success = TransactionApplier.apply(Self.scene(), to: &tree) else {
            Issue.record("scene setup was rejected")
            return
        }
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "PipelineCompileTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context,
                    resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }
            let resolver = TestFrameResourceResolver()

            /// Render the layer at `x`; the pipelines the frame compiled.
            @MainActor func render(at x: Float, serial: UInt64) throws -> UInt64 {
                guard case .success = TransactionApplier.apply(Self.move(to: x), to: &tree) else {
                    throw VulkanLaneTestFailure.requirement("the move was rejected")
                }
                let before = unsafe context.onDemandPipelineCount()
                let planned = driver.planFrame(
                    FrameDriver.FramePlanRequest(
                        tree: tree, target: Self.target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial)),
                    resolver: resolver)
                let surface = unsafe driver.recorder.makeOffscreenSurface(
                    64, 64, planned.contentRange.surfaceRange)
                let result = try unsafe requireValue(
                    driver.renderFrame(planned, scanout: surface, resolver: resolver) {
                        recording, _ in
                        unsafe context.submitAsync(recording, serial)
                    },
                    "frame \(serial) failed")
                #expect(result.submitted)
                try requireTrue(
                    unsafe waitForGraphiteSerial(context: context, serial: serial),
                    "frame \(serial) did not complete")
                return unsafe context.onDemandPipelineCount() - before
            }

            let first = try render(at: 8, serial: 1)
            #expect(first > 0, "the first frame compiled no pipelines")
            // The layer moved: the frame draws the same things elsewhere.
            let second = try render(at: 9, serial: 2)
            #expect(second == 0, "the repeated draws compiled \(second) pipelines")
        }
    }

    @Test @MainActor
    func gpuHeadless_aWarmedFrameCompilesNoPipelines() throws {
        var tree = LayerTree()
        guard case .success = TransactionApplier.apply(Self.scene(), to: &tree) else {
            Issue.record("scene setup was rejected")
            return
        }
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "PipelineCompileTests"
        ) { _, context, _ in
            let started = ContinuousClock.now
            let warmup = try requireValue(
                unsafe PipelineWarmup(context: context), "could not start the warm-up")
            warmup.wait()
            let warmed = unsafe context.warmedPipelineCount()
            print("warming compiled \(warmed) pipelines in \(ContinuousClock.now - started)")
            // Graphite's pipeline cache holds 512; the warm set leaves half of
            // it for whatever else a process draws, so nothing warmed is
            // evicted before a frame uses it.
            #expect(warmed > 0)
            #expect(warmed <= 256, "the warm-up compiled \(warmed) pipelines")
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context,
                    resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }
            let resolver = TestFrameResourceResolver()
            let before = unsafe context.onDemandPipelineCount()
            let planned = driver.planFrame(
                FrameDriver.FramePlanRequest(
                    tree: tree, target: Self.target,
                    frame: FrameInfo(outputId: 1, frameSerial: 1)),
                resolver: resolver)
            let surface = unsafe driver.recorder.makeOffscreenSurface(
                64, 64, planned.contentRange.surfaceRange)
            let result = try unsafe requireValue(
                driver.renderFrame(planned, scanout: surface, resolver: resolver) {
                    recording, _ in
                    unsafe context.submitAsync(recording, 1)
                },
                "the frame failed")
            #expect(result.submitted)
            let compiled = unsafe context.onDemandPipelineCount() - before
            let labels = unsafe context.takeOnDemandPipelineLabels().map { String($0) }
            #expect(
                compiled == 0,
                "the frame compiled \(compiled):\n\(labels.joined(separator: "\n"))")
        }
    }
}
