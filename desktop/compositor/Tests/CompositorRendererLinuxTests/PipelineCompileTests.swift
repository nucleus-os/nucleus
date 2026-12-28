import CxxStdlib
import FrameExecution
@testable import FramePlanning
import RenderModel
import SkiaGraphiteBridge
import NucleusComposition
import NucleusGraphics
import Testing

@testable import Renderer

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

    /// The compiler finds `String.init(_: std.string)` in this module or not
    /// by how it batches the module's files, so this reads the bytes.
    private static func text(_ label: std.string) -> String {
        String(decoding: label.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    /// A rounded, translucent 48 × 48 layer with a border of two colors and a
    /// shadow.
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
        update.shadow = .set(
            LayerShadow(offsetX: 1, offsetY: 3, blurRadius: 6, color: Color(0, 0, 0, 0.5)))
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
        var publication = RenderPublication()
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
                let snapshot = publication.publish(&tree, revision: serial)
                let planned = driver.prepare(
                    FramePlanRequest(
                        snapshot: snapshot, damage: snapshot.damage, target: Self.target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial)),
                    content: resolver)
                let surface = unsafe driver.recorder.makeOffscreenSurface(
                    64, 64, planned.contentRange.surfaceRange)
                let result = try unsafe requireValue(
                    driver.render(planned, into: surface, resolver: resolver) {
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
        var publication = RenderPublication()
        guard case .success = TransactionApplier.apply(Self.scene(), to: &tree) else {
            Issue.record("scene setup was rejected")
            return
        }
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "PipelineCompileTests"
        ) { _, context, _ in
            let warmup = try requireValue(
                unsafe PipelineWarmup(context: context), "could not start the warm-up")
            warmup.wait()
            let warmed = unsafe context.warmedPipelineCount()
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
            let snapshot = publication.publish(&tree, revision: 1)
            let planned = driver.prepare(
                FramePlanRequest(
                    snapshot: snapshot, damage: snapshot.damage, target: Self.target,
                    frame: FrameInfo(outputId: 1, frameSerial: 1)),
                content: resolver)
            let surface = unsafe driver.recorder.makeOffscreenSurface(
                64, 64, planned.contentRange.surfaceRange)
            let result = try unsafe requireValue(
                driver.render(planned, into: surface, resolver: resolver) {
                    recording, _ in
                    unsafe context.submitAsync(recording, 1)
                },
                "the frame failed")
            #expect(result.submitted)
            let compiled = unsafe context.onDemandPipelineCount() - before
            let labels = unsafe context.takeOnDemandPipelineLabels().map(Self.text)
            #expect(
                compiled == 0,
                "the frame compiled \(compiled):\n\(labels.joined(separator: "\n"))")
        }
    }

    /// Two client surfaces, one rounded and one plain, both showing the
    /// client buffer `5`.
    private static func clientSurfaceScene() -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        var created: [LayerCreated] = []
        for (id, x) in [(UInt64(1), Float(4)), (2, 34)] {
            var layer = LayerCreated(
                nodeId: id, kind: .container, position: Point2D(x: x, y: 4),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 26, h: 56))
            layer.initialContent = .external(ClientSurfaceID(raw: 5))
            created.append(layer)
        }
        transaction.created = created
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 0, index: 1),
        ]
        var rounded = LayerPropertyUpdate(nodeId: 1)
        rounded.cornerRadii = Float4(8, 8, 8, 8)
        transaction.propertyUpdates = [rounded]
        return transaction
    }

    @Test @MainActor
    func gpuHeadless_aWarmedFrameCompilesNoPipelinesForClientColorSpaces() throws {
        var tree = LayerTree()
        var publication = RenderPublication()
        guard case .success = TransactionApplier.apply(Self.clientSurfaceScene(), to: &tree)
        else {
            Issue.record("scene setup was rejected")
            return
        }
        // What SDR applications declare: a display's own primaries and gamma,
        // as the compositor prefers, a plain gamma, and linear light; and what
        // one that declares nothing has.
        let spaces: [SurfaceColorSpace] = [
            .parametric(primaries: .sRGB, transfer: .curve(.sRGB)),
            .parametric(
                primaries: DisplayPrimaries(
                    red: Chromaticity(x: 0.6748, y: 0.3223),
                    green: Chromaticity(x: 0.3008, y: 0.6143),
                    blue: Chromaticity(x: 0.1387, y: 0.0576),
                    white: Chromaticity(x: 0.3135, y: 0.3291)),
                transfer: .curve(.power(2.2))),
            .parametric(primaries: .sRGB, transfer: .curve(.power(2.2))),
            .parametric(primaries: .bt2020, transfer: .curve(.linear)),
        ]
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "PipelineCompileTests"
        ) { _, context, _ in
            let warmup = try requireValue(
                unsafe PipelineWarmup(context: context), "could not start the warm-up")
            warmup.wait()
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context,
                    resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }
            // Buffers smaller and larger than their surfaces, with an alpha
            // channel and without.
            let buffers: [(side: Int32, alpha: nucleus.skia.ImageAlpha)] = [
                (16, .premultiplied), (16, .ignored), (96, .premultiplied), (96, .ignored),
            ]
            var serial: UInt64 = 0
            for (space, (side, alpha)) in spaces.flatMap({ space in buffers.map { (space, $0) } }) {
                let pixels = [UInt8](repeating: 128, count: Int(side * side) * 4)
                let buffer = unsafe driver.recorder.makeTextureImage(
                    nucleus.skia.makeRasterImageRGBA(side, side, pixels.span))
                let resolver = TestFrameResourceResolver()
                let skia = try requireValue(space.skiaColorSpace(), "\(space) has no Skia space")
                unsafe resolver.textures[
                    PlanTextureReference(role: .content, handle: PlanTextureHandle(raw: 5))] =
                    buffer.withColorSpace(skia).withAlpha(alpha)
                serial += 1
                let before = unsafe context.onDemandPipelineCount()
                let snapshot = publication.publish(&tree, revision: serial)
                let planned = driver.prepare(
                    FramePlanRequest(
                        snapshot: snapshot, damage: snapshot.damage, target: Self.target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial)),
                    content: resolver)
                for range in [nucleus.skia.SurfaceRange.standard, .extended] {
                    let surface = unsafe driver.recorder.makeOffscreenSurface(64, 64, range)
                    let result = try unsafe requireValue(
                        driver.render(planned, into: surface, resolver: resolver) {
                            recording, _ in
                            unsafe context.submitAsync(recording, serial)
                        },
                        "frame \(serial) failed")
                    #expect(result.submitted)
                }
                let compiled = unsafe context.onDemandPipelineCount() - before
                let labels = unsafe context.takeOnDemandPipelineLabels().map(Self.text)
                #expect(
                    compiled == 0,
                    "a buffer \(side) wide in \(space) compiled \(compiled):\n\(labels.joined(separator: "\n"))"
                )
            }
        }
    }
}
