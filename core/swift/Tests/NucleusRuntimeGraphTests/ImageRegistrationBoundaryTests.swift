import NucleusGraphics
import NucleusRenderModel
import Testing

@testable import NucleusAppHostBundle

/// The image registrar retains the bytes it is given: the store holds exactly
/// those bytes, in the caller's own storage, whatever the caller does to its
/// array afterwards.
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

    /// Whether two arrays are one allocation, which is what distinguishes a
    /// retained array from an equal copy of it.
    private func shareStorage(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                unsafe a.baseAddress == b.baseAddress && a.count == b.count
            }
        }
    }

    /// Padded rows, the last without its padding: every byte the sender gave,
    /// padding included, is what the store holds.
    @Test func rawPixelsAreRetainedNotCopied() throws {
        let boundary = makeBoundary()
        let rowStride = 64 * 4 + 12
        var pixels = pattern(63 * rowStride + 64 * 4)
        let registered = pixels
        let handle = try boundary.registrar.register(
            pixels: pixels, width: 64, height: 64, rowStride: UInt32(rowStride),
            order: .bgra, isPremultiplied: true)
        guard case .raw(let stored)? = boundary.host.images.source(handle)?.content else {
            Issue.record("the registration holds no raw pixels")
            return
        }
        #expect(shareStorage(stored.pixels, registered))
        #expect(
            stored
                == RawPixelBuffer(
                    width: 64, height: 64, rowStride: rowStride, order: .bgra,
                    isPremultiplied: true, pixels: registered))

        pixels[0] ^= 0xFF
        pixels[pixels.count - 1] ^= 0xFF
        #expect(boundary.host.images.source(handle)?.content == .raw(stored))
    }

    @Test func encodedBytesAreRetainedNotCopied() throws {
        let boundary = makeBoundary()
        var encoded = pattern(4_099)
        let registered = encoded
        let handle = try boundary.registrar.register(
            encoded: encoded, maxWidth: 48, maxHeight: 32)
        let source = boundary.host.images.source(handle)
        guard case .encoded(let stored)? = source?.content else {
            Issue.record("the registration holds no encoded bytes")
            return
        }
        #expect(shareStorage(stored, registered))
        #expect(
            source
                == ImageSource(content: .encoded(bytes: registered), maxWidth: 48, maxHeight: 32))

        encoded[0] ^= 0xFF
        encoded[encoded.count - 1] ^= 0xFF
        #expect(boundary.host.images.source(handle) == source)
    }

    /// Bytes are not a name: the same array registered twice is two
    /// registrations of one allocation, each ending on its own.
    @Test func registeringTheSameBytesTwiceSharesStorageNotIdentity() throws {
        let boundary = makeBoundary()
        let encoded = pattern(4_099)
        let first = try boundary.registrar.register(encoded: encoded, maxWidth: 48, maxHeight: 32)
        let second = try boundary.registrar.register(encoded: encoded, maxWidth: 48, maxHeight: 32)
        #expect(first != second)
        #expect(boundary.host.images.count == 2)
        guard case .encoded(let a)? = boundary.host.images.source(first)?.content,
            case .encoded(let b)? = boundary.host.images.source(second)?.content
        else {
            Issue.record("a registration holds no encoded bytes")
            return
        }
        #expect(shareStorage(a, b))
    }

    /// Pixels that cannot draw are refused at registration and leave nothing
    /// in the store.
    @Test func rawPixelsThatDoNotHoldTheirGeometryAreRefused() {
        let boundary = makeBoundary()
        let short = pattern(64 * 64 * 4 - 1)
        #expect(throws: ImageRegistrationError.invalidArgument) {
            try boundary.registrar.register(
                pixels: short, width: 64, height: 64, rowStride: 256,
                order: .rgba, isPremultiplied: false)
        }
        #expect(throws: ImageRegistrationError.invalidArgument) {
            try boundary.registrar.register(
                pixels: [], width: 1, height: 1, rowStride: 4,
                order: .rgba, isPremultiplied: false)
        }
        #expect(boundary.host.images.count == 0)
    }
}
