import Foundation
import NucleusEncodedImageTestSupport
import NucleusSkiaGraphiteBridge
import Testing

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Bounded decode of encoded image files.
///
/// Tests encode their own PNGs rather than shipping fixtures: the interesting
/// inputs are pixel patterns chosen to make a resampling defect visible, and a
/// checked-in binary would hide what it contains.
@Suite struct EncodedImageDecodeTests {
    /// A PNG on disk, removed with the test.
    private final class Fixture {
        let path: String

        init(width: Int, height: Int, rgba: [UInt8]) {
            path =
                "\(NSTemporaryDirectory())nucleus-decode-"
                + "\(UInt32.random(in: 0...UInt32.max)).png"
            try? Data(TestPNG.encode(width: width, height: height, rgba: rgba)).write(
                to: URL(fileURLWithPath: path))
        }

        deinit { try? FileManager.default.removeItem(atPath: path) }
    }

    private func withFileDescriptor<T>(
        _ path: String,
        _ body: (Int32) -> T
    ) -> T {
        let descriptor = unsafe open(path, O_RDONLY | O_CLOEXEC)
        defer {
            if descriptor >= 0 {
                close(descriptor)
            }
        }
        return body(descriptor)
    }

    private func decode(_ fixture: Fixture, maxWidth: Int32, maxHeight: Int32)
        -> RasterFixtureImage
    {
        withFileDescriptor(fixture.path) {
            RasterFixtureImage(
                nucleus.skia.decodeEncodedImageFileDescriptor(
                    $0,
                    maxWidth,
                    maxHeight
                ).image)
        }
    }

    // MARK: - The encoder is trustworthy

    /// The tests below only mean something if Skia agrees the PNGs are valid.
    @Test func theTestEncoderProducesADecodablePNG() {
        let fixture = Fixture(
            width: 4, height: 3,
            rgba: TestPNG.solid(width: 4, height: 3, 10, 200, 30))
        let image = decode(fixture, maxWidth: 4, maxHeight: 3)
        #expect(image.isValid)
        #expect(image.width == 4)
        #expect(image.height == 3)
    }

    // MARK: - Bounds

    /// The defect under test: bounds were stored, deduped on, and ignored,
    /// so a wallpaper and a tray icon decoded identically.
    @Test func aBoundedDecodeShrinksTheImage() {
        let fixture = Fixture(
            width: 256, height: 256,
            rgba: TestPNG.solid(width: 256, height: 256, 128, 128, 128))
        let image = decode(fixture, maxWidth: 32, maxHeight: 32)
        #expect(image.isValid)
        #expect(image.width == 32)
        #expect(image.height == 32)
    }

    /// The bound is a box the result fits inside, not the result's size.
    @Test func aBoundedDecodePreservesAspectRatio() {
        let fixture = Fixture(
            width: 400, height: 100,
            rgba: TestPNG.solid(width: 400, height: 100, 200, 50, 50))
        let image = decode(fixture, maxWidth: 100, maxHeight: 100)
        #expect(image.width == 100)
        #expect(image.height == 25, "the wide axis binds; the short axis follows it")
    }

    /// Upscaling to fill the box would burn memory to blur.
    @Test func anImageInsideTheBoxIsNotEnlarged() {
        let fixture = Fixture(
            width: 16, height: 16,
            rgba: TestPNG.solid(width: 16, height: 16, 0, 0, 255))
        let image = decode(fixture, maxWidth: 512, maxHeight: 512)
        #expect(image.width == 16)
        #expect(image.height == 16)
    }

    /// A full-size target preserves the source dimensions without deferring.
    @Test func aFullSizeDecodeIsEager() {
        let fixture = Fixture(
            width: 64, height: 48,
            rgba: TestPNG.solid(width: 64, height: 48, 1, 2, 3))
        let image = decode(fixture, maxWidth: 64, maxHeight: 48)
        #expect(image.width == 64)
        #expect(image.height == 48)
    }

    // MARK: - Colour

