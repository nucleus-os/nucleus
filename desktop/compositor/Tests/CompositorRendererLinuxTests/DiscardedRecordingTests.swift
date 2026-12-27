internal import NucleusRendering
import FrameExecution
@testable import FramePlanning
import Glibc
import NucleusGraphics
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

/// A recording that is not submitted never runs: the textures it was to
/// fill hold nothing. The frame after one draws what the lost frame would
/// have, from textures filled anew.
@MainActor
@Suite struct DiscardedRecordingTests {
    /// Resolves paint images through the driver, as the render core does.
    @safe private final class DriverImageResolver: FrameResourceResolver, FrameContentSource {
        let driver: FrameDriver
        var paintContents: [PaintContentHandle: PaintContentStore.Content] = [:]
        var imageSources: [UInt64: ImageSource] = [:]

        init(driver: FrameDriver) { self.driver = driver }

        func hasPendingAcquire(forClientSurfaceID surfaceID: UInt64) -> Bool { false }

        func paintContent(for handle: PaintContentHandle) -> PaintContentStore.Content? {
            paintContents[handle]
        }

        func runtimeEffect(for handle: UInt64) -> RuntimeEffectSource? { nil }

        func paintImage(for handle: UInt64, outputID: UInt64) -> nucleus.skia.Image? {
            guard let source = imageSources[handle] else { return nil }
            return unsafe driver.decodedImage(
                handle: handle, source: source, outputID: outputID)?.image
        }

        func texture(for reference: PlanTextureReference) -> nucleus.skia.Image? { nil }
    }

    private static let size: Int32 = 32

