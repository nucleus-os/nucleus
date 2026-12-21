internal import NucleusRendering
import Glibc
import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

import NucleusGraphics
@testable import Renderer
@testable import RendererVulkan

/// Client images staged in exported memory reach the textures Graphite
/// samples in the renderer's own submissions: complete images, row lists
/// over an image the texture holds, and the lease each transfer keeps.
@Suite struct ClientTransfersTests {
    private final class Lease: Sendable {}

    /// One BGRA pixel of a test image.
    private typealias Pixel = (b: UInt8, g: UInt8, r: UInt8, a: UInt8)

    /// Storage for `height` rows of `stride` bytes, every byte 0xEE, then
    /// `rows` written with `pixel` through a mapping of the export, as a
    /// writer in another process fills it.
    @MainActor
    private static func staging(
        transfers: ClientTransfers, width: Int, height: Int, stride: Int, rows: [Range<Int>],
        pixel: (_ x: Int, _ y: Int) -> Pixel
    ) throws -> ClientStagingBuffer {
        let staging = try requireValue(
            transfers.makeStaging(byteCount: stride * height),
            "could not allocate client staging")
        let mapped = unsafe mmap(
            nil, staging.byteCount, PROT_READ | PROT_WRITE, MAP_SHARED, staging.descriptor, 0)
        try requireTrue(unsafe mapped != MAP_FAILED, "could not map client staging")
        let bytes = unsafe UnsafeMutableRawBufferPointer(start: mapped, count: staging.byteCount)
        unsafe bytes.initializeMemory(as: UInt8.self, repeating: 0xEE)
        for y in rows.joined() {
            for x in 0..<width {
                let value = pixel(x, y)
                let offset = y * stride + x * 4
                unsafe bytes[offset] = value.b
                unsafe bytes[offset + 1] = value.g
                unsafe bytes[offset + 2] = value.r
                unsafe bytes[offset + 3] = value.a
            }
        }
        unsafe munmap(mapped, staging.byteCount)
        return staging
    }

    /// An upload of `rows` (nil for every row) whose storage holds `pixel`
    /// in those rows alone.
    @MainActor
    private static func upload(
        transfers: ClientTransfers, width: Int, height: Int, stride: Int,
        format: ClientPixelFormat,
        rows: [Range<Int>]?, lease: Lease? = nil, pixel: (_ x: Int, _ y: Int) -> Pixel
    ) throws -> ClientUpload {
        let staging = try staging(
            transfers: transfers, width: width, height: height, stride: stride,
            rows: rows ?? [0..<height], pixel: pixel)
        return try requireValue(
            ClientUpload(
                staging: staging, width: width, height: height, stride: stride,
                format: format, rows: rows, lease: lease, receipt: ClientUploadReceipt()),
            "could not describe the upload")
    }

    /// `image` drawn over a transparent surface of its size, as RGBA.
    private static func drawn(
        _ image: nucleus.skia.Image, context: nucleus.skia.GraphiteContext,
        recorder: nucleus.skia.Recorder, serial: inout UInt64
    ) throws -> [UInt8] {
        let width = unsafe image.width()
        let height = unsafe image.height()
        let surface = unsafe recorder.makeOffscreenSurface(width, height, .standard)
        try requireTrue(unsafe surface.isValid(), "could not create the readback surface")
        let canvas = unsafe surface.getCanvas()
        var transparent = nucleus.skia.Color()
        transparent.a = 0
        unsafe canvas.clear(transparent)
        var rect = nucleus.skia.RectF()
        rect.width = Float(width)
        rect.height = Float(height)
        unsafe canvas.drawImage(image, rect, 1)
        serial += 1
        let completed = unsafe submitGraphiteAndWait(
            context: context, recording: recorder.snapRecording(), serial: serial)
        try requireTrue(completed, "the sampling frame did not complete")
        return try requireValue(
            unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
            "readback failed")
    }

    /// The first position at which `pixels`, RGBA rows of `width`, differ
    /// from `expected` by more than the one code Graphite's color conversion
    /// moves, or nil when none does.
    private static func mismatch(
        _ pixels: [UInt8], width: Int, height: Int, expected: (_ x: Int, _ y: Int) -> Pixel
    ) -> String? {
        guard pixels.count == width * height * 4 else { return "count \(pixels.count)" }
        func near(_ a: UInt8, _ b: UInt8) -> Bool { abs(Int(a) - Int(b)) <= 1 }
        for y in 0..<height {
            for x in 0..<width {
                let want = expected(x, y)
                let at = (y * width + x) * 4
                guard near(pixels[at], want.r), near(pixels[at + 1], want.g),
                    near(pixels[at + 2], want.b), near(pixels[at + 3], want.a)
                else {
                    return "(\(x), \(y)) rgba \(pixels[at..<at + 4]) expected "
                        + "\([want.r, want.g, want.b, want.a])"
                }
            }
        }
        return nil
    }

