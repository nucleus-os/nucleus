import EncodedImageTestSupport
import Glibc
import SkiaGraphiteBridge
import Testing

/// An image with a gain map renders at the headroom of the canvas it draws
/// on: its SDR base at one, brightened by the gain map up to its capacity.
@Suite struct GainmapImageTests {
    /// The Ultra HDR image: sRGB gray 128 (linear 0.2158), its right half
    /// brightened up to four times.
    private static let ultraHDR = TestUltraHDR.encode(
        width: 64, height: 32, gray: 128, boostStops: 2)

    @Test func anUltraHDRImageDecodesWithItsGainMap() throws {
        let decoded = bitmeadow.skia.decodeEncodedImageMemory(Self.ultraHDR.span, 64, 32)
        try #require(decoded.status == .success)
        #expect(decoded.image.hasGainmap())
        #expect(decoded.image.pixelStorageBytes() > 64 * 32 * 4)
        #expect(decoded.image.isExtendedRange())

        let plain = TestJPEG.encode(width: 16, height: 16, value: { _, _ in 128 })
        let sdr = bitmeadow.skia.decodeEncodedImageMemory(plain.span, 16, 16)
        try #require(sdr.status == .success)
        #expect(!sdr.image.hasGainmap())
        #expect(sdr.image.pixelStorageBytes() == 16 * 16 * 4)

        let scaled = bitmeadow.skia.decodeEncodedImageMemory(Self.ultraHDR.span, 32, 16)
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

    private static func draw(headroom: Float) throws -> [UInt8] {
        var result: [UInt8] = []
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "GainmapImageTests"
        ) { _, context, recorder in
            let decoded = bitmeadow.skia.decodeEncodedImageMemory(ultraHDR.span, 64, 32)
            let image = unsafe recorder.makeTextureImage(decoded.image)
            try requireTrue(
                unsafe image.isValid() && image.hasGainmap(), "the image did not upload")
            let target = unsafe recorder.makeOffscreenSurface(
                64, 32, bitmeadow.skia.SurfaceRange.extended)
            let canvas = unsafe target.getCanvas()
            unsafe canvas.setHeadroom(headroom)
            var dst = bitmeadow.skia.RectF()
            dst.width = 64
            dst.height = 32
            var paint = bitmeadow.skia.Paint()
            paint.blend = .src
            unsafe canvas.drawImage(image, dst, paint)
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
