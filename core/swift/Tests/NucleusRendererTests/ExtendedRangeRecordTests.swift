#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import NucleusGraphics
internal import NucleusRendering
import NucleusEncodedImageTestSupport
import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import Testing

@testable import NucleusFramePlanning
@testable import NucleusRenderer

/// A frame records whether it draws a color beyond sRGB, which is what lets a
/// host keep an 8-bit backing store for sRGB-only content.
@Suite struct ExtendedRangeRecordTests {
    private final class TestWakeSink: AsyncRenderWakeSink, Sendable {
        nonisolated func signalRenderWork() {}
    }

    private let displayP3Red = Color(r: 1, g: 0, b: 0, a: 1, in: .displayP3)

    @Test func paintContentRecordsAColorBeyondSRGB() throws {
        let srgb = PaintContentStore.Content(
            commands: [
                PaintCommand(kind: .rect, w: 10, h: 10, color: Color(r: 1, g: 0, b: 0, a: 1))
            ],
            width: 10, height: 10)
        #expect(!srgb.needsExtendedRange)

        let wide = PaintContentStore.Content(
            commands: [PaintCommand(kind: .rect, w: 10, h: 10, color: displayP3Red)],
            width: 10, height: 10)
        #expect(wide.needsExtendedRange)

        var payload: [UInt8] = []
        let stops = try #require(
            PaintPayload.append(
                to: &payload, scalars: [0, 0, 10, 0],
                colors: [Color(r: 0, g: 0, b: 1, a: 1), displayP3Red]))
        let gradient = PaintContentStore.Content(
            commands: [
                PaintCommand(
                    kind: .rect, shading: .linearGradient, w: 10, h: 10,
                    payloadOffset: stops.offset, payloadLength: stops.length)
            ],
            payload: payload, width: 10, height: 10)
        #expect(gradient.needsExtendedRange, "a gradient stop beyond sRGB")
    }

    @Test func aFramePlanRecordsALayerColorBeyondSRGB() throws {
        func plan(background: Color) throws -> FramePlan {
            var tree = LayerTree()
            var transaction = Transaction(contextId: compositorContextId)
            transaction.created = [
                LayerCreated(
                    nodeId: 3, kind: .container, position: Point2D(x: 0, y: 0),
                    anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 40, h: 40))
            ]
            transaction.inserted = [LayerInserted(nodeId: 3, parentId: 0, index: 0)]
            var update = LayerPropertyUpdate(nodeId: 3)
            update.backgroundColor = background
            transaction.propertyUpdates = [update]
            guard case .success = TransactionApplier.apply(transaction, to: &tree) else {
                throw TreeRejected()
            }
            let target = RenderTarget(
                outputId: 1,
                logicalRect: LogicalRect(x: 0, y: 0, width: 100, height: 100),
                pixelSize: PixelSize(width: 100, height: 100),
                scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())
            return PresentationWalk.buildFramePlan(
                tree: tree, target: target, frame: FrameInfo(outputId: 1))
        }

        let srgb = try plan(background: Color(r: 0.2, g: 0.4, b: 0.6, a: 1))
        #expect(!srgb.ops.isEmpty, "the background drew")
        #expect(!srgb.needsExtendedRange)
        #expect(try plan(background: displayP3Red).needsExtendedRange)
    }

    @Test func aWideGamutImageIsRecordedAsExtendedRange() {
        let queue = ImageDecodeQueue(wakeSink: TestWakeSink())
        let resident = unsafe nucleus.skia.makeRasterSurface(1, 1).snapshotImage()
        let manager = unsafe ImageResourceManager(
            decodeQueue: queue, uploadOperation: { _ in unsafe resident })
        defer { manager.shutdown() }
        let pixels = TestPNG.solid(width: 4, height: 4, 230, 40, 30)
        let untagged = ImageSource(
            content: .encoded(bytes: TestPNG.encode(width: 4, height: 4, rgba: pixels)),
            maxWidth: 4, maxHeight: 4)
        let displayP3 = ImageSource(
            content: .encoded(
                bytes: TestPNG.encode(
                    width: 4, height: 4, rgba: pixels, ancillary: [TestPNG.displayP3])),
            maxWidth: 4, maxHeight: 4)

        _ = unsafe manager.image(handle: 1, source: untagged, outputID: 1)
        _ = unsafe manager.image(handle: 2, source: displayP3, outputID: 1)
        var ready = false
        for _ in 0..<5_000 where !ready {
            manager.drainCompletions()
            ready =
                manager.phase(for: 1) == .ready(generation: 1)
                && manager.phase(for: 2) == .ready(generation: 1)
            if !ready { usleep(1_000) }
        }
        #expect(ready)
        #expect(!manager.isExtendedRange(handle: 1))
        #expect(manager.isExtendedRange(handle: 2))
    }

    /// An image with a gain map renders above SDR white on an HDR display,
    /// so paint showing it needs an extended-range texture.
    @Test func aGainMappedImageIsRecordedAsExtendedRange() {
        let queue = ImageDecodeQueue(wakeSink: TestWakeSink())
        let resident = unsafe nucleus.skia.makeRasterSurface(1, 1).snapshotImage()
        let manager = unsafe ImageResourceManager(
            decodeQueue: queue, uploadOperation: { _ in unsafe resident })
        defer { manager.shutdown() }
        let ultraHDR = ImageSource(
            content: .encoded(
                bytes: TestUltraHDR.encode(width: 32, height: 32, gray: 128, boostStops: 2)),
            maxWidth: 32, maxHeight: 32)
        let plain = ImageSource(
            content: .encoded(bytes: TestJPEG.encode(width: 8, height: 8, value: { _, _ in 90 })),
            maxWidth: 8, maxHeight: 8)
        _ = unsafe manager.image(handle: 1, source: ultraHDR, outputID: 1)
        _ = unsafe manager.image(handle: 2, source: plain, outputID: 1)
        var ready = false
        for _ in 0..<5_000 where !ready {
            manager.drainCompletions()
            ready =
                manager.phase(for: 1) == .ready(generation: 1)
                && manager.phase(for: 2) == .ready(generation: 1)
            if !ready { usleep(1_000) }
        }
        #expect(ready)
        #expect(manager.isExtendedRange(handle: 1))
        #expect(!manager.isExtendedRange(handle: 2))
    }

    private struct TreeRejected: Error {}
}
