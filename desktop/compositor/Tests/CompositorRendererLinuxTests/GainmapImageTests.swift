@testable import FramePlanning
import Glibc
import EncodedImageTestSupport
import RenderModel
import SkiaGraphiteBridge
import NucleusGraphics
import Testing

@testable import Renderer

/// An image with a gain map renders at the headroom of the canvas it draws
/// on: its SDR base at one, brightened by the gain map up to its capacity.
@Suite struct GainmapImageTests {
    /// The Ultra HDR image: sRGB gray 128 (linear 0.2158), its right half
    /// brightened up to four times.
    private static let ultraHDR = TestUltraHDR.encode(
        width: 64, height: 32, gray: 128, boostStops: 2)

    @Test func anUltraHDRImageDecodesWithItsGainMap() throws {
        let decoded = nucleus.skia.decodeEncodedImageMemory(Self.ultraHDR.span, 64, 32)
        try #require(decoded.status == .success)
        #expect(decoded.image.hasGainmap())
        #expect(decoded.image.pixelStorageBytes() > 64 * 32 * 4)
        #expect(decoded.image.isExtendedRange())

        let plain = TestJPEG.encode(width: 16, height: 16, value: { _, _ in 128 })
        let sdr = nucleus.skia.decodeEncodedImageMemory(plain.span, 16, 16)
        try #require(sdr.status == .success)
        #expect(!sdr.image.hasGainmap())
        #expect(sdr.image.pixelStorageBytes() == 16 * 16 * 4)

        let scaled = nucleus.skia.decodeEncodedImageMemory(Self.ultraHDR.span, 32, 16)
        try #require(scaled.status == .success)
        #expect(
            scaled.image.width() == 32 && scaled.image.hasGainmap(), "a downscaled decode keeps it")
    }

    /// The right half's 8-bit sRGB code at each headroom: the base's at one,
    /// twice its light at two, four times at four and beyond, while the
    /// left half stays the base.
    @Test @MainActor func gpuHeadless_aGainMapBrightensToTheCanvasHeadroom() throws {
        func code(_ linear: Double) -> Int {
            let encoded =
                linear <= 0.0031308 ? 12.92 * linear : 1.055 * pow(linear, 1 / 2.4) - 0.055
            return Int((encoded * 255).rounded())
        }
        let base = pow((128.0 / 255 + 0.055) / 1.055, 2.4)
        for (headroom, boost) in [(1.0, 1.0), (2.0, 2.0), (4.0, 4.0), (8.0, 4.0)] {
            let pixels = try Self.draw(headroom: Float(headroom))
            let left = Int(pixels[(16 * 64 + 8) * 4])
            let right = Int(pixels[(16 * 64 + 56) * 4])
            #expect(abs(left - 128) <= 2, "headroom \(headroom): the left half is \(left)")
            #expect(
                abs(right - code(base * boost)) <= 2,
                "headroom \(headroom): the right half is \(right), not \(code(base * boost))")
        }
    }

    /// Paint showing a gain-mapped image renders at its output's headroom,
    /// and redraws when the headroom changes though the paint has not.
    @Test @MainActor func gpuHeadless_paintRedrawsItsGainMapAtTheOutputsHeadroom() throws {
        var tree = LayerTree()
        var publication = RenderPublication()
        var layer = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 64, h: 32))
        layer.initialContent = .paint(PaintContentHandle(raw: 9))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [layer]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        guard case .success = TransactionApplier.apply(transaction, to: &tree) else {
            Issue.record("the scene was rejected")
            return
        }
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "GainmapImageTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context, resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }
            let decoded = nucleus.skia.decodeEncodedImageMemory(Self.ultraHDR.span, 64, 32)
            let resolver = TestFrameResourceResolver()
            resolver.paintContents[PaintContentHandle(raw: 9)] = PaintContentStore.Content(
                commands: [PaintCommand(kind: .image, x: 0, y: 0, w: 64, h: 32, imageHandle: 88)],
                width: 64, height: 32)
            unsafe resolver.paintImages[88] = unsafe driver.recorder.makeTextureImage(decoded.image)

            @MainActor func rightHalf(headroom: Float, serial: UInt64) throws -> UInt8 {
                var target = RenderTarget(
                    outputId: 1, logicalRect: LogicalRect(x: 0, y: 0, width: 64, height: 32),
                    pixelSize: PixelSize(width: 64, height: 32),
                    scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())
                target.headroom = headroom
                let snapshot = publication.publish(&tree, revision: serial)
                let planned = driver.planFrame(
                    FrameDriver.FramePlanRequest(
                        snapshot: snapshot, damage: snapshot.damage, target: target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial, fullDamage: true)),
                    resolver: resolver)
                let surface = unsafe driver.recorder.makeOffscreenSurface(
                    64, 32, planned.contentRange.surfaceRange)
                _ = try unsafe requireValue(
                    driver.renderFrame(planned, scanout: surface, resolver: resolver) {
                        recording, _ in unsafe context.submitAsync(recording, serial)
                    },
                    "frame \(serial) failed")
                try requireTrue(
                    unsafe waitForGraphiteSerial(context: context, serial: serial),
                    "frame \(serial) did not complete")
                let pixels = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "frame \(serial) readback failed")
                return pixels[(16 * 64 + 56) * 4]
            }

            let sdr = try rightHalf(headroom: 1, serial: 1)
            let hdr = try rightHalf(headroom: 4, serial: 2)
            #expect(abs(Int(sdr) - 128) <= 2, "at headroom 1 the right half is \(sdr)")
            #expect(abs(Int(hdr) - 239) <= 2, "at headroom 4 the right half is \(hdr)")
        }
    }

    private static func draw(headroom: Float) throws -> [UInt8] {
        var result: [UInt8] = []
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "GainmapImageTests"
        ) { _, context, recorder in
            let decoded = nucleus.skia.decodeEncodedImageMemory(ultraHDR.span, 64, 32)
            let image = unsafe recorder.makeTextureImage(decoded.image)
            try requireTrue(
                unsafe image.isValid() && image.hasGainmap(), "the image did not upload")
            let target = unsafe recorder.makeOffscreenSurface(
                64, 32, nucleus.skia.SurfaceRange.extended)
            let canvas = unsafe target.getCanvas()
            unsafe canvas.setHeadroom(headroom)
            var dst = nucleus.skia.RectF()
            dst.width = 64
            dst.height = 32
            var paint = nucleus.skia.Paint()
            paint.blend = .src
            unsafe canvas.drawImageRect(image, nucleus.skia.RectF(), dst, paint)
            try requireTrue(
                unsafe submitGraphiteAndWait(
                    context: context, recording: recorder.snapRecording(), serial: 1),
                "the frame did not complete")
            result = try requireValue(
                unsafe readGraphiteSurfaceRGBA(context: context, surface: target), "readback failed"
            )
        }
        return result
    }
}
