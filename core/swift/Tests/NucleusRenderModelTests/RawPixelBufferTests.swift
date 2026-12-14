import Foundation
import NucleusGraphics
import Testing

@testable import NucleusRenderModel

/// Raw pixel buffers, as notifications deliver them over D-Bus: an arbitrary
/// channel order, a possibly-padded stride, and straight (unpremultiplied) alpha.
@Suite struct RawPixelBufferTests {
    /// One opaque pixel in each order, all naming the same colour.
    private func single(_ order: PixelChannelOrder, _ bytes: [UInt8]) -> RawPixelBuffer {
        RawPixelBuffer(width: 1, height: 1, order: order, pixels: bytes)
    }

    // MARK: - Channel order

    @Test func everyOrderNormalizesToRGBA() {
        let expected: [UInt8] = [10, 20, 30, 255]
        #expect(single(.rgba, [10, 20, 30, 255]).converted() == expected)
        #expect(single(.bgra, [30, 20, 10, 255]).converted() == expected)
        #expect(single(.argb, [255, 10, 20, 30]).converted() == expected)
        #expect(single(.rgb, [10, 20, 30]).converted() == expected)
        #expect(single(.bgr, [30, 20, 10]).converted() == expected)
    }

    /// A three-channel order has no alpha to carry, so it is opaque.
    @Test func anOrderWithoutAlphaIsOpaque() {
        #expect(!PixelChannelOrder.rgb.hasAlpha)
        #expect(single(.rgb, [1, 2, 3]).converted()?[3] == 255)
    }

    @Test func bytesPerPixelFollowsTheOrder() {
        #expect(PixelChannelOrder.rgba.sourceBytesPerPixel == 4)
        #expect(PixelChannelOrder.bgr.sourceBytesPerPixel == 3)
    }

    // MARK: - Stride

    /// Senders pad rows. Assuming `width * bytesPerPixel` skews every row after
    /// the first, which shows up as a diagonal smear rather than a clean failure.
    @Test func paddingBetweenRowsIsSkipped() {
        // 2x2 RGB with 2 bytes of padding per row.
        let pixels: [UInt8] = [
            1, 1, 1, 2, 2, 2, 0, 0,
            3, 3, 3, 4, 4, 4, 0, 0,
        ]
        let buffer = RawPixelBuffer(
            width: 2, height: 2, rowStride: 8, order: .rgb, pixels: pixels)
        let out = buffer.converted()
        #expect(out?.count == 16)
        #expect(out?[0] == 1)
        #expect(out?[4] == 2)
        #expect(out?[8] == 3, "the second row must start after the padding")
        #expect(out?[12] == 4)
    }

    /// The final row needs only its pixels, not its padding — senders routinely
    /// omit the trailing bytes, and rejecting those rejects valid buffers.
    @Test func aMissingFinalPaddingIsStillWellFormed() {
        let buffer = RawPixelBuffer(
            width: 2, height: 2, rowStride: 8, order: .rgb,
            pixels: [UInt8](repeating: 7, count: 8 + 6))
        #expect(buffer.isWellFormed)
        #expect(buffer.converted() != nil)
    }

    // MARK: - Premultiplication

    /// The notification spec sends straight alpha; the GPU wants premultiplied.
    @Test func straightAlphaIsPremultiplied() {
        let buffer = single(.rgba, [255, 255, 255, 128])
        let out = buffer.converted()
        #expect(out?[0] == 128, "white at half alpha premultiplies to half")
        #expect(out?[3] == 128, "alpha itself is unchanged")
    }

    @Test func alreadyPremultipliedPixelsAreLeftAlone() {
        let buffer = RawPixelBuffer(
            width: 1, height: 1, order: .rgba, isPremultiplied: true,
            pixels: [64, 64, 64, 128])
        #expect(buffer.converted()?[0] == 64)
    }

