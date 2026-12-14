import NucleusGraphics
import NucleusRenderModel
import Testing

@testable import NucleusAppHostBundle

/// The image registrar borrows a caller's bytes and stores its own: exactly
/// those bytes, whatever the caller does to its storage afterwards.
@MainActor
@Suite struct ImageRegistrationBoundaryTests {
    private func makeBoundary() -> (host: SwiftResourceHost, registrar: any ImageRegistrar) {
        let host = SwiftResourceHost()
        let bundle = NucleusAppHostBundle(resourceHost: host)
        return (host, bundle.imageRegistrar)
    }

    private func pattern(_ count: Int) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }
    }

    /// Padded rows, the last without its padding: every byte the sender gave,
    /// padding included, is what the store holds.
    @Test func rawPixelsAreStoredExactlyAndOwned() throws {
        let boundary = makeBoundary()
        let rowStride = 64 * 4 + 12
        var pixels = pattern(63 * rowStride + 64 * 4)
        let registered = pixels
        let handle = try boundary.registrar.register(
            pixels: pixels.span, width: 64, height: 64, rowStride: UInt32(rowStride),
            channelOrder: PixelChannelOrder.bgra.rawValue, isPremultiplied: true)
        pixels[0] ^= 0xFF
        pixels[pixels.count - 1] ^= 0xFF
        #expect(
            boundary.host.images.source(handle)
                == ImageSource(
                    content: .raw(
                        RawPixelBuffer(
                            width: 64, height: 64, rowStride: rowStride, order: .bgra,
                            isPremultiplied: true, pixels: registered))))
    }

    @Test func encodedBytesAreStoredExactlyAndOwned() throws {
        let boundary = makeBoundary()
        var encoded = pattern(4_099)
        let registered = encoded
        let handle = try boundary.registrar.register(
            encoded: encoded.span, maxWidth: 48, maxHeight: 32)
        encoded[0] ^= 0xFF
        encoded[encoded.count - 1] ^= 0xFF
        #expect(
            boundary.host.images.source(handle)
                == ImageSource(content: .encoded(bytes: registered), maxWidth: 48, maxHeight: 32))
    }

    /// A buffer that cannot draw is refused at registration and leaves nothing
    /// in the store.
    @Test func rawPixelsThatDoNotHoldTheirGeometryAreRefused() {
        let boundary = makeBoundary()
        let short = pattern(64 * 64 * 4 - 1)
        #expect(throws: ImageRegistrationError.invalidArgument) {
            try boundary.registrar.register(
                pixels: short.span, width: 64, height: 64, rowStride: 256,
                channelOrder: PixelChannelOrder.rgba.rawValue, isPremultiplied: false)
        }
        #expect(throws: ImageRegistrationError.invalidArgument) {
            try boundary.registrar.register(
                pixels: short.span, width: 1, height: 1, rowStride: 4,
                channelOrder: 200, isPremultiplied: false)
        }
        #expect(boundary.host.images.count == 0)
    }
}
