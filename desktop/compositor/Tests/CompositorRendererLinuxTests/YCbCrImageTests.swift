internal import DmaBufLayout
import Glibc
import BitmeadowGraphics
import RenderModel
import Testing
import Vulkan
import VulkanC

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

/// Video buffers a client fills and the renderer samples, on the provisioned
/// render node.
@MainActor
@Suite(.serialized) struct YCbCrImageTests {
    /// One pixel's Y', Cb and Cr as 8-bit codes.
    typealias Sample = (y: UInt8, cb: UInt8, cr: UInt8)

    /// Colors every encoding decodes to different ones.
    static let patches: [Sample] = [
        (81, 90, 180), (145, 110, 90), (60, 160, 120), (126, 128, 128),
    ]

    static let (width, height) = (64, 16)

    /// A linear buffer whose pixels hold `sample`, which gives one chroma
    /// value to each two by two pixels. 10-bit codes are four times the 8-bit
    /// ones, at the top of their 16 bits.
    static func buffer(
        _ format: UInt32, device: VulkanDeviceLifetime, sample: (_ x: Int, _ y: Int) -> Sample
    ) throws -> VulkanDmaBuf {
        var refusal = ""
        let buffer = try requireValue(
            VulkanDmaBuf.allocate(
                device: device, width: UInt32(width), height: UInt32(height),
                format: vulkanFormatForDrm(format), usage: DmaBufImageUse.sampled.usage.rawValue,
                modifiers: [0], hostCached: true, report: { refusal = $0 }),
            "could not allocate linear video memory: \(refusal)")
        let end = lseek(buffer.fileDescriptor, 0, SEEK_END)
        try requireTrue(end > 0 && buffer.planes.count == 2, "unexpected video memory")
        let mapped = unsafe mmap(
            nil, Int(end), PROT_READ | PROT_WRITE, MAP_SHARED, buffer.fileDescriptor, 0)
        try requireTrue(unsafe mapped != MAP_FAILED, "could not map video memory")
        defer { unsafe munmap(mapped, Int(end)) }
        let bytes = unsafe UnsafeMutableRawBufferPointer(start: mapped, count: Int(end))
        func store(_ code: UInt8, plane: Int, column: Int, row: Int) {
            let start = Int(buffer.planes[plane].offset) + row * Int(buffer.planes[plane].rowPitch)
            if format == DrmFourcc.p010 {
                unsafe bytes.storeBytes(
                    of: UInt16(code) << 8, toByteOffset: start + column * 2, as: UInt16.self)
            } else {
                unsafe bytes[start + column] = code
            }
        }
        for y in 0..<height {
            for x in 0..<width {
                let value = sample(x, y)
                store(value.y, plane: 0, column: x, row: y)
                guard x % 2 == 0, y % 2 == 0 else { continue }
                store(value.cb, plane: 1, column: x, row: y / 2)
                store(value.cr, plane: 1, column: x + 1, row: y / 2)
            }
        }
        return buffer
    }

    /// The BGRA pixels the renderer reads from `buffer` as `encoding`.
    private static func read(
        _ buffer: VulkanDmaBuf, _ format: UInt32, as encoding: YCbCrEncoding, copy: UInt64,
        core: RenderCore<VulkanRenderGPU>
    ) throws -> RenderCorePixelCapture {
        let surface: UInt64 = 7
        try requireTrue(
            core.registerSurfaceTexture(
                clientSurfaceID: surface, fd: buffer.fileDescriptor, width: UInt32(width),
                height: UInt32(height), drmFormat: format, modifier: buffer.modifier,
                planes: buffer.planes.map { DmaBufPlane(offset: $0.offset, rowPitch: $0.rowPitch) },
                contentGeneration: core.freshContentGeneration(), bufferIdentity: buffer,
                client: 1, encoding: encoding),
            "the video did not import as \(encoding)")
        var read: RenderCorePixelCapture?
        try requireTrue(
            core.beginReadSurfaceTextureBGRA(copy, clientSurfaceID: surface) { read = $0 },
            "could not read the video as \(encoding)")
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while core.hasPendingCaptureWork, ContinuousClock.now < deadline {
            core.pollWork()
            sched_yield()
        }
        core.releaseSurfaceTexture(clientSurfaceID: surface)
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        return try requireValue(read, "the video has no pixels as \(encoding)")
    }

    /// The BGR bytes `sample` stands for.
    static func decoded(
        _ sample: Sample, _ format: UInt32, _ encoding: YCbCrEncoding
    ) -> [Int] {
        let color = color(of: sample, format, encoding)
        return [color.z, color.y, color.x].map { Int(($0 * 255).rounded()) }
    }