    /// Downscaling must average in linear space. Image bytes are sRGB-encoded, so
    /// averaging them directly darkens the result — a black/white checkerboard
    /// collapses to 128 instead of the correct ~188, and every small icon comes
    /// out muddy. This is the one assertion that would catch a regression to a
    /// naive resample.
    @Test func downscalingAveragesInLinearSpace() {
        let side = 64
        var checkerboard: [UInt8] = []
        for y in 0..<side {
            for x in 0..<side {
                let value: UInt8 = (x + y) % 2 == 0 ? 255 : 0
                checkerboard.append(contentsOf: [value, value, value, 255])
            }
        }
        let fixture = Fixture(width: side, height: side, rgba: checkerboard)
        let image = decode(fixture, maxWidth: 1, maxHeight: 1)
        #expect(image.isValid)
        #expect(image.width == 1)

        var pixel = [UInt8](repeating: 0, count: 4)
        let read = image.readPixelsRGBA(into: &pixel, rowBytes: 4)
        #expect(read)
        // Linear-correct: ~188. Naive sRGB averaging: ~128. The gap is wide
        // enough that filter choice cannot account for it.
        #expect(pixel[0] > 170, "got \(pixel[0]); a value near 128 means a naive average")
    }

    @Test func aBoundedDecodePreservesColour() {
        let fixture = Fixture(
            width: 64, height: 64,
            rgba: TestPNG.solid(width: 64, height: 64, 220, 40, 90))
        let image = decode(fixture, maxWidth: 8, maxHeight: 8)
        var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
        let read = image.readPixelsRGBA(into: &pixels, rowBytes: 8 * 4)
        #expect(read)
        // A solid colour survives any correct resample exactly.
        #expect(abs(Int(pixels[0]) - 220) <= 1)
        #expect(abs(Int(pixels[1]) - 40) <= 1)
        #expect(abs(Int(pixels[2]) - 90) <= 1)
        #expect(pixels[3] == 255)
    }

    /// Transparency must survive the linear round trip — tray icons are mostly
    /// transparent, and premultiplication is where this goes wrong.
    @Test func aBoundedDecodePreservesAlpha() {
        var pixels: [UInt8] = []
        for _ in 0..<(32 * 32) { pixels.append(contentsOf: [255, 0, 0, 0]) }
        let fixture = Fixture(width: 32, height: 32, rgba: pixels)
        let image = decode(fixture, maxWidth: 4, maxHeight: 4)

        var out = [UInt8](repeating: 255, count: 4 * 4 * 4)
        let read = image.readPixelsRGBA(into: &out, rowBytes: 4 * 4)
        #expect(read)
        #expect(out[3] == 0, "fully transparent in must stay fully transparent out")
    }

    // MARK: - In-memory bytes

    /// A `data:` URI holds exactly what a file holds, so it must decode exactly
    /// the same way — same formats, same bounds, same everything.
    // MARK: - Colour spaces

    /// An `iCCP` chunk embedding the Display P3 profile.

    @Test func anUntaggedPNGDecodesAsEightBitSRGB() {
        let bytes = TestPNG.encode(
            width: 4, height: 4, rgba: TestPNG.solid(width: 4, height: 4, 200, 100, 50))
        let image = RasterFixtureImage(
            nucleus.skia.decodeEncodedImageMemory(bytes.span, 4, 4).image)
        #expect(!image.isExtendedRange)
        #expect(image.pixel(x: 1, y: 1) == (200, 100, 50, 255))
        let extended = image.extendedPixel(x: 1, y: 1)
        #expect(abs(extended.0 - 200 / 255) < 1e-6 && abs(extended.2 - 50 / 255) < 1e-6)
    }

    /// Display P3 red, decoded into extended sRGB: more than full sRGB red,
    /// with negative green and blue, within half-float precision of its
    /// published value. P3 grey is sRGB grey.
    @Test func aDisplayP3PNGDecodesIntoExtendedSRGB() {
        var rgba: [UInt8] = []
        for _ in 0..<8 { rgba += [255, 0, 0, 255] }
        for _ in 0..<8 { rgba += [128, 128, 128, 255] }
        let bytes = TestPNG.encode(width: 4, height: 4, rgba: rgba, ancillary: [TestPNG.displayP3])
        let image = RasterFixtureImage(
            nucleus.skia.decodeEncodedImageMemory(bytes.span, 4, 4).image)
        #expect(image.isExtendedRange)
        let red = image.extendedPixel(x: 0, y: 0)
        let halfStep: Float = 1 / 1024
        #expect(abs(red.0 - 1.0931) < 2 * halfStep)
        #expect(abs(red.1 + 0.2267) < 2 * halfStep)
        #expect(abs(red.2 + 0.1501) < 2 * halfStep)
        let grey = image.extendedPixel(x: 0, y: 3)
        #expect(abs(grey.0 - 128 / 255) < halfStep && abs(grey.1 - 128 / 255) < halfStep)
        // Eight-bit readers see it clamped to sRGB.
        #expect(image.pixel(x: 0, y: 0) == (255, 0, 0, 255))
    }

