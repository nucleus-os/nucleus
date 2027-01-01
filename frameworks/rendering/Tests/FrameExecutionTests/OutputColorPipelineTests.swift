import BitmeadowGraphics
import Testing

@testable import FrameExecution

/// The final pass converts an output's extended-sRGB composition into what
/// its display is sent. The steps are checked against published values; the
/// shaders and planes that run them are checked against `evaluate`.
@Suite struct OutputColorPipelineTests {
    private static let sRGB8 = OutputColorPipeline(color: .sRGBDefault, targetBits: 8)

    @Test func anSRGBDisplayIsTheIdentity() {
        let parameters = FinalPassParameters(Self.sRGB8)
        #expect(parameters.isIdentity)
        for value: Float in [0, 0.02, 0.2, 0.5, 0.8, 1] {
            let out = parameters.evaluate(SIMD3(repeating: value))
            #expect(abs(out.x - value) < 1e-4 && abs(out.z - value) < 1e-4, "\(value) → \(out)")
        }
        #expect(Self.sRGB8.preservesSRGB)
    }

    /// sRGB red on a Display P3 display is P3's (0.9175, 0.2003, 0.1386),
    /// the published conversion, not P3's own red.
    @Test func sRGBRedOnADisplayP3DisplayLandsOnSRGBRed() {
        let display = OutputColorState(
            source: .edid, primaries: .displayP3, transfer: .sRGB, luminance: .sRGBReference)
        let parameters = FinalPassParameters(OutputColorPipeline(color: display, targetBits: 8))
        #expect(!parameters.isIdentity)
        let red = parameters.evaluate(SIMD3(1, 0, 0))
        #expect(abs(red.x - 0.9175) < 2e-3 && abs(red.y - 0.2003) < 2e-3, "\(red)")
        #expect(abs(red.z - 0.1386) < 2e-3, "\(red)")
        let white = parameters.evaluate(SIMD3(1, 1, 1))
        #expect(abs(white.x - 1) < 1e-4 && abs(white.y - 1) < 1e-4 && abs(white.z - 1) < 1e-4)
    }

    /// A color beyond the display clips: negatives to zero, and a color above
    /// one down along its own hue.
    @Test func colorsBeyondTheDisplayClipKeepingTheirHue() {
        let parameters = FinalPassParameters(Self.sRGB8)
        let bright = parameters.evaluate(SIMD3(1.2, 0.6, -0.1))
        #expect(abs(bright.x - 1) < 1e-4 && bright.z == 0)
        let linearRatio = ColorMath.decodeSRGB(bright.y)
        let expected = ColorMath.decodeSRGB(0.6) / ColorMath.decodeSRGB(1.2)
        #expect(abs(linearRatio - expected) < 1e-3)
    }

    /// The extended-sRGB value whose linear light is `linear`.
    private static func extended(_ linear: Float) -> Float { ColorMath.encodeSRGB(linear) }

