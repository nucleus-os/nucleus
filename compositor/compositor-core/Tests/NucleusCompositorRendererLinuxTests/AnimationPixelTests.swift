import Glibc
import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import NucleusTypes
import Testing

@testable import NucleusRenderer

// An animated frame renders exactly what a static scene authored at the
// animation's evaluated values renders. The scene is the shape of a window
// motion: a container whose position and bounds spring while its rounded clip
// follows the presented bounds with its radius in points, clipping a client
// surface. Both frames go through the Vulkan Graphite frame driver and are read
// back.
@Suite struct AnimationPixelTests {
    private static let clipRadius: Float = 12
    private static let height: Float = 120
    private static let surface: UInt32 = 5

    private static func clip(width: Float) -> RenderClip {
        RenderClip(
            rect: (0, 0, width, height),
            radii: (clipRadius, clipRadius, clipRadius, clipRadius),
            antiAlias: true, transform: [1, 0, 0, 0, 1, 0, 0, 0, 1])
    }

    /// A container at (`x`, 40) sized `width` × 120 with a rounded clip, over a
    /// client surface larger than any frame it takes — a window's content
    /// viewport over its backing.
    private static func scene(x: Float, width: Float) -> Transaction {
        var container = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: x, y: 40),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: width, h: height))
        container.clip = clip(width: width)
        var content = LayerCreated(
            nodeId: 2, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 400, h: 400))
        content.initialContent = .external(IOSurfaceID(raw: surface))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [container, content]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
        ]
        // The surface's committed buffer, as the scene author publishes it.
        var sample = LayerPropertyUpdate(nodeId: 2)
        sample.contentSample = ContentSample(
            sourceSurfaceId: UInt64(surface), srcSize: (16, 16),
            logicalSize: Bounds(w: 400, h: 400), opaqueFullSurface: true)
        transaction.propertyUpdates = [sample]
        return transaction
    }

    /// The critically damped spring the compositor's window motion uses
    /// (mass 1, stiffness 676, damping 52), from rest, in closed form.
    private static func spring(from: Float, to: Float, elapsed: Double) -> Float {
        let omega = 26.0
        let remaining = (1 + omega * elapsed) * exp(-omega * elapsed)
        return to + (from - to) * Float(remaining)
    }

    private static func springRecord(
        _ id: UInt64, _ keyPath: RenderAnimationKeyPath, from: Float, to: Float
    ) -> AnimationRecord {
        AnimationRecord(
            id: AnimationID(raw: id), layerId: 1,
            animation: .spring(
                SpringAnimation(
                    keyPath: keyPath, fromValue: from, toValue: to,
                    mass: 1, stiffness: 676, damping: 52)),
            beginTimePending: true)
    }

    @Test @MainActor
    func gpuHeadless_anAnimatedFrameRendersItsEvaluatedValues() throws {
        // The animated scene: the model is the motion's end, and springs ease
        // position and width there from (0, 80).
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        guard case .success = store.ingest(Self.scene(x: 140, width: 200)) else {
            Issue.record("animated scene setup was rejected")
            return
        }
        store.addAnimation(layerId: 1, Self.springRecord(1, .positionX, from: 0, to: 140))
        store.addAnimation(layerId: 1, Self.springRecord(2, .boundsWidth, from: 80, to: 200))
        let elapsed = 0.06
        store.evaluateAnimations(atPresentationNs: 10_000_000_000)
        store.evaluateAnimations(atPresentationNs: 10_000_000_000 + UInt64(elapsed * 1e9))
        let animated = store.snapshot()

        // The static scene authored at the spring's value for that target.
        let x = Self.spring(from: 0, to: 140, elapsed: elapsed)
        let width = Self.spring(from: 80, to: 200, elapsed: elapsed)
        var still = LayerTree()
        guard case .success = TransactionApplier.apply(Self.scene(x: x, width: width), to: &still)
        else {
            Issue.record("static scene setup was rejected")
            return
        }
        // The motion is mid-flight: it has left the start and not reached the end.
        #expect(x > 10 && x < 130 && width > 90 && width < 190)

        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(x: 0, y: 0, width: 400, height: 200),
            pixelSize: PixelSize(width: 400, height: 200),
            scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())

        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "AnimationPixelTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context,
                    resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }
            // A solid client surface.
            var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
            for i in 0..<(16 * 16) {
                pixels[i * 4] = 230
                pixels[i * 4 + 1] = 50
                pixels[i * 4 + 3] = 255
            }
            let decoded = nucleus.skia.makeRasterImageRGBA(16, 16, pixels.span)
            let image = unsafe driver.recorder.makeTextureImage(decoded)
            let resolver = TestFrameResourceResolver()
            unsafe resolver.textures[
                PlanTextureReference(
                    role: .content, handle: TextureHandle(raw: UInt64(Self.surface)))] = image

            @MainActor func render(_ tree: LayerTree, serial: UInt64) throws -> [UInt8] {
                let surface = unsafe driver.recorder.makeOffscreenSurface(400, 200, .standard)
                let request = FrameDriver.FramePlanRequest(
                    tree: tree, target: target,
                    frame: FrameInfo(outputId: 1, frameSerial: serial))
                let result = try unsafe requireValue(
                    driver.renderFrame(
                        driver.planFrame(request, resolver: resolver), scanout: surface,
                        resolver: resolver
                    ) { recording, _ in
                        unsafe context.submitAsync(recording, serial)
                    },
                    "frame \(serial) failed")
                #expect(result.submitted)
                let completed = unsafe waitForGraphiteSerial(context: context, serial: serial)
                try requireTrue(completed, "frame \(serial) did not complete")
                return try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "frame \(serial) readback failed")
            }

            let animatedPixels = try render(animated, serial: 1)
            let stillPixels = try render(still, serial: 2)
            #expect(animatedPixels.count == stillPixels.count)
            let differing = zip(animatedPixels, stillPixels).filter { abs(Int($0) - Int($1)) > 1 }
            #expect(differing.isEmpty, "\(differing.count) channels differ")
            // The frame drew the clipped surface, not an empty target.
            let row = 100 * 400 * 4
            let inside = Int(x + width / 2) * 4
            #expect(animatedPixels[row + inside] > 200)
            // The rounded clip cuts the corner; a 12 px radius leaves (2, 2)
            // inside the corner outside the clip.
            let corner = ((40 + 2) * 400 + Int(x.rounded(.up)) + 2) * 4
            let edge = ((40 + 60) * 400 + Int(x.rounded(.up)) + 2) * 4
            #expect(
                animatedPixels[corner] < 40 && animatedPixels[edge] > 200,
                "corner \(animatedPixels[corner]) edge \(animatedPixels[edge])")
        }
    }
}