    @Test func aDownscaledDisplayP3PNGStaysExtended() {
        var rgba: [UInt8] = []
        for _ in 0..<(64 * 64) { rgba += [255, 0, 0, 255] }
        let bytes = TestPNG.encode(
            width: 64, height: 64, rgba: rgba, ancillary: [TestPNG.displayP3])
        let image = RasterFixtureImage(
            nucleus.skia.decodeEncodedImageMemory(bytes.span, 16, 16).image)
        #expect(image.width == 16 && image.isExtendedRange)
        let red = image.extendedPixel(x: 8, y: 8)
        #expect(red.0 > 1.08 && red.1 < -0.2)
    }

    @Test func encodedBytesDecodeLikeAFile() {
        let bytes = TestPNG.encode(
            width: 8, height: 8, rgba: TestPNG.solid(width: 8, height: 8, 30, 60, 90))
        let image = RasterFixtureImage(
            nucleus.skia.decodeEncodedImageMemory(bytes.span, 8, 8).image)
        #expect(image.isValid)
        #expect(image.width == 8)
        #expect(image.height == 8)
    }

    @Test func encodedBytesHonourBounds() {
        let bytes = TestPNG.encode(
            width: 64, height: 64, rgba: TestPNG.solid(width: 64, height: 64, 1, 2, 3))
        let image = RasterFixtureImage(
            nucleus.skia.decodeEncodedImageMemory(bytes.span, 16, 16).image)
        #expect(image.width == 16)
    }

    @Test func emptyBytesDecodeToNothing() {
        let empty: [UInt8] = []
        let result = nucleus.skia.decodeEncodedImageMemory(empty.span, 16, 16)
        let succeeded = result.isSuccess()
        let status = result.status
        #expect(!succeeded)
        #expect(status == .unreadableInput)
    }

    /// The decoder reads a caller's bytes where they are, and the image it
    /// returns holds none of them: it stays whole once they are gone.
    @Test func aDecodedImageOutlivesTheBytesItCameFrom() {
        var bytes = TestPNG.encode(
            width: 4, height: 4, rgba: TestPNG.solid(width: 4, height: 4, 30, 60, 90))
        let image = RasterFixtureImage(
            nucleus.skia.decodeEncodedImageMemory(bytes.span, 4, 4).image)
        for index in bytes.indices { bytes[index] = 0 }
        bytes = []
        let pixel = image.pixel(x: 3, y: 3)
        #expect(pixel == (30, 60, 90, 255))
    }

