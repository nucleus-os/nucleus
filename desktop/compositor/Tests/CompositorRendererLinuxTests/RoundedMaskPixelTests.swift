import FrameExecution
@testable import FramePlanning
import NucleusGraphics
internal import NucleusRendering
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

/// How much of a pixel a rounded mask covers depends on where the pixel lies
/// and on the mask alone. No damage, cover or cut of a draw changes it.
@MainActor
@Suite struct RoundedMaskPixelTests {
    private nonisolated static let side: Int32 = 64
    /// The mask on the output, and the radius of its corners.
    private nonisolated static let mask = RegionRect(x: 8, y: 8, width: 48, height: 48)
    private nonisolated static let radius: Int32 = 12
    private nonisolated static let client: UInt32 = 5

    enum Cut: CaseIterable {
        /// The frame repairs one corner alone.
        case repair
        /// The frame is whole. A layer above hides the rest of the content.
        case cover
    }

    enum Content: CaseIterable {
        case fill, client
    }

    /// Content whose right edge crosses the curve of its parent's right
    /// corners. What it fills of the mask is no rounded rectangle, so Graphite
    /// takes the coverage of every corner from a clip shader. A cut that keeps
    /// the left corners alone leaves a rounded rectangle, which it draws as a
    /// shape. For a client's image the two differ on the left corners, which
    /// the edge is far from. A fill comes out the same.
    ///
    /// The native renderer has to end this. The known issue then stops
    /// occurring, which fails the test until the exception is removed.
    @Test(arguments: Cut.allCases, Content.allCases)
    func gpuHeadless_aCornerIsTheSameHoweverItsDrawIsCut(_ cut: Cut, _ content: Content) throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try store.ingest(Self.scene(cut, content)).get()
        let target = RenderTargetAssembly.make(
            .init(
                outputId: 1, logicalRect: .init(width: 64, height: 64),
                pixelSize: .init(width: 64, height: 64), fractionalScale: 1))
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "RoundedMaskPixelTests"
        ) { _, context, recorder in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context, resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()), "no frame driver")
            defer { driver.shutdown() }
            let reference = unsafe WholeRedraw(context: context, recorder: recorder)
            defer { reference.shutdown() }
            let pixels = [[UInt8]](repeating: [200, 120, 40, 255], count: 16 * 16).flatMap { $0 }
            let image = nucleus.skia.makeRasterImageRGBA(16, 16, pixels.span)
            var serial: UInt64 = 0

            @MainActor
            func frame(whole: Bool) throws -> (shown: [UInt8], redrawn: [UInt8]) {
                let snapshot = try requireValue(store.publish(), "no scene")
                store.markPresented()
                serial += 1
                let resolver = TestFrameResourceResolver()
                unsafe resolver.textures[
                    .init(role: .content, handle: .init(raw: UInt64(Self.client)))] =
                    unsafe driver.recorder.makeTextureImage(image)
                let frame = driver.prepare(
                    .init(
                        snapshot: snapshot, damage: snapshot.damage, target: target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial, fullDamage: whole)),
                    content: resolver, colorPipeline: nil,
                    generations: FrameGenerations(clients: [UInt64(Self.client): 1]))
                #expect(frame.damage.full == whole)
                let surface = unsafe driver.recorder.makeOffscreenSurface(
                    Self.side, Self.side, .standard)
                let result = try unsafe requireValue(
                    driver.render(frame, into: surface, resolver: resolver) { recording, _ in
                        unsafe context.submitAsync(recording, serial)
                    }, "recording failed")
                try requireTrue(result.submitted, "submission failed")
                try requireTrue(
                    unsafe waitForGraphiteSerial(context: context, serial: serial),
                    "submission did not retire")
                driver.commitSubmittedSnapshot(output: 1)
                let shown = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "no readback")
                serial += 1
                let redrawn = try reference.pixels(
                    of: snapshot, on: target, clients: [Self.client: image], serial: serial)
                return (shown, redrawn)
            }

            var result = try frame(whole: true)
            if cut == .repair {
                #expect(result.shown == result.redrawn)
                var update = LayerPropertyUpdate(nodeId: 3)
                update.position = Point2D(x: 10, y: 8)
                var change = Transaction(contextId: compositorContextId)
                change.propertyUpdates = [update]
                try store.ingest(change).get()
                result = try frame(whole: false)
            }
            let width = Int(Self.side)
            let different = (0..<width * width).filter { pixel in
                (0..<4).contains {
                    result.shown[pixel * 4 + $0] != result.redrawn[pixel * 4 + $0]
                }
            }
            // Nothing but the coverage of a corner is in question.
            #expect(different.allSatisfy { Self.isInCorner(x: $0 % width, y: $0 / width) })
            withKnownIssue("Graphite antialiases a rounded mask in one of two ways") {
                #expect(different.isEmpty, "\(different.count) pixels of a corner changed")
            } when: {
                content == .client
            }
        }
    }

    private nonisolated static func isInCorner(x: Int, y: Int) -> Bool {
        let x = Int32(x) - mask.x
        let y = Int32(y) - mask.y
        func isNearEnd(_ position: Int32, of length: Int32) -> Bool {
            (0..<radius).contains(position) || (length - radius..<length).contains(position)
        }
        return isNearEnd(x, of: mask.width) && isNearEnd(y, of: mask.height)
    }

    /// A parent with a rounded mask, content that ends inside the mask's right
    /// corners, and above them a translucent layer at the upper left corner or
    /// an opaque one over all but the left corners.
    private static func scene(_ cut: Cut, _ content: Content) -> Transaction {
        let parent = FrameDriverTests.layer(1, x: 8, y: 8, w: 48, h: 48)
        var mask = LayerPropertyUpdate(nodeId: 1)
        let radius = Float(Self.radius)
        mask.clip = .some(
            RenderClip(
                rect: (0, 0, 48, 48), radii: (radius, radius, radius, radius), antiAlias: true,
                transform: .identity))
        var child = FrameDriverTests.layer(2, x: 0, y: 0, w: 42, h: 48)
        var sample = LayerPropertyUpdate(nodeId: 2)
        switch content {
        case .fill:
            child.visualStyle = VisualStyle(
                backgroundColor: Color(r: 200 / 255, g: 120 / 255, b: 40 / 255, a: 1))
        case .client:
            child.initialContent = .external(ClientSurfaceID(raw: client))
            sample.contentSample = ContentSample(
                sourceSurfaceId: UInt64(client), srcSize: (16, 16), logicalSize: child.bounds,
                opaqueFullSurface: true)
        }
        var above: LayerCreated
        switch cut {
        case .repair:
            above = FrameDriverTests.layer(3, x: 8, y: 8, w: 16, h: 16)
            above.visualStyle = VisualStyle(
                backgroundColor: Color(r: 0, g: 0, b: 1, a: 51 / 255))
        case .cover:
            above = FrameDriverTests.layer(3, x: 24, y: 4, w: 36, h: 56)
            above.visualStyle = VisualStyle(backgroundColor: Color(r: 0, g: 0, b: 1, a: 1))
        }
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [parent, child, above]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: .max),
            LayerInserted(nodeId: 2, parentId: 1, index: .max),
            LayerInserted(nodeId: 3, parentId: 0, index: .max),
        ]
        transaction.propertyUpdates = content == .client ? [mask, sample] : [mask]
        return transaction
    }
}
