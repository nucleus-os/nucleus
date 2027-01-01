import BitmeadowGraphics
import Testing

@testable import CompositorRendererLinux
@testable import FrameExecution

@Suite struct LinearCursorTests {
    private static let conversion = PlaneColorConversion(
        from: .sRGB,
        to: OutputColorPipeline(
            color: OutputColorState(
                source: .edid, primaries: .sRGB, transfer: .gamma(2.2),
                luminance: .sRGBReference, lut: nil),
            targetBits: 10))!

    /// An 8 by 8 image, `pixel` giving each premultiplied BGRA value.
    private static func image(_ pixel: (Int, Int) -> [UInt8]) -> [UInt8] {
        (0..<64).flatMap { pixel($0 % 8, $0 / 8) }
    }

    private static func converted(_ image: [UInt8]) -> [UInt8]? {
        LinearCursor.pixels(image, width: 8, height: 8, with: conversion)
    }

    /// The largest difference, of 255 steps, between the converted pixel and
    /// the frame's blending of `source` over the grays.
    private static func error(
        _ converted: ArraySlice<UInt8>, _ source: [UInt8], over grays: [Double]
    ) -> Double {
        let pixel = Array(converted)
        var largest = 0.0
        for gray in grays {
            let behind = conversion.displayLinear(SIMD3(repeating: gray))
            for channel in 0..<3 {
                let through = 1 - Double(pixel[3]) / 255
                let shown = conversion.encode(
                    Double(pixel[2 - channel]) / 255 + behind[channel] * through, channel: channel)
                let blended =
                    Double(source[2 - channel]) / 255 + gray * (1 - Double(source[3]) / 255)
                let linear = conversion.displayLinear(SIMD3(repeating: min(blended, 1)))
                let expected = conversion.encode(linear[channel], channel: channel)
                largest = max(largest, abs(shown - expected) * 255)
            }
        }
        return largest
    }

    @Test func opaqueAndClearPixelsKeepTheirColor() throws {
        let colors: [[UInt8]] = [
            [0, 0, 0, 255], [255, 255, 255, 255], [40, 90, 200, 255], [0, 0, 0, 0],
        ]
        let shown = try #require(Self.converted(Self.image { x, _ in colors[x / 2] }))
        for (index, color) in colors.enumerated() {
            let pixel = shown[(index * 8)..<(index * 8 + 4)]
            #expect(pixel.last == color[3])
            #expect(Self.error(pixel, color, over: [0, 0.5, 1]) <= 4)
        }
    }

    /// A shadow as wide as the image darkens every gray nearly as a frame's
    /// does. The difference, from sRGB's linear segment near black, grows
    /// with its opacity.
    @Test(arguments: [(26, 2), (77, 4), (128, 6), (204, 8)] as [(UInt8, Double)])
    func aShadowDarkensAsInAFrame(_ alpha: UInt8, _ steps: Double) throws {
        let source: [UInt8] = [0, 0, 0, alpha]
        let shown = try #require(Self.converted(Self.image { _, _ in source }))
        let grays = (1...10).map { Double($0) / 10 }
        #expect(Self.error(shown[0..<4], source, over: grays) <= steps)
        // Its coverage grows, since linear light would show it lighter.
        #expect(shown[3] > alpha)
    }

    /// A white outline's soft edge is right over black and white, and stays
    /// on the plane. A translucent area would show wrongly over gray, so a
    /// frame draws it.
    @Test func onlyAnEdgeMayBeOff() throws {
        let soft: [UInt8] = [128, 128, 128, 128]
        let edge = Self.image { x, _ in
            x < 3 ? [255, 255, 255, 255] : x < 5 ? soft : [0, 0, 0, 0]
        }
        let shown = try #require(Self.converted(edge))
        #expect(Self.error(shown[12..<16], soft, over: [0, 1]) <= 2)
        #expect(Self.converted(Self.image { _, _ in soft }) == nil)
    }
}
