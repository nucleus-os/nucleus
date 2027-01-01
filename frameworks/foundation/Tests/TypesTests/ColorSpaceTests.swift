import BitmeadowGraphics
import Testing

/// Colors convert into extended sRGB once, keep out-of-gamut values as
/// components beyond `0...1`, and leave sRGB values exactly as they are.
struct ColorSpaceTests {
    /// One step of a 16-bit encoding of `0...1`.
    let step: Float = 1 / 65_535

    @Test func sRGBComponentsAreStoredExactly() {
        for value: Float in [0, 0.001, 0.04045, 0.18, 0.5, 0.735, 1] {
            let color = Color(value, 1 - value, value / 2, 0.5)
            #expect(color.r == value && color.g == 1 - value && color.b == value / 2)
            #expect(color.a == 0.5)
        }
    }

    @Test func boundedSpacesClampTheirInputsAndExtendedSpacesKeepThem() {
        #expect(Color(1.5, -0.25, 0.5, 2) == Color(1, 0, 0.5, 1))
        let extended = Color(1.5, -0.25, 0.5, 2, in: .extendedSRGB)
        #expect(extended.r == 1.5 && extended.g == -0.25 && extended.a == 1)
        #expect(extended.isExtended)
        #expect(!Color(1, 0, 0.5, 1).isExtended)
        #expect(Color(.nan, .infinity, 0.5, .nan, in: .extendedSRGB) == Color(0, 0, 0.5, 0))
    }

    @Test func displayP3RedIsOutsideSRGBAndRoundTrips() {
        let red = Color(1, 0, 0, 1, in: .displayP3)
        // P3's red primary lies outside sRGB: more than full sRGB red, with
        // negative green and blue.
        #expect(red.r > 1 && red.g < 0 && red.b < 0)
        #expect(red.isExtended)
        // Published reference value: P3 red is about (1.0931, -0.2267, -0.1501)
        // in extended sRGB.
        #expect(abs(red.r - 1.0931) < 0.001)
        #expect(abs(red.g + 0.2267) < 0.001)
        #expect(abs(red.b + 0.1501) < 0.001)
        for components: (Float, Float, Float) in [
            (1, 0, 0), (0, 1, 0), (0.25, 0.5, 0.75), (1, 1, 1), (0, 0, 0),
        ] {
            let color = Color(components.0, components.1, components.2, 1, in: .displayP3)
            let back = color.components(in: .displayP3)
            #expect(abs(back.r - components.0) <= step)
            #expect(abs(back.g - components.1) <= step)
            #expect(abs(back.b - components.2) <= step)
        }
    }

    @Test func whiteAndGreyAreTheSameInEverySpace() {
        for space in [ColorSpace.sRGB, .displayP3, .rec2020, .extendedSRGB] {
            let white = Color(1, 1, 1, 1, in: space)
            #expect(
                abs(white.r - 1) <= step && abs(white.g - 1) <= step && abs(white.b - 1) <= step)
        }
        let grey = Color(0.5, 0.5, 0.5, 1, in: .displayP3)
        #expect(abs(grey.r - 0.5) <= step && abs(grey.g - 0.5) <= step && abs(grey.b - 0.5) <= step)
    }

    @Test func linearComponentsEncodeWithTheSRGBCurve() {
        let color = Color(0.214041, 0, 1, 1, in: .extendedLinearSRGB)
        #expect(abs(color.r - 0.5) <= step)
        #expect(color.g == 0 && abs(color.b - 1) <= step)
        // Sign-symmetric below zero.
        let negative = Color(-0.214041, 0, 0, 1, in: .extendedLinearSRGB)
        #expect(abs(negative.r + 0.5) <= step)
        #expect(abs(negative.components(in: .extendedLinearSRGB).r + 0.214041) <= step)
    }

    @Test func rec2020GreenIsFarOutsideSRGB() {
        let green = Color(0, 1, 0, 1, in: .rec2020)
        #expect(green.r < -0.5 && green.g > 1 && green.b < 0)
        let back = green.components(in: .rec2020)
        #expect(abs(back.r) <= step && abs(back.g - 1) <= step && abs(back.b) <= step)
    }

    @Test func opacityKeepsExtendedComponents() {
        let red = Color(1, 0, 0, 1, in: .displayP3)
        let faded = red.opacity(0.25)
        #expect(faded.r == red.r && faded.g == red.g && faded.a == 0.25)
    }
}