    /// One layer filling a 32 by 32 output with paint content 9.
    private static func scene() throws -> RenderSnapshot {
        var tree = LayerTree()
        var layer = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: Float(size), h: Float(size)))
        layer.initialContent = .paint(PaintContentHandle(raw: 9))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [layer]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        guard case .success = TransactionApplier.apply(transaction, to: &tree) else {
            throw SceneRejected()
        }
        var publication = RenderPublication()
        return publication.publish(&tree, revision: 1)
    }

    private struct SceneRejected: Error {}

    /// Render one frame of `snapshot`. A frame that `submits` returns the pixel
    /// at the output's center; one that does not has its recording refused
    /// by the context and returns nil.
    private static func frame(
        _ snapshot: RenderSnapshot, serial: UInt64, submits: Bool, driver: FrameDriver,
        context: nucleus.skia.GraphiteContext, resolver: DriverImageResolver,
        cursor: CursorComposition = .init()
    ) throws -> [UInt8]? {
        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(x: 0, y: 0, width: Double(size), height: Double(size)),
            pixelSize: PixelSize(width: UInt32(size), height: UInt32(size)),
            scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())
        let planned = driver.prepare(
            FramePlanRequest(
                snapshot: snapshot, damage: snapshot.damage, target: target,
                frame: FrameInfo(outputId: 1, frameSerial: serial, fullDamage: true)),
            content: resolver, cursor: cursor)
        let surface = unsafe driver.recorder.makeOffscreenSurface(
            size, size, planned.contentRange.surfaceRange)
        let result = unsafe driver.render(planned, into: surface, resolver: resolver) {
            recording, _ in
            if !submits { unsafe context.failNextInsertion(.invalidRecording) }
            return unsafe context.submitAsync(recording, serial)
        }
        guard submits else {
            #expect(result?.submitted != true, "frame \(serial) was to be refused")
            return nil
        }
        try requireTrue(result?.submitted == true, "frame \(serial) was not submitted")
        try requireTrue(
            unsafe waitForGraphiteSerial(context: context, serial: serial),
            "frame \(serial) did not complete")
        let pixels = try requireValue(
            unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
            "frame \(serial) readback failed")
        let center = (Int(size) / 2 * Int(size) + Int(size) / 2) * 4
        return Array(pixels[center..<center + 4])
    }

    private static func withDriver(
        _ name: String,
        _ body: (FrameDriver, nucleus.skia.GraphiteContext) throws -> Void
    ) throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: name
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context, resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }
            try unsafe body(driver, context)
        }
    }

    private static func fill(_ color: Color) -> PaintContentStore.Content {
        PaintContentStore.Content(
            commands: [
                PaintCommand(
                    kind: .rect, x: 0, y: 0, w: Float(size), h: Float(size), color: color)
            ], width: Float(size), height: Float(size))
    }

    @Test func gpuHeadless_paintDrawnInARefusedFrameIsDrawnAgain() throws {
        let snapshot = try Self.scene()
        try unsafe Self.withDriver("DiscardedRecordingTests paint") { driver, context in
            let resolver = DriverImageResolver(driver: driver)
            resolver.paintContents[PaintContentHandle(raw: 9)] = Self.fill(
                Color(r: 1, g: 0, b: 0, a: 1))
            let refused = try unsafe Self.frame(
                snapshot, serial: 1, submits: false, driver: driver, context: context,
                resolver: resolver)
            #expect(refused == nil)
            let shown = try unsafe Self.frame(
                snapshot, serial: 2, submits: true, driver: driver, context: context,
                resolver: resolver)
            #expect(shown == [255, 0, 0, 255])
        }
    }

    @Test func gpuHeadless_anImageUploadedInARefusedFrameIsUploadedAgain() throws {
        let snapshot = try Self.scene()
        try unsafe Self.withDriver("DiscardedRecordingTests image") { driver, context in
            let resolver = DriverImageResolver(driver: driver)
            resolver.paintContents[PaintContentHandle(raw: 9)] = PaintContentStore.Content(
                commands: [
                    PaintCommand(
                        kind: .image, x: 0, y: 0, w: Float(Self.size), h: Float(Self.size),
                        imageHandle: 88)
                ], width: Float(Self.size), height: Float(Self.size))
            var green = [UInt8](repeating: 0, count: 8 * 8 * 4)
            for pixel in 0..<64 {
                green[pixel * 4 + 1] = 255
                green[pixel * 4 + 3] = 255
            }
            resolver.imageSources[88] = ImageSource(
                content: .raw(
                    RawPixelBuffer(
                        width: 8, height: 8, order: .rgba, isPremultiplied: true, pixels: green)))

            // The first frame asks for the image, which is not decoded yet.
            let before = try unsafe Self.frame(
                snapshot, serial: 1, submits: true, driver: driver, context: context,
                resolver: resolver)
            #expect(before == [0, 0, 0, 255])
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while driver.imageResidency(handle: 88) != .resident {
                try requireTrue(ContinuousClock.now < deadline, "the image did not decode")
                usleep(1_000)
                driver.drainDecodedImages()
            }

            // Its upload is in the recording of the frame that is refused.
            let refused = try unsafe Self.frame(
                snapshot, serial: 2, submits: false, driver: driver, context: context,
                resolver: resolver)
            #expect(refused == nil)
            var shown: [UInt8]?
            var serial: UInt64 = 3
            while shown != [0, 255, 0, 255], serial < 3 + 64 {
                driver.drainDecodedImages()
                shown = try unsafe Self.frame(
                    snapshot, serial: serial, submits: true, driver: driver, context: context,
                    resolver: resolver)
                serial += 1
            }
            #expect(shown == [0, 255, 0, 255])
        }
    }

    @Test func gpuHeadless_aPointerUploadedInARefusedFrameIsUploadedAgain() throws {
        let snapshot = try Self.scene()
        try unsafe Self.withDriver("DiscardedRecordingTests cursor") { driver, context in
            let resolver = DriverImageResolver(driver: driver)
            resolver.paintContents[PaintContentHandle(raw: 9)] = Self.fill(
                Color(r: 0, g: 0, b: 0, a: 1))
            // Opaque blue, as premultiplied BGRA, covering the output.
            var blue = [UInt8](repeating: 0, count: Int(Self.size * Self.size) * 4)
            for pixel in 0..<Int(Self.size * Self.size) {
                blue[pixel * 4] = 255
                blue[pixel * 4 + 3] = 255
            }
            let pointer = OutputCursor(
                pixels: blue, width: Self.size, height: Self.size, x: 0, y: 0, generation: 1)
            let refused = try unsafe Self.frame(
                snapshot, serial: 1, submits: false, driver: driver, context: context,
                resolver: resolver, cursor: CursorComposition(image: pointer))
            #expect(refused == nil)
            let shown = try unsafe Self.frame(
                snapshot, serial: 2, submits: true, driver: driver, context: context,
                resolver: resolver,
                cursor: CursorComposition(previous: pointer, image: pointer))
            #expect(shown == [0, 0, 255, 255])
        }
    }
}