    /// Truncating instead of rounding loses half a level on every channel of
    /// every pixel, which reads as a uniform darkening.
    @Test func premultiplicationRounds() {
        #expect(single(.rgba, [255, 255, 255, 255]).converted() == [255, 255, 255, 255])
        #expect(
            single(.rgba, [128, 128, 128, 128]).converted() == [64, 64, 64, 128],
            "truncation would give 63")
    }

    /// Every channel value at every alpha, in each layout that carries one:
    /// the result is `(channel * alpha + 127) / 255` exactly, in each of the
    /// three colour channels.
    @Test func premultiplicationIsExactForEveryChannelAndAlpha() {
        for order in [PixelChannelOrder.rgba, .bgra, .argb] {
            var pixels: [UInt8] = []
            pixels.reserveCapacity(256 * 256 * 4)
            for alpha in 0...255 {
                for channel in 0...255 {
                    let (r, g, b) = (UInt8(channel), UInt8(255 - channel), UInt8(channel ^ 0x55))
                    switch order {
                    case .rgba: pixels += [r, g, b, UInt8(alpha)]
                    case .bgra: pixels += [b, g, r, UInt8(alpha)]
                    default: pixels += [UInt8(alpha), r, g, b]
                    }
                }
            }
            let out = RawPixelBuffer(width: 256, height: 256, order: order, pixels: pixels)
                .converted()
            var expected: [UInt8] = []
            expected.reserveCapacity(256 * 256 * 4)
            for alpha in 0...255 {
                for channel in 0...255 {
                    for value in [channel, 255 - channel, channel ^ 0x55] {
                        expected.append(UInt8((value * alpha + 127) / 255))
                    }
                    expected.append(UInt8(alpha))
                }
            }
            #expect(out == expected, "\(order)")
        }
    }

    @Test func fullyTransparentPixelsPremultiplyToNothing() {
        #expect(single(.rgba, [200, 100, 50, 0]).converted() == [0, 0, 0, 0])
    }

    // MARK: - Validation

    @Test func aBufferShorterThanItsGeometryIsRejected() {
        let buffer = RawPixelBuffer(width: 4, height: 4, order: .rgba, pixels: [1, 2, 3, 4])
        #expect(!buffer.isWellFormed)
        #expect(buffer.converted() == nil)
    }

    @Test func aStrideNarrowerThanTheRowIsRejected() {
        let buffer = RawPixelBuffer(
            width: 4, height: 2, rowStride: 8, order: .rgba,
            pixels: [UInt8](repeating: 0, count: 64))
        #expect(!buffer.isWellFormed, "4 RGBA pixels need 16 bytes, not 8")
    }

    @Test func emptyGeometryIsRejected() {
        #expect(!RawPixelBuffer(width: 0, height: 4, order: .rgba, pixels: []).isWellFormed)
        #expect(!RawPixelBuffer(width: 4, height: 0, order: .rgba, pixels: []).isWellFormed)
    }

    @Test func adversarialGeometryNeverOverflowsValidationOrHashing() {
        let cases = [
            RawPixelBuffer(
                width: .max, height: .max, order: .rgba, pixels: []),
            RawPixelBuffer(
                width: .max, height: 2, rowStride: .max,
                order: .rgb, pixels: []),
            RawPixelBuffer(
                width: -1, height: -1, rowStride: .min,
                order: .argb, pixels: []),
        ]
        for buffer in cases {
            #expect(!buffer.isWellFormed)
            #expect(buffer.converted() == nil)
            _ = buffer.contentHash()
        }
    }

    /// The destination is the caller's, so its size is the caller's claim: one
    /// that is not the image's exact size is refused before anything is written.
    @Test func aDestinationOfAnotherSizeIsRefusedUntouched() {
        let buffer = RawPixelBuffer(
            width: 2, height: 1, order: .rgba, isPremultiplied: true,
            pixels: [1, 2, 3, 4, 5, 6, 7, 8])
        for count in [0, 4, 7, 9, 16] {
            var out = [UInt8](repeating: 0xAA, count: count)
            var span = out.mutableSpan
            let written = buffer.writePremultipliedRGBA(into: &span)
            #expect(!written)
            #expect(out == [UInt8](repeating: 0xAA, count: count))
        }
    }

    /// Rows wide enough to reach a vectorized body and its remainder, in every
    /// layout, against the conversion written out one channel at a time.
    @Test func boundedRandomLayoutsNormalizeExactlyWhenWellFormed() {
        var random = RawPixelRandom(seed: propertySeed())
        let orders: [PixelChannelOrder] = [.rgba, .bgra, .argb, .rgb, .bgr]
        for _ in 0..<1_024 {
            let width = 1 + random.index(96)
            let height = 1 + random.index(8)
            let order = orders[random.index(orders.count)]
            let minimumStride = width * order.sourceBytesPerPixel
            let rowStride = minimumStride + random.index(17)
            let exactCount = (height - 1) * rowStride + minimumStride
            let truncate = random.index(5) == 0
            let byteCount =
                truncate && exactCount > 0
                ? exactCount - 1
                : exactCount
            let pixels = (0..<byteCount).map { _ in random.byte() }
            let buffer = RawPixelBuffer(
                width: width,
                height: height,
                rowStride: rowStride,
                order: order,
                isPremultiplied: random.index(2) == 0,
                pixels: pixels)
            #expect(buffer.isWellFormed == !truncate)
            let normalized = buffer.converted()
            #expect((normalized != nil) == !truncate)
            if let normalized {
                #expect(normalized == reference(buffer))
            }
        }
    }

    /// The conversion's definition, one channel at a time.
    private func reference(_ buffer: RawPixelBuffer) -> [UInt8] {
        var out: [UInt8] = []
        for y in 0..<buffer.height {
            for x in 0..<buffer.width {
                let i = y * buffer.rowStride + x * buffer.order.sourceBytesPerPixel
                let p = buffer.pixels
                let (r, g, b, a): (UInt8, UInt8, UInt8, UInt8) =
                    switch buffer.order {
                    case .rgba: (p[i], p[i + 1], p[i + 2], p[i + 3])
                    case .bgra: (p[i + 2], p[i + 1], p[i], p[i + 3])
                    case .argb: (p[i + 1], p[i + 2], p[i + 3], p[i])
                    case .rgb: (p[i], p[i + 1], p[i + 2], 255)
                    case .bgr: (p[i + 2], p[i + 1], p[i], 255)
                    }
                for channel in [r, g, b] {
                    out.append(
                        buffer.isPremultiplied
                            ? channel : UInt8((Int(channel) * Int(a) + 127) / 255))
                }
                out.append(a)
            }
        }
        return out
    }

    // MARK: - Identity

    /// Raw buffers have no path to key on, and a notification re-sending an
    /// unchanged icon on every update must not register a fresh decode each time.
    @Test func identicalBuffersHashAlike() {
        let a = single(.rgba, [1, 2, 3, 4])
        let b = single(.rgba, [1, 2, 3, 4])
        #expect(a.contentHash() == b.contentHash())
    }

    @Test func differingPixelsHashApart() {
        #expect(
            single(.rgba, [1, 2, 3, 4]).contentHash()
                != single(.rgba, [1, 2, 3, 5]).contentHash())
    }

    /// The same bytes read as a different layout are a different image.
    @Test func theLayoutIsPartOfTheIdentity() {
        #expect(
            single(.rgba, [1, 2, 3, 4]).contentHash()
                != single(.bgra, [1, 2, 3, 4]).contentHash())
    }

    /// The same bytes are two images, `[50, 25, 10, 128]` and
    /// `[100, 50, 20, 128]`, according to whether their alpha is straight. One
    /// key for both would hand a registration the other's decoded image.
    @Test func premultiplicationIsPartOfTheIdentity() {
        let bytes: [UInt8] = [100, 50, 20, 128]
        let straight = RawPixelBuffer(width: 1, height: 1, order: .rgba, pixels: bytes)
        let premultiplied = RawPixelBuffer(
            width: 1, height: 1, order: .rgba, isPremultiplied: true, pixels: bytes)
        #expect(straight.converted() == [50, 25, 10, 128])
        #expect(premultiplied.converted() == bytes)
        #expect(straight.contentHash() != premultiplied.contentHash())
        #expect(
            ImageSource(content: .raw(straight)).dedupeKey
                != ImageSource(content: .raw(premultiplied)).dedupeKey)
    }
}

