@testable import FrameExecution
import BitmeadowGraphics
import RenderModel
import Testing
import VulkanC

/// The final pass's shader writes what `FinalPassParameters.evaluate` says of
/// the same steps, and the images it repairs keep nothing of earlier frames.
@Suite struct FinalPassTests {
    static let sRGB8 = OutputColorPipeline(color: .sRGBDefault, targetBits: 8)

    private static func display(
        _ primaries: DisplayPrimaries, _ transfer: OutputTransferFunction = .sRGB,
        lut: OutputColorLUT? = nil
    ) -> OutputColorState {
        OutputColorState(
            source: .edid, primaries: primaries, transfer: transfer,
            luminance: .sRGBReference, lut: lut)
    }

    /// A 600 cd/m² HDR10 display with SDR white at 203 cd/m².
    private static let hdr10 = OutputColorState(
        hdrFacts: DisplayColorFacts(
            primaries: .displayP3, supportsPQ: true, supportsBT2020: true,
            desiredMaxLuminance: 600, desiredMaxFrameAverageLuminance: 400,
            desiredMinLuminance: 0.05, colorspaces: ["Default", "BT2020_RGB"],
            acceptsHDRMetadata: true),
        sdrWhite: 203)!

    /// What the final pass writes for `pixels` (RGB triples, `width` wide)
    /// through `pipeline`, read back as 8-bit RGBA.
    @MainActor
    private static func run(
        _ pipeline: OutputColorPipeline, width: Int, height: Int, pixels: [SIMD3<Float>]
    ) throws -> [UInt8] {
        // The output is a square, of which they fill the first rows.
        let side = max(width, height)
        var bytes = pixels.flatMap { pixel in
            [Float16(pixel.x), Float16(pixel.y), Float16(pixel.z), 1].flatMap {
                [UInt8(truncatingIfNeeded: $0.bitPattern), UInt8($0.bitPattern >> 8)]
            }
        }
        bytes += Array(repeating: 0, count: side * side * 8 - bytes.count)
        var result: [UInt8] = []
        try withNativeFrames(Transaction(contextId: compositorContextId), side: UInt32(side)) {
            frames in
            frames.pipeline = pipeline
            let composed = try frames.composer.makeImage(
                width: Int32(side), height: Int32(side), format: VK_FORMAT_R16G16B16A16_SFLOAT,
                pixels: bytes)
            result = Array(
                try frames.pixels(of: frames.converted(composed)).prefix(width * height * 4))
        }
        return result
    }