    @Test func aVectorDocumentInMemoryRastersAtTheBounds() {
        let document = Array(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="10" height="10">
              <rect width="10" height="10" fill="#00FF00"/>
            </svg>
            """.utf8)
        let image = RasterFixtureImage(
            nucleus.skia.decodeEncodedImageMemory(document.span, 24, 24).image)
        #expect(image.width == 24 && image.height == 24)
        let pixel = image.pixel(x: 12, y: 12)
        #expect(pixel == (0, 255, 0, 255))
    }

    @Test func bytesThatAreNoImageAreRefusedByFormat() {
        let noise = [UInt8](repeating: 0x5A, count: 256)
        let decoded = nucleus.skia.decodeEncodedImageMemory(noise.span, 16, 16)
        let decodeStatus = decoded.status
        #expect(decodeStatus == .unsupportedFormat)
        let probeStatus = nucleus.skia.probeEncodedImageMemory(noise.span).status
        #expect(probeStatus == .unsupportedFormat)
    }

    @Test func aProbeReadsBytesInMemoryWithoutDecodingThem() {
        let png = TestPNG.encode(
            width: 48, height: 20, rgba: TestPNG.solid(width: 48, height: 20, 1, 2, 3))
        let raster = nucleus.skia.probeEncodedImageMemory(png.span)
        let rasterStatus = raster.status
        #expect(rasterStatus == .success)
        #expect(raster.width == 48 && raster.height == 20 && !raster.isVector)

        let document = Array("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)
        let vector = nucleus.skia.probeEncodedImageMemory(document.span)
        let vectorStatus = vector.status
        #expect(vectorStatus == .success)
        #expect(vector.isVector)
    }

    // MARK: - ICO

    /// Tray icons are ICO, and they are mostly transparent.
    ///
    /// The reference hand-rolls an ICO decoder because Skia's BMP codec forces
    /// alpha to 0xFF on 32bpp images. That is *not* true of Skia's ICO path here,
    /// which is why no hand-rolled decoder exists in this tree — so this test
    /// exists to notice if that ever stops being true.
    @Test func icoPreservesPerPixelAlpha() {
        let fixture = IcoFixture(alphas: [0, 64, 255, 128])
        let image = withFileDescriptor(fixture.path) {
            RasterFixtureImage(
                nucleus.skia.decodeEncodedImageFileDescriptor(
                    $0, 2, 2
                ).image)
        }
        #expect(image.isValid)
        #expect(image.width == 2)

        var px = [UInt8](repeating: 0, count: 2 * 2 * 4)
        let read = image.readPixelsRGBA(into: &px, rowBytes: 2 * 4)
        #expect(read)
        #expect(
            [px[3], px[7], px[11], px[15]] == [0, 64, 255, 128],
            "every alpha survives; all-255 would mean the BMP path flattened them")
    }

    /// A 2x2 32bpp ICO with per-pixel alpha, written by hand — the format is
    /// simple enough to state outright, and a checked-in binary would hide the
    /// one property under test.
    private final class IcoFixture {
        let path: String

        /// - Parameter alphas: top-left, top-right, bottom-left, bottom-right.
        init(alphas: [UInt8]) {
            path =
                "\(NSTemporaryDirectory())nucleus-ico-"
                + "\(UInt32.random(in: 0...UInt32.max)).ico"

            var dib = Data()
            func u32(_ v: UInt32) {
                withUnsafeBytes(of: v.littleEndian) {
                    unsafe dib.append(contentsOf: $0)
                }
            }
            func u16(_ v: UInt16) {
                withUnsafeBytes(of: v.littleEndian) {
                    unsafe dib.append(contentsOf: $0)
                }
            }
            func i32(_ v: Int32) {
                withUnsafeBytes(of: v.littleEndian) {
                    unsafe dib.append(contentsOf: $0)
                }
            }

            // BITMAPINFOHEADER: height is doubled to cover the (unused) AND mask.
            u32(40)
            i32(2)
            i32(4)
            u16(1)
            u16(32)
            u32(0)
            u32(16)
            i32(0)
            i32(0)
            u32(0)
            u32(0)

            // BGRA pixels, bottom-up: the last row is written first.
            let rows: [[UInt8]] = [[alphas[2], alphas[3]], [alphas[0], alphas[1]]]
            for row in rows {
                for alpha in row {
                    dib.append(contentsOf: [255, 255, 255, alpha])
                }
            }
            dib.append(contentsOf: [0, 0, 0, 0])  // AND mask

            var ico = Data()
            func h16(_ v: UInt16) {
                withUnsafeBytes(of: v.littleEndian) {
                    unsafe ico.append(contentsOf: $0)
                }
            }
            func h32(_ v: UInt32) {
                withUnsafeBytes(of: v.littleEndian) {
                    unsafe ico.append(contentsOf: $0)
                }
            }
            h16(0)
            h16(1)
            h16(1)  // reserved, type=icon, count
            ico.append(contentsOf: [2, 2, 0, 0])  // width, height, palette, reserved
            h16(1)
            h16(32)  // planes, bit depth
            h32(UInt32(dib.count))
            h32(22)  // size, offset
            ico.append(dib)

            try? ico.write(to: URL(fileURLWithPath: path))
        }

        deinit { try? FileManager.default.removeItem(atPath: path) }
    }

    // MARK: - Failure

    @Test func aMissingFileDecodesToNothing() {
        let result = nucleus.skia.decodeEncodedImageFileDescriptor(
            -1, 32, 32)
        let status = result.status
        #expect(status == .unreadableInput)
    }

    @Test func anEmptyPathDecodesToNothing() {
        let status = nucleus.skia.decodeEncodedImageFileDescriptor(
            -1, 32, 32
        ).status
        #expect(status == .unreadableInput)
    }

    @Test func anUndecodableFileDecodesToNothing() {
        let path =
            "\(NSTemporaryDirectory())nucleus-garbage-"
            + "\(UInt32.random(in: 0...UInt32.max)).png"
        try? Data([0xDE, 0xAD, 0xBE, 0xEF]).write(to: URL(fileURLWithPath: path))
        defer { try? FileManager.default.removeItem(atPath: path) }

        let statuses = withFileDescriptor(path) { descriptor in
            (
                nucleus.skia.decodeEncodedImageFileDescriptor(
                    descriptor, 16, 16
                ).status,
                nucleus.skia.decodeEncodedImageFileDescriptor(
                    descriptor, 0, 0
                ).status
            )
        }
        let (unsupported, invalidDimensions) = statuses
        #expect(unsupported == .unsupportedFormat)
        #expect(invalidDimensions == .invalidDimensions)
    }
}
