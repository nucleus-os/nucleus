import FrameExecution
import FramePlanning
import NucleusGraphics
internal import NucleusRendering
import NucleusTypography
import RenderModel
import SkiaGraphiteBridge
import Testing
import TextBackend

@testable import Renderer

/// A control's border and text on a display's pixels, at fractions of a point.
@MainActor
@Suite struct ControlPixelTests {
    private nonisolated static let side = 120

    /// A border one point wide, authored at a fraction, is the one, or two,
    /// whole pixels that a rectangle drawn in pixels gives.
    @Test func gpuHeadless_aLayersBorderIsWholePixelsAtEveryScale() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        let edge = BorderEdge(width: 1, color: .init(1, 1, 1, 1))
        var panel = FrameDriverTests.layer(1, x: 20.3, y: 14.7, w: 61.4, h: 40.6)
        panel.visualStyle = VisualStyle(
            borderTop: edge, borderRight: edge, borderBottom: edge, borderLeft: edge)
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [panel]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        try store.ingest(transaction).get()
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "ControlPixelTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context, resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()), "no frame driver")
            defer { driver.shutdown() }
            let resolver = TestFrameResourceResolver()
            for (index, scale) in [1, 1.25, 160.0 / 120, 1.5, 1.75, 2].enumerated() {
                let serial = UInt64(index + 1)
                let snapshot = try requireValue(store.publish(), "no room for the scene")
                store.markPresented()
                let pixels = Int((Double(Self.side) * scale).rounded())
                let target = RenderTargetAssembly.make(
                    .init(
                        outputId: 1,
                        logicalRect: .init(width: Double(Self.side), height: Double(Self.side)),
                        pixelSize: .init(width: UInt32(pixels), height: UInt32(pixels)),
                        fractionalScale: scale))
                let surface = unsafe driver.recorder.makeOffscreenSurface(
                    Int32(pixels), Int32(pixels), .standard)
                let frame = driver.prepare(
                    FramePlanRequest(
                        snapshot: snapshot, damage: snapshot.damage, target: target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial, fullDamage: true)),
                    content: resolver)
                let result = try unsafe requireValue(
                    driver.render(frame, into: surface, resolver: resolver) { recording, _ in
                        unsafe context.submitAsync(recording, serial)
                    }, "frame \(serial) failed")
                try requireTrue(result.submitted, "frame \(serial) was not submitted")
                driver.commitSubmittedSnapshot(output: 1)
                try requireTrue(
                    unsafe waitForGraphiteSerial(context: context, serial: serial),
                    "frame \(serial) did not complete")
                let shown = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "no readback")

                func nearest(_ points: Double) -> Int { Int((points * scale).rounded()) }
                let (left, top) = (nearest(20.3), nearest(14.7))
                let (right, bottom) = (nearest(20.3 + 61.4), nearest(14.7 + 40.6))
                let width = max(nearest(1), 1)
                var wrong = 0
                for y in 0..<pixels {
                    for x in 0..<pixels {
                        let within = (left..<right).contains(x) && (top..<bottom).contains(y)
                        let inside =
                            (left + width..<right - width).contains(x)
                            && (top + width..<bottom - width).contains(y)
                        let expected = within && !inside ? 255 : 0
                        if abs(Int(shown[(y * pixels + x) * 4]) - expected) > 2 { wrong += 1 }
                    }
                }
                #expect(wrong == 0, "\(wrong) pixels at \(scale)")
            }
        }
    }

    /// Letters that stand on their baseline end on a whole pixel, wherever
    /// the text is placed: their stems are as dark in the last row as above.
    @Test(arguments: [1, 1.25, Float(160) / 120, 1.5, 1.75, 2])
    func textStandsOnAWholePixel(scale: Float) throws {
        let texts = TextSystem()
        try requireTrue(SkiaTextLayoutBackend.install(in: texts), "no text backend")
        let layout = try requireValue(
            SkiaTextLayoutBackend().createLayout(
                AttributedText(runs: [TextRun(text: "HHHH", font: Font(pointSize: 13))]),
                containerWidth: 100, paragraphStyle: ParagraphStyle(), scale: 1), "no layout")
        defer { SkiaTextLayoutBackend().releaseLayout(layout.handle) }
        let pixels = Int(Float(Self.side) * scale)
        for offset in stride(from: Float(4), to: 8, by: 0.37) {
            let surface = unsafe nucleus.skia.makeRasterSurface(Int32(pixels), Int32(pixels))
            var white = nucleus.skia.Color()
            (white.r, white.g, white.b, white.a) = (1, 1, 1, 1)
            unsafe surface.getCanvas().clear(white)
            var words = PaintCommand(kind: .textLayout, x: 4, y: offset, w: 100, h: 18)
            words.color = Color(r: 0, g: 0, b: 0, a: 1)
            words.textLayoutHandle = layout.handle.rawValue
            words.overridesForeground = true
            unsafe PaintRasterizer.draw(
                commands: [words], payload: [], onto: surface.getCanvas(), scaleX: scale,
                scaleY: scale, resolveImage: { _ in nil }, resolveEffect: { _ in nil })
            var shown = [UInt8](repeating: 0, count: pixels * pixels * 4)
            var span = shown.mutableSpan
            let read = unsafe surface.readPixelsRGBA(&span, Int32(pixels * 4))
            try requireTrue(read, "no readback")
            let ink = (0..<pixels).map { y in
                (0..<pixels).reduce(0) { $0 + 255 - Int(shown[(y * pixels + $1) * 4]) }
            }
            let last = try #require(ink.lastIndex { $0 > 0 })
            #expect(
                Double(ink[last]) > Double(ink[last - 2]) * 0.95,
                "at \(offset): \(ink[(last - 3)...last])")
        }
    }
}