    /// Each pixel's written values against the reference, before dithering:
    /// within the dither's half step, the rounding's half step, and
    /// half-float table precision, and on average within half a step.
    private static func expectMatches(
        _ written: [UInt8], _ pixels: [SIMD3<Float>], _ pipeline: OutputColorPipeline,
        tolerance: Float = 1.1
    ) {
        let parameters = FinalPassParameters(pipeline)
        var total: Float = 0
        defer {
            let mean = total / Float(pixels.count * 3)
            #expect(mean < 0.45, "the mean error is \(mean) steps")
        }
        for (index, pixel) in pixels.enumerated() {
            let expected = parameters.evaluate(pixel) * 255
            let got = SIMD3(
                Float(written[index * 4]), Float(written[index * 4 + 1]),
                Float(written[index * 4 + 2]))
            let difference: SIMD3<Float> = got - expected
            let error = max(abs(difference.x), abs(difference.y), abs(difference.z))
            total += abs(difference.x) + abs(difference.y) + abs(difference.z)
            #expect(
                error <= tolerance, "pixel \(index) \(pixel): wrote \(got), expected \(expected)")
            if error > tolerance { return }
        }
    }

    /// On an sRGB display every 8-bit code comes back within one step.
    @Test @MainActor func gpuHeadless_anSRGBDisplaysFinalPassIsTheIdentity() throws {
        var pixels: [SIMD3<Float>] = (0..<256).map { SIMD3(repeating: Float($0) / 255) }
        pixels += (0..<256).map { SIMD3(Float($0) / 255, Float(255 - $0) / 255, 0.5) }
        let written = try Self.run(Self.sRGB8, width: 256, height: 2, pixels: pixels)
        for (index, pixel) in pixels.enumerated() {
            let code: [Int] = [pixel.x, pixel.y, pixel.z].map { Int(($0 * 255).rounded()) }
            for channel in 0..<3 {
                let difference = abs(Int(written[index * 4 + channel]) - code[channel])
                #expect(difference <= 1, "pixel \(index) channel \(channel)")
                if difference > 1 { return }
            }
        }
    }

    /// The shader agrees with the reference on a Display P3 display, a
    /// gamma 2.2 display with night light, and a LUT profile's cube.
    @Test @MainActor func gpuHeadless_theShaderAgreesWithTheReference() throws {
        var pixels: [SIMD3<Float>] = []
        var seed: UInt32 = 12345
        func next() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed >> 8) / Float(1 << 24)
        }
        for _ in 0..<512 { pixels.append(SIMD3(next(), next(), next()) * 1.2 - 0.1) }
        // A cube that is no simple curve: each channel is a mix of the inputs.
        let size = 17
        var cube: [Float] = []
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let (x, y, z) = (
                        Float(r) / Float(size - 1), Float(g) / Float(size - 1),
                        Float(b) / Float(size - 1)
                    )
                    cube += [0.8 * x + 0.2 * y * y, y * (0.5 + 0.5 * z), z * z]
                }
            }
        }
        let pipelines = [
            OutputColorPipeline(color: Self.display(.displayP3), targetBits: 8),
            OutputColorPipeline(
                color: Self.display(.sRGB, .gamma(2.2)), nightLightKelvin: 4000, targetBits: 8),
            OutputColorPipeline(
                color: Self.display(.sRGB, lut: OutputColorLUT(size: size, values: cube)),
                targetBits: 8),
        ]
        for pipeline in pipelines {
            let written = try Self.run(pipeline, width: 64, height: 8, pixels: pixels)
            Self.expectMatches(written, pixels, pipeline)
        }
        // HDR10 through highlights far past the display's peak.
        let highlights = pixels.map { $0 * 2.6 }
        let hdr = OutputColorPipeline(color: Self.hdr10, targetBits: 8)
        let written = try Self.run(hdr, width: 64, height: 8, pixels: highlights)
        Self.expectMatches(written, highlights, hdr)
    }

    /// A shallow gradient dithers: each 16 × 16 block averages to the
    /// gradient's own value, well inside the half step that quantizing
    /// without dither leaves.
    @Test @MainActor func gpuHeadless_aShallowGradientDithersToItsValue() throws {
        let (width, height) = (512, 64)
        var pixels: [SIMD3<Float>] = []
        for _ in 0..<height {
            for x in 0..<width {
                pixels.append(SIMD3(repeating: 0.2 + 0.03 * Float(x) / Float(width - 1)))
            }
        }
        let written = try Self.run(Self.sRGB8, width: width, height: height, pixels: pixels)
        var worst: Float = 0
        for blockY in stride(from: 0, to: height, by: 16) {
            for blockX in stride(from: 0, to: width, by: 16) {
                var sum: Float = 0
                var truth: Float = 0
                for y in blockY..<blockY + 16 {
                    for x in blockX..<blockX + 16 {
                        sum += Float(written[(y * width + x) * 4])
                        truth += pixels[y * width + x].x * 255
                    }
                }
                worst = max(worst, abs(sum - truth) / 256)
            }
        }
        #expect(worst < 0.2, "the worst block is \(worst) steps from its value")
        // Without dither a block would sit up to half a step off; dithering
        // spreads each row across neighboring codes.
        let row = Array(stride(from: 0, to: width * 4, by: 4).map { written[$0] })
        #expect(Set(row[0..<32]).count >= 2)
    }

    /// A gamma ramp reaches the GPU as the last stage.
    @Test @MainActor func gpuHeadless_aGammaRampInvertsTheOutput() throws {
        let size = OutputGammaRamp.size
        let inverse = (0..<size).map { UInt16(65535 - $0 * 65535 / (size - 1)) }
        let pipeline = OutputColorPipeline(
            color: .sRGBDefault,
            gammaRamp: OutputGammaRamp(red: inverse, green: inverse, blue: inverse),
            targetBits: 8)
        let pixels: [SIMD3<Float>] = (0..<64).map { SIMD3(repeating: Float($0) / 63) }
        let written = try Self.run(pipeline, width: 64, height: 1, pixels: pixels)
        Self.expectMatches(written, pixels, pipeline)
    }

    /// An output its final pass converts composes in half-float, and a frame
    /// that changes nothing there is still nothing new: neither recorded nor
    /// presented.
    @Test @MainActor func gpuHeadless_anUnchangedFrameThroughTheFinalPassDrawsNothingNew() throws {
        try withNativeFrames(Self.fill(Color(0.9, 0.5, 0.1, 1)), side: 64) { frames in
            frames.pipeline = Self.sRGB8
            let first = frames.prepare()
            #expect(first.contentRange == .standard && first.compositionRange == .extended)
            _ = try frames.render(first, into: frames.makeImage())
            frames.answer()
            try frames.edit(Transaction(contextId: compositorContextId))
            #expect(frames.prepare().drawsNothingNew)
        }
    }

    /// One color, 64 points square.
    private static func fill(_ color: Color) -> Transaction {
        var layer = FrameDriverTests.layer(1, x: 0, y: 0, w: 64, h: 64)
        layer.visualStyle = VisualStyle(backgroundColor: color)
        var scene = Transaction(contextId: compositorContextId)
        scene.created = [layer]
        scene.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        return scene
    }

    /// A pointer the frame draws itself shows where it is and leaves nothing
    /// where it was, in an image repaired frame after frame, whether or not
    /// the output's colors are converted.
    @Test(arguments: [false, true])
    @MainActor func gpuHeadless_aMovingPointerLeavesNoTrace(converts: Bool) throws {
        let side: Int32 = 64
        let background: [Float] = [204, 102, 51]
        try withNativeFrames(Self.fill(Color(0.8, 0.4, 0.2, 1)), side: UInt32(side)) { frames in
            frames.pipeline = converts ? Self.sRGB8 : nil
            let history = FinalPassHistory()
            let image = try frames.makeImage()
            var full: [Bool] = []
            // Overlapping its last place, far from it, over an edge, and gone.
            let places: [(Int32, Int32)?] = [(10, 10), (14, 12), (40, 45), (58, -4), nil]
            for (index, place) in places.enumerated() {
                if index > 0 { try frames.edit(Transaction(contextId: compositorContextId)) }
                // Half-transparent and premultiplied: 32, 96 and 16.
                let pointer = place.map { RepairPixelTests.arrow($0.0, $0.1) }
                let frame = frames.prepare(cursor: pointer)
                full.append(frame.damage.full)
                _ = try frames.render(frame, into: image, history: history)
                frames.answer()
                let shown = try frames.pixels(of: image)
                var wrong = 0
                for y in 0..<side {
                    for x in 0..<side {
                        let covered =
                            place.map { x >= $0.0 && x < $0.0 + 12 && y >= $0.1 && y < $0.1 + 12 }
                            ?? false
                        for channel in 0..<3 {
                            let over: Float = [32, 96, 16][channel]
                            let expected =
                                covered
                                ? over + background[channel] * (1 - 128.0 / 255)
                                : background[channel]
                            let value = Float(shown[Int(y * side + x) * 4 + channel])
                            if abs(value - expected) > 2 { wrong += 1 }
                        }
                    }
                }
                #expect(wrong == 0, "pointer \(index) left \(wrong) channels wrong")
            }
            #expect(full == [true, false, false, false, false])
        }
    }
}
