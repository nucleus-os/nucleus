import FrameExecution
@testable import FramePlanning
import NucleusGraphics
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

/// What the output's scale must not change: how far a material blurs, and
/// what an application drawn for another scale looks like.
@Suite struct ScaleIndependencePixelTests {
    private static let size = (width: 240, height: 120)
    /// Where the picture behind the material turns from dark to light.
    private static let edge = 120

    /// A material over a picture of two halves.
    private static func scene() -> Transaction {
        let (width, height) = (Float(size.width), Float(size.height))
        var picture = FrameDriverTests.layer(1, x: 0, y: 0, w: width, h: height)
        picture.initialContent = .paint(PaintContentHandle(raw: 1))
        var material = FrameDriverTests.layer(2, x: 20, y: 20, w: 200, h: 80)
        material.backdropAttachment = BackdropAttachment(
            materialRole: .default, blendingMode: .behindWindow, state: .active,
            appearance: .auto, emphasized: false, mask: .none, shape: .rect((0, 0, 200, 80)))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [picture, material]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 0, index: 1),
        ]
        return transaction
    }

    /// How many points a row of pixels takes from a fifth of its rise to four
    /// fifths.
    private static func rise(of row: [Double], scale: Double) throws -> Double {
        let low = try #require(row.min())
        let high = try #require(row.max())
        try #require(high - low > 40, "the material hides the edge")
        func crossing(_ part: Double) throws -> Double {
            let level = low + (high - low) * part
            let after = try #require(row.firstIndex { $0 >= level })
            let before = max(after - 1, 0)
            let step = row[after] - row[before]
            return Double(before) + (step > 0 ? (level - row[before]) / step : 0)
        }
        return try (crossing(0.8) - crossing(0.2)) / scale
    }

    @Test @MainActor
    func gpuHeadless_aMaterialBlursEquallyFarAtEveryScale() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try store.ingest(Self.scene()).get()
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "ScaleIndependencePixelTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context, resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()), "no frame driver")
            defer { driver.shutdown() }
            let resolver = TestFrameResourceResolver()
            let (width, height) = (Float(Self.size.width), Float(Self.size.height))
            let dark = Color(r: 0.2, g: 0.2, b: 0.2, a: 1)
            let light = Color(r: 0.8, g: 0.8, b: 0.8, a: 1)
            resolver.paintContents[PaintContentHandle(raw: 1)] = .init(
                commands: [
                    PaintCommand(kind: .rect, x: 0, y: 0, w: width, h: height, color: dark),
                    PaintCommand(
                        kind: .rect, x: Float(Self.edge), y: 0, w: width - Float(Self.edge),
                        h: height, color: light),
                ], width: width, height: height)

            var rises: [Double] = []
            for (index, scale) in [1, 1.5, 2].enumerated() {
                let serial = UInt64(index + 1)
                let snapshot = try requireValue(store.publish(), "no room for the scene")
                store.markPresented()
                let pixels = (
                    width: Int(Double(Self.size.width) * scale),
                    height: Int(Double(Self.size.height) * scale)
                )
                let target = RenderTargetAssembly.make(
                    .init(
                        outputId: 1,
                        logicalRect: .init(
                            width: Double(Self.size.width), height: Double(Self.size.height)),
                        pixelSize: .init(
                            width: UInt32(pixels.width), height: UInt32(pixels.height)),
                        fractionalScale: scale))
                let surface = unsafe driver.recorder.makeOffscreenSurface(
                    Int32(pixels.width), Int32(pixels.height), .standard)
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
                driver.stores.accept(1)
                try requireTrue(
                    unsafe waitForGraphiteSerial(context: context, serial: serial),
                    "frame \(serial) did not complete")
                let shown = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "no readback")
                // Inside the material, clear of its ends. Its rows show the same
                // but for its grain, which their mean leaves out.
                let columns = Int(40 * scale)..<Int(200 * scale)
                let rows = Int(30 * scale)..<Int(90 * scale)
                let mean = columns.map { x in
                    rows.reduce(0.0) { $0 + Double(shown[($1 * pixels.width + x) * 4]) }
                        / Double(rows.count)
                }
                rises.append(try Self.rise(of: mean, scale: scale))
            }
            #expect(rises[0] > 5, "the edge is not blurred: \(rises)")
            for rise in rises {
                #expect(abs(rise - rises[0]) < rises[0] * 0.05, "blurred over \(rises) points")
            }
        }
    }

    /// Lines one pixel wide and one apart are an even gray once shrunk. A
    /// filter that skips pixels shows some of them and not others, in beats.
    @Test func gpuHeadless_fineLinesShrinkToAnEvenTone() throws {
        let side = 320
        func lines(across: Bool) -> [UInt8] {
            (0..<side).flatMap { y in
                (0..<side).flatMap { x -> [UInt8] in
                    let shade: UInt8 = (across ? y : x).isMultiple(of: 2) ? 200 : 40
                    return [shade, shade, shade, 255]
                }
            }
        }
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "ScaleIndependencePixelTests"
        ) { _, context, _ in
            var serial: UInt64 = 0
            /// The span of shades inside the image, and their mean, drawn from
            /// `shown` pixels to a pixel.
            func shades(across: Bool, shrunk ratio: Double) throws -> (span: Int, mean: Double) {
                serial += 1
                let recorder = unsafe context.makeRecorder()
                let decoded = nucleus.skia.makeRasterImageRGBA(
                    Int32(side), Int32(side), lines(across: across).span)
                let image = unsafe recorder.makeTextureImage(decoded)
                let shown = Int((Double(side) / ratio).rounded())
                let surface = unsafe recorder.makeOffscreenSurface(
                    Int32(shown), Int32(shown), .standard)
                let quad = TextureQuad(
                    role: .content, texture: PlanTextureHandle(raw: 1),
                    dst: PlanRect(x: 0, y: 0, w: Float(shown), h: Float(shown)),
                    src: PlanRect(x: 0, y: 0, w: Float(side), h: Float(side)), alpha: 1)
                _ = unsafe FramePlanRenderer.composite(
                    ops: [.textureQuad(quad)], onto: surface,
                    resolveTexture: { _ in unsafe image })
                try requireTrue(
                    unsafe submitGraphiteAndWait(
                        context: context, recording: recorder.snapRecording(), serial: serial),
                    "the lines were not drawn")
                let pixels = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "no readback")
                var low = 255
                var high = 0
                var sum = 0
                for y in 4..<shown - 4 {
                    for x in 4..<shown - 4 {
                        let shade = Int(pixels[(y * shown + x) * 4])
                        low = min(low, shade)
                        high = max(high, shade)
                        sum += shade
                    }
                }
                return (high - low, Double(sum) / Double((shown - 8) * (shown - 8)))
            }
            for across in [false, true] {
                // As drawn, every line is there.
                #expect(try shades(across: across, shrunk: 1).span == 160)
                // An application at 2 on displays at 1.25, 1.5 and 1. A tent as
                // wide as the shrink leaves 18, 44 and no shades of the 160
                // between lines; linear filtering leaves 128 and 107 of the
                // first two.
                for (ratio, left) in [(2 / 1.25, 18), (2 / 1.5, 44), (2, 0)] {
                    let shown = try shades(across: across, shrunk: ratio)
                    #expect(
                        abs(shown.span - left) <= 3,
                        "\(shown.span) shades apart, shrunk \(ratio) times")
                    #expect(abs(shown.mean - 120) < 3, "a mean of \(shown.mean), not 120")
                }
            }
        }
    }
}
