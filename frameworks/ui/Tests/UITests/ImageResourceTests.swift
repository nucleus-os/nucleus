import BitmeadowGraphics
import Layers
import UITestSupport
import Testing

@testable import BitmeadowUI

/// The producer seam: naming an image file from the view tier, and owning the
/// registration that results.
@MainActor
@Suite(.uiContext) struct ImageResourceTests {
    // MARK: - Recording host

    /// Records what was registered, so the lifetime contract is observable
    /// rather than merely plausible.
    final class RecordingRegistrar: ImageRegistrar {
        struct Registration: Equatable {
            var path: String
            var maxWidth: UInt32
            var maxHeight: UInt32
        }

        var registrations: [Registration] = []
        var failsWith: ImageRegistrationError?
        var returnsZero = false
        private var next: UInt64 = 1

        /// Encoded and raw registrations, recorded as byte counts and geometry —
        /// enough to tell them apart without restating the pixels.
        var encodedByteCounts: [Int] = []
        var rawGeometry:
            [(width: UInt32, height: UInt32, stride: UInt32, order: PixelChannelOrder)] = []

        func register(path: String, maxWidth: UInt32, maxHeight: UInt32)
            throws(ImageRegistrationError) -> UInt64
        {
            if let failsWith { throw failsWith }
            registrations.append(
                Registration(path: path, maxWidth: maxWidth, maxHeight: maxHeight))
            if returnsZero { return 0 }
            defer { next += 1 }
            return next
        }

        func register(encoded: [UInt8], maxWidth: UInt32, maxHeight: UInt32)
            throws(ImageRegistrationError) -> UInt64
        {
            if let failsWith { throw failsWith }
            encodedByteCounts.append(encoded.count)
            if returnsZero { return 0 }
            defer { next += 1 }
            return next
        }

        func register(
            pixels: [UInt8], width: UInt32, height: UInt32, rowStride: UInt32,
            order: PixelChannelOrder, isPremultiplied: Bool
        ) throws(ImageRegistrationError) -> UInt64 {
            if let failsWith { throw failsWith }
            rawGeometry.append((width, height, rowStride, order))
            if returnsZero { return 0 }
            defer { next += 1 }
            return next
        }
    }

    final class RecordingLifecycle: ImageLifecycle, @unchecked Sendable {
        var released: [UInt64] = []
        func retain(resourceHostHandle: UInt64, handle: UInt64) {}
        func release(resourceHostHandle: UInt64, handle: UInt64) {
            released.append(handle)
        }
    }

    /// Install a host whose image slots record, leaving the rest stubbed.
    private func withRecordingHost(
        _ body: (
            RecordingRegistrar,
            LayerRuntimeHost,
            RecordingLifecycle
        ) throws -> Void
    ) rethrows {
        let registrar = RecordingRegistrar()
        let recordingLifecycle = RecordingLifecycle()
        let stub = LayerRuntimeHost.inMemory()
        let runtimeHost = LayerRuntimeHost(
            operations: Host(
                imageRegistrar: registrar,
                paintContentRegistrar: stub.operations.paintContentRegistrar,
                runtimeEffectRegistrar: stub.operations.runtimeEffectRegistrar,
                clientSurfaceBinder: stub.operations.clientSurfaceBinder,
                contextIDAllocator: stub.operations.contextIDAllocator,
                implicitActionRegistrar: stub.operations.implicitActionRegistrar),
            lifecycle: LifecycleHost(
                imageLifecycle: recordingLifecycle,
                paintContentLifecycle: stub.lifecycle.paintContentLifecycle,
                runtimeEffectLifecycle: stub.lifecycle.runtimeEffectLifecycle,
                snapshotLifecycle: stub.lifecycle.snapshotLifecycle,
                clientSurfaceLifecycle: stub.lifecycle.clientSurfaceLifecycle,
                contextIDAllocator: stub.lifecycle.contextIDAllocator))
        try body(registrar, runtimeHost, recordingLifecycle)
    }

    // MARK: - Registration