    /// The opaque color `sample` stands for, red first and from zero to one.
    static func color(
        of sample: Sample, _ format: UInt32, _ encoding: YCbCrEncoding
    ) -> SIMD4<Double> {
        // Full range divides by the format's largest code, which is not four
        // times as large with 10 bits.
        let full = format == DrmFourcc.p010 ? 1023.0 / 4 : 255
        let (black, luma, chroma): (Double, Double, Double) =
            encoding.range == .full ? (0, full, full) : (16, 219, 224)
        let y = (Double(sample.y) - black) / luma
        let cb = (Double(sample.cb) - 128) / chroma
        let cr = (Double(sample.cr) - 128) / chroma
        let (kr, kb) =
            switch encoding.matrix {
            case .bt601: (0.299, 0.114)
            case .bt709: (0.2126, 0.0722)
            case .bt2020: (0.2627, 0.0593)
            }
        let red = y + 2 * (1 - kr) * cr
        let blue = y + 2 * (1 - kb) * cb
        let green = (y - kr * red - kb * blue) / (1 - kr - kb)
        return SIMD4(red, green, blue, 1).clamped(
            lowerBound: SIMD4(), upperBound: SIMD4(1, 1, 1, 1))
    }

    private static func pixel(_ image: RenderCorePixelCapture, x: Int, y: Int) -> [Int] {
        let offset = (y * image.width + x) * 4
        return image.pixels[offset..<(offset + 3)].map(Int.init)
    }

    private static func differ(_ a: [Int], _ b: [Int], by tolerance: Int) -> Bool {
        zip(a, b).contains { abs($0 - $1) > tolerance }
    }

    /// Both formats decode with every matrix and range a client can declare,
    /// and one buffer decodes anew when its client declares another.
    @Test(arguments: [DrmFourcc.nv12, DrmFourcc.p010])
    func gpuDRM_videoDecodesAsItsClientDeclares(_ format: UInt32) throws {
        let node = try ExternalImageDmaBufTests.NodeCore(
            applicationName: "YCbCrImageTests", enableValidation: true)
        let core = node.core
        defer {
            core.waitForGpuIdle()
            withExtendedLifetime(node) {}
        }
        let validation = try #require(core.gpu.device.instance.validation)
        let patches = Self.patches
        let buffer = try Self.buffer(format, device: core.gpu.device) { x, _ in patches[x / 16] }
        var copy: UInt64 = 0
        for matrix in YCbCrEncoding.Matrix.allCases {
            for range in YCbCrEncoding.Range.allCases {
                let encoding = YCbCrEncoding(matrix: matrix, range: range)
                copy += 1
                let image = try Self.read(buffer, format, as: encoding, copy: copy, core: core)
                for (index, patch) in patches.enumerated() {
                    let shown = Self.pixel(image, x: index * 16 + 8, y: 8)
                    let expected = Self.decoded(patch, format, encoding)
                    #expect(
                        !Self.differ(shown, expected, by: 2),
                        "patch \(index) as \(encoding): \(shown), expected \(expected)")
                }
            }
        }
        core.gpu.releaseClientImports(of: buffer)
        #expect(validation.errorCount == 0)
    }

    /// Chroma changes where its declared location puts it. A sample on the
    /// first of its pixels gives that pixel its whole color, and one halfway
    /// between them mixes in its neighbor's.
    @Test func gpuDRM_chromaLiesWhereItsClientDeclares() throws {
        let node = try ExternalImageDmaBufTests.NodeCore(
            applicationName: "ChromaLocationTests", enableValidation: true)
        let core = node.core
        defer {
            core.waitForGpuIdle()
            withExtendedLifetime(node) {}
        }
        let validation = try #require(core.gpu.device.instance.validation)
        let format = DrmFourcc.nv12
        let across = try Self.buffer(format, device: core.gpu.device) { x, _ in
            (126, 128, x < 32 ? 90 : 166)
        }
        let down = try Self.buffer(format, device: core.gpu.device) { _, y in
            (126, 128, y < 8 ? 90 : 166)
        }
        var copy: UInt64 = 0
        for position in YCbCrEncoding.ChromaPosition.allCases {
            let encoding = YCbCrEncoding(chromaX: position, chromaY: position)
            for (buffer, first, settled) in [
                (across, (x: 32, y: 8), (x: 48, y: 8)), (down, (x: 32, y: 8), (x: 32, y: 13)),
            ] {
                copy += 1
                let image = try Self.read(buffer, format, as: encoding, copy: copy, core: core)
                let mixed = Self.differ(
                    Self.pixel(image, x: first.x, y: first.y),
                    Self.pixel(image, x: settled.x, y: settled.y), by: 8)
                #expect(mixed == (position == .midpoint), "\(position) copy \(copy)")
            }
        }
        core.gpu.releaseClientImports(of: across)
        core.gpu.releaseClientImports(of: down)
        #expect(validation.errorCount == 0)
    }
}
