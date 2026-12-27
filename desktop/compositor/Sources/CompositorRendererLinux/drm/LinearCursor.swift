internal import FrameExecution

/// A cursor image for a plane that blends in the display's linear light,
/// before the CRTC encodes, and has no color pipeline of its own.
///
/// A frame blends the cursor in encoded sRGB. Blending in linear light gives
/// other colors wherever a pixel is translucent, so each pixel's color and
/// coverage are chosen to come out right over black and over white. Over the
/// grays between, a black shadow then comes out a few steps dark, because
/// sRGB is close to a power law, and a light antialiased edge further off.
enum LinearCursor {
    /// How far a color may be off, of the 255 steps of an encoded channel.
    private static let tolerance = 8.0
    private static let backgrounds = [0.0, 0.5, 1.0]

    /// `pixels`, premultiplied sRGB in BGRA order, converted with
    /// `conversion`, which takes sRGB to the display; nil when the plane
    /// would show the image wrongly. An edge up to two pixels wide may be off,
    /// and an area may not.
    static func pixels(
        _ pixels: [UInt8], width: Int, height: Int, with conversion: PlaneColorConversion
    ) -> [UInt8]? {
        let count = width * height
        guard width > 0, height > 0, pixels.count >= count * 4 else { return nil }
        var converted = [UInt8](repeating: 0, count: count * 4)
        var isOff = [Bool](repeating: false, count: count)
        // A cursor has few colors.
        var known: [SIMD4<UInt8>: (pixel: SIMD4<UInt8>, isOff: Bool)] = [:]
        for index in 0..<count {
            let start = index * 4
            let source = SIMD4(
                pixels[start], pixels[start + 1], pixels[start + 2], pixels[start + 3])
            if source == .zero { continue }
            let result: (pixel: SIMD4<UInt8>, isOff: Bool)
            if let cached = known[source] {
                result = cached
            } else {
                result = convert(source, with: conversion)
                known[source] = result
            }
            for channel in 0..<4 { converted[start + channel] = result.pixel[channel] }
            isOff[index] = result.isOff
        }
        return hasArea(isOff, width: width, height: height) ? nil : converted
    }

    private static func convert(
        _ source: SIMD4<UInt8>, with conversion: PlaneColorConversion
    ) -> (pixel: SIMD4<UInt8>, isOff: Bool) {
        let color = SIMD3(Double(source.z), Double(source.y), Double(source.x)) / 255
        let uncovered = 1 - Double(source.w) / 255
        /// The sRGB color a frame shows over a gray, as display-linear light.
        func composed(over gray: Double) -> SIMD3<Double> {
            let encoded = color + SIMD3(repeating: uncovered * gray)
            return conversion.displayLinear(encoded.clamped(lowerBound: .zero, upperBound: .one))
        }
        let black = composed(over: 0)
        let white = composed(over: 1)
        let background = conversion.displayLinear(.one)
        // One coverage serves the three channels.
        let through = min(max((white - black).sum() / background.sum(), 0), 1)
        let code = (black * 255).rounded(.toNearestOrAwayFromZero)
            .clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 255))
        let throughCode = (through * 255).rounded()
        let isOff = backgrounds.contains { gray in
            let expected = composed(over: gray)
            let behind = conversion.displayLinear(SIMD3(repeating: gray))
            let shown = (code + behind * throughCode) / 255
            return (0..<3).contains { channel in
                abs(
                    conversion.encode(min(shown[channel], 1), channel: channel)
                        - conversion.encode(min(expected[channel], 1), channel: channel)) * 255
                    > tolerance
            }
        }
        return (
            SIMD4(UInt8(code.z), UInt8(code.y), UInt8(code.x), UInt8(255 - throughCode)), isOff
        )
    }

    /// Whether some block of three by three pixels is all off.
    private static func hasArea(_ isOff: [Bool], width: Int, height: Int) -> Bool {
        guard width >= 3, height >= 3 else { return isOff.contains(true) }
        for y in 0...(height - 3) {
            for x in 0...(width - 3)
            where (0..<9).allSatisfy({ isOff[(y + $0 / 3) * width + x + $0 % 3] }) {
                return true
            }
        }
        return false
    }
}