    /// In HDR10 the working space's one is SDR white: white lands on the PQ
    /// code of 203 cd/m², an SDR gray on the PQ code of its share of that,
    /// and a highlight below the knee on the PQ code of its own luminance.
    /// A highlight far beyond the display rolls off onto its peak.
    @Test func hdr10PutsSDRWhiteAndHighlightsOnTheirPQCodes() throws {
        // A 600 cd/m² display with SDR white at 203 cd/m².
        let state = try #require(
            OutputColorState(
                hdrFacts: DisplayColorFacts(
                    primaries: .displayP3, supportsPQ: true, supportsBT2020: true,
                    desiredMaxLuminance: 600, desiredMaxFrameAverageLuminance: 400,
                    desiredMinLuminance: 0.05, colorspaces: ["Default", "BT2020_RGB"],
                    acceptsHDRMetadata: true),
                sdrWhite: 203))
        #expect(state.hdr != nil && state.primaries == .bt2020 && state.headroom > 2.9)
        let parameters = FinalPassParameters(OutputColorPipeline(color: state, targetBits: 10))
        #expect(!parameters.isIdentity)
        func pq(_ nits: Float) -> Float { ColorMath.encodePQ(nits / 10_000) }
        let white = parameters.evaluate(SIMD3(repeating: 1))
        #expect(abs(white.x - pq(203)) < 1e-3 && abs(white.z - pq(203)) < 1e-3, "\(white)")
        let gray = parameters.evaluate(SIMD3(repeating: 0.5))
        let grayNits = ColorMath.decodeSRGB(0.5) * 203
        #expect(abs(gray.y - pq(grayNits)) < 1e-3, "\(gray)")
        let highlight = parameters.evaluate(SIMD3(repeating: Self.extended(2)))
        #expect(abs(highlight.y - pq(406)) < 1e-3, "\(highlight)")
        let beyond = parameters.evaluate(SIMD3(repeating: Self.extended(50)))
        #expect(abs(beyond.y - pq(600)) < 1e-3, "\(beyond)")
        // The roll-off keeps a highlight's hue and stays below the peak.
        let reddish = parameters.evaluate(SIMD3(Self.extended(2.8), Self.extended(1.4), 0))
        #expect(reddish.x < pq(600) && reddish.x > pq(406) && reddish.y < reddish.x)
    }

    /// SDR white follows the configuration, and an output that cannot run
    /// HDR10 has no HDR state.
    @Test func hdr10FollowsSDRWhiteAndNeedsTheDisplaysSupport() throws {
        let dim = try #require(
            OutputColorState(
                hdrFacts: DisplayColorFacts(
                    supportsPQ: true, supportsBT2020: true, colorspaces: ["BT2020_RGB"],
                    acceptsHDRMetadata: true),
                sdrWhite: 120))
        // Without a peak in its EDID a display is taken to reach 1000 cd/m².
        #expect(dim.luminance.referenceWhite == 120 && dim.luminance.maximum == 1_000)
        let white = FinalPassParameters(OutputColorPipeline(color: dim, targetBits: 10))
            .evaluate(SIMD3(repeating: 1))
        #expect(abs(white.x - ColorMath.encodePQ(0.012)) < 1e-3, "\(white)")
        #expect(
            OutputColorState(
                hdrFacts: DisplayColorFacts(supportsPQ: true, supportsBT2020: true),
                sdrWhite: 203) == nil)
    }

    /// Night light at daylight changes nothing; lower, it keeps the
    /// brightest channel at full and lowers blue most.
    @Test func nightLightWarmsWhite() {
        let daylight = FinalPassParameters(
            OutputColorPipeline(color: .sRGBDefault, nightLightKelvin: 6500, targetBits: 8))
        #expect(daylight.isIdentity)
        let warm = FinalPassParameters(
            OutputColorPipeline(color: .sRGBDefault, nightLightKelvin: 3400, targetBits: 8))
        let white = warm.evaluate(SIMD3(1, 1, 1))
        #expect(abs(white.x - 1) < 1e-4 && white.y < 0.95 && white.z < white.y, "\(white)")
        #expect(
            !OutputColorPipeline(color: .sRGBDefault, nightLightKelvin: 3400, targetBits: 8)
                .preservesSRGB)
    }

    /// A gamma ramp is the last stage: an inverting ramp inverts what the
    /// display would have been sent.
    @Test func aGammaRampIsTheLastStage() {
        let size = OutputGammaRamp.size
        let inverse = (0..<size).map { UInt16(65535 - $0 * 65535 / (size - 1)) }
        let parameters = FinalPassParameters(
            OutputColorPipeline(
                color: .sRGBDefault,
                gammaRamp: OutputGammaRamp(red: inverse, green: inverse, blue: inverse),
                targetBits: 8))
        #expect(!parameters.isIdentity)
        let out = parameters.evaluate(SIMD3(repeating: 0.25))
        #expect(abs(out.x - 0.75) < 2e-3, "\(out)")
    }
}
