import BitmeadowGraphics
import RenderModel
import Testing
import VulkanC

/// What the output's scale must not change: how far a material blurs, and
/// what an application drawn for another scale looks like.
@MainActor
@Suite struct ScaleIndependencePixelTests {
    private static let side: Float = 240
    /// Where the picture behind the material turns from dark to light.
    private static let edge: Float = 120

    /// A material over a picture of two halves.
    private static func scene() -> Transaction {
        func half(_ id: UInt64, x: Float, w: Float, shade: Float) -> LayerCreated {
            var half = FrameDriverTests.layer(id, x: x, y: 0, w: w, h: side)
            half.visualStyle = VisualStyle(
                backgroundColor: Color(r: shade, g: shade, b: shade, a: 1))
            return half
        }
        var material = FrameDriverTests.layer(3, x: 20, y: 20, w: 200, h: 80)
        material.backdropAttachment = BackdropAttachment(
            materialRole: .default, blendingMode: .behindWindow, state: .active,
            appearance: .auto, emphasized: false, mask: .none, shape: .rect((0, 0, 200, 80)))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [
            half(1, x: 0, w: side, shade: 0.2), half(2, x: edge, w: side - edge, shade: 0.8),
            material,
        ]
        transaction.inserted = (1...3).map { LayerInserted(nodeId: $0, parentId: 0, index: .max) }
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

    @Test func gpuHeadless_aMaterialBlursEquallyFarAtEveryScale() throws {
        try withNativeFrames(Self.scene(), side: UInt32(Self.side)) { frames in
            var rises: [Double] = []
            for scale in [1, 1.5, 2] {
                let side = Int(Double(Self.side) * scale)
                frames.resize(to: UInt32(side), scale: scale)
                let shown = try frames.show()
                // Inside the material, clear of its ends. Its rows show the same
                // but for its grain, which their mean leaves out.
                let columns = Int(40 * scale)..<Int(200 * scale)
                let rows = Int(30 * scale)..<Int(90 * scale)
                let mean = columns.map { x in
                    rows.reduce(0.0) { $0 + Double(shown[($1 * side + x) * 4]) }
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
    @Test(arguments: [false, true])
    func gpuHeadless_fineLinesShrinkToAnEvenTone(across: Bool) throws {
        let side = 320
        var client = FrameDriverTests.layer(1, x: 0, y: 0, w: Float(side), h: Float(side))
        client.initialContent = .external(ClientSurfaceID(raw: RepairPixelTests.client))
        var scene = Transaction(contextId: compositorContextId)
        scene.created = [client]
        scene.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        let lines = (0..<side).flatMap { y in
            (0..<side).flatMap { x -> [UInt8] in
                let shade: UInt8 = (across ? y : x).isMultiple(of: 2) ? 200 : 40
                return [shade, shade, shade, 255]
            }
        }
        try withNativeFrames(scene, side: UInt32(side)) { frames in
            frames.commit(
                try frames.composer.makeImage(
                    width: Int32(side), height: Int32(side), format: VK_FORMAT_R8G8B8A8_UNORM,
                    pixels: lines))
            /// The span of shades inside the image, and their mean, drawn from
            /// `ratio` pixels to a pixel.
            @MainActor func shades(shrunk ratio: Double) throws -> (span: Int, mean: Double) {
                let shown = Int((Double(side) / ratio).rounded())
                var update = LayerPropertyUpdate(nodeId: 1)
                update.bounds = Bounds(w: Float(shown), h: Float(shown))
                var change = Transaction(contextId: compositorContextId)
                change.propertyUpdates = [update]
                try frames.edit(change)
                let pixels = try frames.show()
                var (low, high, sum) = (255, 0, 0)
                for y in 4..<shown - 4 {
                    for x in 4..<shown - 4 {
                        let shade = Int(pixels[(y * side + x) * 4])
                        low = min(low, shade)
                        high = max(high, shade)
                        sum += shade
                    }
                }
                return (high - low, Double(sum) / Double((shown - 8) * (shown - 8)))
            }
            // As drawn, every line is there.
            #expect(try shades(shrunk: 1).span == 160)
            // An application at 2 on displays at 1.25, 1.5 and 1. A tent as
            // wide as the shrink leaves 18, 44 and no shades of the 160
            // between lines; linear filtering leaves 128 and 107 of the
            // first two.
            for (ratio, left) in [(2 / 1.25, 18), (2 / 1.5, 44), (2, 0)] {
                let shown = try shades(shrunk: ratio)
                #expect(
                    abs(shown.span - left) <= 3,
                    "\(shown.span) shades apart, shrunk \(ratio) times")
                #expect(abs(shown.mean - 120) < 3, "a mean of \(shown.mean), not 120")
            }
        }
    }
}