    @Test func registeringYieldsAHandle() {
        withRecordingHost { registrar, runtimeHost, _ in
            let resource = ImageResource(
                path: "/icons/firefox.png",
                decodeSize: Size(width: 22, height: 22),
                resourceHostHandle: 7, runtimeHost: runtimeHost)
            #expect(resource != nil)
            #expect(resource?.handle.id != 0)
            #expect(
                registrar.registrations == [
                    .init(path: "/icons/firefox.png", maxWidth: 22, maxHeight: 22)
                ])
        }
    }

    /// The bounds are the registration's identity, not decoration — the store
    /// dedupes on path *and* bounds.
    @Test func theDecodeSizeIsCarriedThrough() {
        withRecordingHost { registrar, runtimeHost, _ in
            _ = ImageResource(
                path: "/w.png", decodeSize: Size(width: 1920, height: 1080),
                resourceHostHandle: 1, runtimeHost: runtimeHost)
            #expect(registrar.registrations.first?.maxWidth == 1920)
            #expect(registrar.registrations.first?.maxHeight == 1080)
        }
    }

    /// A fractional layout size must round up. Rounding down would decode a pixel
    /// short and upscale to cover the gap.
    @Test func aFractionalSizeRoundsUp() {
        #expect(ImageResource.pixelBound(21.2) == 22)
        #expect(ImageResource.pixelBound(22.0) == 22)
    }

    /// Non-positive or non-finite values cannot form a raster target.
    @Test func aNonPositiveSizeIsInvalid() {
        #expect(ImageResource.pixelBound(0) == 0)
        #expect(ImageResource.pixelBound(-5) == 0)
        #expect(ImageResource.pixelBound(.infinity) == 0)
        #expect(ImageResource.pixelBound(.nan) == 0)
    }

    // MARK: - Failure

    @Test func anEmptyPathRegistersNothing() {
        withRecordingHost { registrar, runtimeHost, _ in
            #expect(
                ImageResource(
                    path: "", decodeSize: Size(width: 1, height: 1),
                    resourceHostHandle: 1,
                    runtimeHost: runtimeHost) == nil)
            #expect(registrar.registrations.isEmpty)
        }
    }

    /// Without a resource host there is nowhere to register, and that is the
    /// pre-bring-up case rather than a caller error.
    @Test func aZeroResourceHostRegistersNothing() {
        withRecordingHost { registrar, runtimeHost, _ in
            #expect(
                ImageResource(
                    path: "/a.png", decodeSize: Size(width: 1, height: 1),
                    resourceHostHandle: 0,
                    runtimeHost: runtimeHost) == nil)
            #expect(registrar.registrations.isEmpty)
        }
    }

    @Test func aFailedRegistrationYieldsNothing() {
        withRecordingHost { registrar, runtimeHost, _ in
            registrar.failsWith = .invalidArgument
            #expect(
                ImageResource(
                    path: "/a.png", decodeSize: Size(width: 1, height: 1),
                    resourceHostHandle: 1,
                    runtimeHost: runtimeHost) == nil)
        }
    }

    /// A zero handle is the registrar's "no" and must not be mistaken for one.
    @Test func aZeroHandleYieldsNothing() {
        withRecordingHost { registrar, runtimeHost, _ in
            registrar.returnsZero = true
            #expect(
                ImageResource(
                    path: "/a.png", decodeSize: Size(width: 1, height: 1),
                    resourceHostHandle: 1,
                    runtimeHost: runtimeHost) == nil)
        }
    }

    // MARK: - In-memory sources

    @Test func encodedBytesRegister() {
        withRecordingHost { registrar, runtimeHost, _ in
            let resource = ImageResource(
                encoded: [1, 2, 3, 4], decodeSize: Size(width: 16, height: 16),
                resourceHostHandle: 1, runtimeHost: runtimeHost)
            #expect(resource != nil)
            #expect(registrar.encodedByteCounts == [4])
        }
    }

    @Test func emptyEncodedBytesRegisterNothing() {
        withRecordingHost { registrar, runtimeHost, _ in
            #expect(
                ImageResource(
                    encoded: [], decodeSize: Size(width: 1, height: 1),
                    resourceHostHandle: 1,
                    runtimeHost: runtimeHost) == nil)
            #expect(registrar.encodedByteCounts.isEmpty)
        }
    }

    /// The sender's geometry travels intact; a stride guessed from the width
    /// would skew every row after the first.
    @Test func rawPixelsRegisterWithTheirGeometry() {
        withRecordingHost { registrar, runtimeHost, _ in
            let resource = ImageResource(
                pixels: [UInt8](repeating: 0, count: 2 * 12), width: 2, height: 2,
                rowStride: 12, order: .bgra, resourceHostHandle: 1,
                runtimeHost: runtimeHost)
            #expect(resource != nil)
            #expect(registrar.rawGeometry.count == 1)
            #expect(registrar.rawGeometry.first?.width == 2)
            #expect(registrar.rawGeometry.first?.stride == 12)
            #expect(registrar.rawGeometry.first?.order == .bgra)
        }
    }

    /// Omitting the stride means the rows are packed, which is the common case.
    @Test func anOmittedStrideIsDerivedFromTheWidth() {
        withRecordingHost { registrar, runtimeHost, _ in
            _ = ImageResource(
                pixels: [UInt8](repeating: 0, count: 16), width: 2, height: 2,
                order: .rgba, resourceHostHandle: 1,
                runtimeHost: runtimeHost)
            #expect(registrar.rawGeometry.first?.stride == 8)
        }
    }

    /// Raw pixels are already decoded, so the resource's size is the sender's.
    @Test func rawPixelsCarryTheirOwnSize() {
        withRecordingHost { _, runtimeHost, _ in
            let resource = ImageResource(
                pixels: [UInt8](repeating: 0, count: 16), width: 2, height: 2,
                order: .rgba, resourceHostHandle: 1,
                runtimeHost: runtimeHost)
            #expect(resource?.decodeSize == Size(width: 2, height: 2))
        }
    }

    /// An application's own pixels register through its context. Too few
    /// bytes for the stated rows never reach the host.
    @Test func anApplicationRegistersItsOwnPixels() {
        withRecordingHost { registrar, runtimeHost, _ in
            let context = UIContext(
                services: testUIContext().services, resourceHostHandle: 7,
                runtimeHost: runtimeHost)
            let art = ImageResource(
                pixels: [UInt8](repeating: 255, count: 3 * 2 * 4), width: 3, height: 2,
                context: context)
            #expect(art?.handle.id != 0)
            #expect(art?.pixelSize == Size(width: 3, height: 2))
            #expect(registrar.rawGeometry.first?.stride == 12)
            #expect(registrar.rawGeometry.first?.order == .rgba)

            // The last row needs only its pixels, not a whole stride.
            let padded = ImageResource(
                pixels: [UInt8](repeating: 0, count: 16 + 12), width: 3, height: 2,
                rowStride: 16, context: context)
            #expect(padded != nil)

            @MainActor func refused(
                width: Int, height: Int, count: Int, stride: Int? = nil
            ) -> Bool {
                ImageResource(
                    pixels: [UInt8](repeating: 0, count: count), width: width, height: height,
                    rowStride: stride, context: context) == nil
            }
            #expect(refused(width: 3, height: 2, count: 23))
            #expect(refused(width: 3, height: 2, count: 24, stride: 8))
            #expect(refused(width: 0, height: 2, count: 24))
            #expect(refused(width: 3, height: -1, count: 24))
            #expect(registrar.rawGeometry.count == 2)
        }
    }

    // MARK: - Source strings

    /// Callers get icon strings from applications and cannot know which kind they
    /// hold, so one entry point decides.
    @Test func aSourceStringRoutesByKind() {
        withRecordingHost { registrar, runtimeHost, _ in
            _ = ImageResource(
                source: "/icons/app.png",
                decodeSize: Size(width: 1, height: 1),
                resourceHostHandle: 1,
                runtimeHost: runtimeHost)
            #expect(registrar.registrations.count == 1)
            #expect(registrar.encodedByteCounts.isEmpty)

            _ = ImageResource(
                source: "data:image/png;base64,SGkh",
                decodeSize: Size(width: 1, height: 1),
                resourceHostHandle: 1,
                runtimeHost: runtimeHost)
            #expect(registrar.registrations.count == 1, "not registered as a path")
            #expect(registrar.encodedByteCounts == [3])
        }
    }

    /// A string that fails to parse as a data URI falls through to the path
    /// branch. It will not resolve to a file, which is the correct outcome — the
    /// alternative is deciding here that it *was* meant as a URI and failing
    /// with a more confident error than the evidence supports.
    @Test func anUnparseableDataURIFallsThroughToThePath() {
        withRecordingHost { registrar, runtimeHost, _ in
            let resource = ImageResource(
                source: "data:;base64,not valid!!",
                decodeSize: Size(width: 1, height: 1),
                resourceHostHandle: 1,
                runtimeHost: runtimeHost)
            #expect(resource != nil)
            #expect(registrar.registrations.count == 1)
            #expect(registrar.encodedByteCounts.isEmpty)
        }
    }

    // MARK: - Lifetime

    /// Registration hands back refcount one, so dropping the owner must release
    /// it. This is the contract that makes "releasing is forgetting" true.
    @Test func droppingTheResourceReleasesTheRegistration() {
        withRecordingHost { _, runtimeHost, lifecycle in
            var handle: UInt64 = 0
            do {
                let resource = ImageResource(
                    path: "/a.png",
                    decodeSize: Size(width: 1, height: 1),
                    resourceHostHandle: 3,
                    runtimeHost: runtimeHost)
                handle = resource?.handle.id ?? 0
                #expect(handle != 0)
                #expect(lifecycle.released.isEmpty, "still held")
            }
            #expect(lifecycle.released == [handle])
        }
    }

    /// A failed registration owns nothing, so it must not release anything.
    @Test func aFailedRegistrationReleasesNothing() {
        withRecordingHost { registrar, runtimeHost, lifecycle in
            registrar.returnsZero = true
            do {
                _ = ImageResource(
                    path: "/a.png",
                    decodeSize: Size(width: 1, height: 1),
                    resourceHostHandle: 1,
                    runtimeHost: runtimeHost)
            }
            #expect(lifecycle.released.isEmpty)
        }
    }
}