extension RawPixelBuffer {
    /// What the conversion writes, or `nil` when it refuses the buffer. The
    /// destination has the size the geometry claims wherever a test could
    /// allocate that, so a refusal is the conversion's own judgement of the
    /// buffer.
    fileprivate func converted() -> [UInt8]? {
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        let representable = !overflow && (0...(1 << 20)).contains(pixelCount)
        var out = [UInt8](repeating: 0, count: representable ? pixelCount * 4 : 0)
        var span = out.mutableSpan
        let written = writePremultipliedRGBA(into: &span)
        return written ? out : nil
    }
}

private func propertySeed() -> UInt64 {
    guard let value = ProcessInfo.processInfo.environment["NUCLEUS_TEST_SEED"]
    else { return 0x5241_5750_4958_454c }
    let digits = value.hasPrefix("0x") ? String(value.dropFirst(2)) : value
    return UInt64(digits, radix: 16) ?? 0x5241_5750_4958_454c
}

private struct RawPixelRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func index(_ upperBound: Int) -> Int {
        precondition(upperBound > 0)
        state =
            state &* 6_364_136_223_846_793_005
            &+ 1_442_695_040_888_963_407
        return Int(state % UInt64(upperBound))
    }

    mutating func byte() -> UInt8 {
        UInt8(truncatingIfNeeded: index(256))
    }
}

