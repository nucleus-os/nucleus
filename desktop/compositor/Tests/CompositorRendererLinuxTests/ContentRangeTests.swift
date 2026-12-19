@testable import FramePlanning
import RenderModel
import SkiaGraphiteBridge
import NucleusGraphics
import Testing

@testable import Renderer

// A frame's content range follows what it draws: a scene of sRGB colors plans
// standard, a Display P3 color beyond sRGB plans extended, and the scene
// plans standard again once the color is gone. Each frame renders into a
// target of its planned range through the Vulkan Graphite frame driver.
@Suite struct ContentRangeTests {
    private static let target = RenderTarget(
        outputId: 1,
        logicalRect: LogicalRect(x: 0, y: 0, width: 64, height: 64),
        pixelSize: PixelSize(width: 64, height: 64),
        scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())

    /// A solid 64 × 64 layer.
    private static func scene() -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [
            LayerCreated(
                nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 64, h: 64))
        ]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        return transaction
    }

    private static func fill(_ color: Color) -> Transaction {
        var update = LayerPropertyUpdate(nodeId: 1)
        update.backgroundColor = color
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates = [update]
        return transaction
    }

    @Test @MainActor
    func gpuHeadless_aFramesRangeFollowsTheColorsItDraws() throws {
        var tree = LayerTree()
        var publication = RenderPublication()
        guard case .success = TransactionApplier.apply(Self.scene(), to: &tree) else {
            Issue.record("scene setup was rejected")
            return
        }
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "ContentRangeTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context,
                    resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }
            let resolver = TestFrameResourceResolver()

            @MainActor func render(_ color: Color, serial: UInt64) throws -> (ContentRange, [UInt8])
            {
                guard case .success = TransactionApplier.apply(Self.fill(color), to: &tree) else {
                    throw VulkanLaneTestFailure.requirement("the fill was rejected")
                }
                let snapshot = publication.publish(&tree, revision: serial)
                let planned = driver.planFrame(
                    FrameDriver.FramePlanRequest(
                        snapshot: snapshot, damage: snapshot.damage, target: Self.target,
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
                let pixels = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "frame \(serial) readback failed")
                let center = (32 * 64 + 32) * 4
                return (planned.contentRange, Array(pixels[center..<center + 4]))
            }

            let orange = try render(Color(0.9, 0.5, 0.1, 1), serial: 1)
            #expect(orange.0 == .standard)
            #expect(orange.1[0] > 220 && orange.1[1] > 115 && orange.1[1] < 140)

            // Display P3 red lies beyond sRGB: the frame plans extended, and
            // its target holds it, read back here clipped to sRGB red.
            let red = try render(Color(1, 0, 0, 1, in: .displayP3), serial: 2)
            #expect(red.0 == .extended)
            #expect(red.1[0] == 255 && red.1[1] < 5 && red.1[2] < 5, "\(red.1)")

            let orangeAgain = try render(Color(0.9, 0.5, 0.1, 1), serial: 3)
            #expect(orangeAgain.0 == .standard)
            #expect(orangeAgain.1 == orange.1)
        }
    }
}