    @MainActor
    @Test func gpuDRM_stagedImagesAndRowsReachTheTextureGraphiteSamples() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .dmaBuf, applicationName: "ClientTransfersTests"
        ) { device, context, recorder in
            let transfers = try requireValue(
                ClientTransfers(device: device), "could not create the client transfers")
            defer { transfers.releaseAll() }
            var serial: UInt64 = 0
            let width = 16
            let height = 12
            // Rows wider than the image: the padding never reaches the texture.
            let stride = 80
            // The top row is translucent, premultiplied.
            let first: (Int, Int) -> Pixel = { x, y in
                y == 0
                    ? (UInt8(x * 4), UInt8(x * 2), UInt8(x), 128)
                    : (UInt8(x * 8), UInt8(y * 16), 200, 255)
            }
            let second: (Int, Int) -> Pixel = { x, y in
                (40, UInt8(255 - x * 8), UInt8(y * 20), 255)
            }
            let changed = [2..<4, 9..<10]

            // Rows alone have no image to update before a complete one.
            do {
                let rowsOnly = try Self.upload(
                    transfers: transfers, width: width, height: height, stride: stride,
                    format: .premultipliedBGRA, rows: changed, pixel: second)
                let refused = unsafe transfers.stage(
                    rowsOnly, forClientSurface: 1, recorder: recorder, retiringPreviousAt: 0)
                #expect(unsafe refused == nil)
                #expect(transfers.submit(measure: nil))
            }

            var timings: [UInt64?] = []
            weak var firstLease: Lease?
            do {
                let lease = Lease()
                firstLease = lease
                let complete = try Self.upload(
                    transfers: transfers, width: width, height: height, stride: stride,
                    format: .premultipliedBGRA, rows: nil, lease: lease, pixel: first)
                let image = try unsafe requireValue(
                    unsafe transfers.stage(
                        complete, forClientSurface: 1, recorder: recorder,
                        retiringPreviousAt: 0),
                    "the complete image was not staged")
                try requireTrue(
                    transfers.submit(measure: { timings.append($0) }),
                    "the transfer was not submitted")
                #expect(timings.isEmpty)
                let pixels = try unsafe Self.drawn(
                    image, context: context, recorder: recorder, serial: &serial)
                #expect(
                    Self.mismatch(pixels, width: width, height: height, expected: first) == nil)
            }
            // The sampling frame followed the transfer on the queue, so the
            // transfer finished, and seeing that returns its lease.
            transfers.poll()
            #expect(firstLease == nil)
            transfers.poll()
            #expect(timings.count == 1)

            // Listed rows change; every other row keeps the image it held.
            do {
                let rows = try Self.upload(
                    transfers: transfers, width: width, height: height, stride: stride,
                    format: .premultipliedBGRA, rows: changed, pixel: second)
                let image = try unsafe requireValue(
                    unsafe transfers.stage(
                        rows, forClientSurface: 1, recorder: recorder, retiringPreviousAt: 0),
                    "the rows were not staged")
                try requireTrue(transfers.submit(measure: nil), "the transfer was not submitted")
                let pixels = try unsafe Self.drawn(
                    image, context: context, recorder: recorder, serial: &serial)
                #expect(
                    Self.mismatch(pixels, width: width, height: height) { x, y in
                        changed.contains { $0.contains(y) } ? second(x, y) : first(x, y)
                    } == nil)
            }

            // Rows of another size have no image to update; a complete image
            // of another size takes a new texture, and X bytes read as opaque.
            do {
                let small = 8
                let mismatched = try Self.upload(
                    transfers: transfers, width: small, height: small, stride: small * 4,
                    format: .premultipliedBGRA, rows: [0..<1], pixel: second)
                let refused = unsafe transfers.stage(
                    mismatched, forClientSurface: 1, recorder: recorder, retiringPreviousAt: serial)
                #expect(unsafe refused == nil)

                let undefinedAlpha: (Int, Int) -> Pixel = { x, y in
                    (UInt8(x * 30), UInt8(y * 30), 90, 0)
                }
                let resized = try Self.upload(
                    transfers: transfers, width: small, height: small, stride: small * 4,
                    format: .opaqueBGRX, rows: nil, pixel: undefinedAlpha)
                let image = try unsafe requireValue(
                    unsafe transfers.stage(
                        resized, forClientSurface: 1, recorder: recorder,
                        retiringPreviousAt: serial),
                    "the resized image was not staged")
                #expect(unsafe image.width() == Int32(small))
                try requireTrue(transfers.submit(measure: nil), "the transfer was not submitted")
                let pixels = try unsafe Self.drawn(
                    image, context: context, recorder: recorder, serial: &serial)
                #expect(
                    Self.mismatch(pixels, width: small, height: small) { x, y in
                        let value = undefinedAlpha(x, y)
                        return (value.b, value.g, value.r, 255)
                    } == nil)
                // The replaced texture goes once the frames that sampled it
                // have completed.
                transfers.release(completedThrough: serial)
            }
        }
    }
}