/// How a registered source decides it is the same source as another.
@Suite struct ImageSourceIdentityTests {
    @Test func theSameFileAtTheSameBoundsIsOneRegistration() {
        let a = ImageSource(path: "/a.png", maxWidth: 22, maxHeight: 22)
        let b = ImageSource(path: "/a.png", maxWidth: 22, maxHeight: 22)
        #expect(a.dedupeKey == b.dedupeKey)
    }

    /// Bounds are part of what gets decoded, so they are part of the identity.
    @Test func theSameFileAtDifferentBoundsIsNot() {
        let a = ImageSource(path: "/a.png", maxWidth: 22, maxHeight: 22)
        let b = ImageSource(path: "/a.png", maxWidth: 48, maxHeight: 48)
        #expect(a.dedupeKey != b.dedupeKey)
    }

    @Test func identicalEncodedBytesAreOneRegistration() {
        let a = ImageSource(content: .encoded(bytes: [1, 2, 3]))
        let b = ImageSource(content: .encoded(bytes: [1, 2, 3]))
        #expect(a.dedupeKey == b.dedupeKey)
        #expect(a.dedupeKey != ImageSource(content: .encoded(bytes: [1, 2, 4])).dedupeKey)
    }

    /// A path and a blob that happen to stringify alike must not collide.
    @Test func contentKindsDoNotCollide() {
        let file = ImageSource(path: "x", maxWidth: 0, maxHeight: 0)
        let encoded = ImageSource(content: .encoded(bytes: Array("x".utf8)))
        #expect(file.dedupeKey != encoded.dedupeKey)
    }

    @Test func onlyAFileSourceHasAPath() {
        #expect(ImageSource(path: "/a.png", maxWidth: 0, maxHeight: 0).path == "/a.png")
        #expect(ImageSource(content: .encoded(bytes: [1])).path == nil)
    }
}
