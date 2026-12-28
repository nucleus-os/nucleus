internal import DmaBufLayout
import Glibc
import NucleusGraphics
internal import NucleusRendering
import RenderModel
import Testing
import Vulkan
import VulkanC

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

/// Translucent client images whose color channels carry alpha in each way a
/// client can declare, on the provisioned render node.
@MainActor
@Suite(.serialized) struct SurfaceAlphaTests {
    private static let (columnWidth, height) = (8, 8)
    private static let alphas: [UInt8] = [0, 40, 128, 220, 255]
    /// Blue, green and red as the surface's color space encodes them.
    private static let color: [Double] = [0.35, 0.6, 0.9]
    private static var width: Int { columnWidth * alphas.count }

    private static let gamma = 2.2
    private static let wide = SurfaceColorSpace.parametric(
        primaries: .displayP3, transfer: .curve(.power(Float(gamma))))

    private static func light(_ value: Double, in space: SurfaceColorSpace) -> Double {
        guard space.isSRGB else { return pow(value, gamma) }
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func encoded(_ light: Double, in space: SurfaceColorSpace) -> Double {
        guard space.isSRGB else { return pow(light, 1 / gamma) }
        return light <= 0.0031308 ? light * 12.92 : 1.055 * pow(light, 1 / 2.4) - 0.055
    }

    /// `color` at `alpha` as a buffer in `mode` stores it.
    private static func stored(
        _ alpha: UInt8, _ mode: SurfaceAlpha, in space: SurfaceColorSpace
    ) -> [UInt8] {
        let coverage = Double(alpha) / 255
        return color.map { value in
            let channel =
                switch mode {
                case .premultiplied: value * coverage
                case .premultipliedLight: encoded(light(value, in: space) * coverage, in: space)
                case .straight: value
                }
            return UInt8((channel * 255).rounded())
        } + [alpha]
    }

    /// Fill `bytes`, whose rows are `stride` apart, with a column for each
    /// alpha.
    private static func fill(
        _ bytes: UnsafeMutableRawBufferPointer, stride: Int, _ mode: SurfaceAlpha,
        in space: SurfaceColorSpace
    ) {
        for (column, alpha) in alphas.enumerated() {
            let pixel = stored(alpha, mode, in: space)
            for y in 0..<height {
                for x in 0..<columnWidth {
                    let start = y * stride + (column * columnWidth + x) * 4
                    for channel in 0..<4 { unsafe bytes[start + channel] = pixel[channel] }
                }
            }
        }
    }

    private static func mapped(
        _ descriptor: Int32, byteCount: Int, _ body: (UnsafeMutableRawBufferPointer) -> Void
    ) throws {
        let memory = unsafe mmap(
            nil, byteCount, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0)
        try requireTrue(unsafe memory != MAP_FAILED, "could not map the client's memory")
        unsafe body(UnsafeMutableRawBufferPointer(start: memory, count: byteCount))
        unsafe munmap(memory, byteCount)
    }

    private static func buffer(
        device: VulkanDeviceLifetime, _ mode: SurfaceAlpha, in space: SurfaceColorSpace
    ) throws -> VulkanDmaBuf {
        var refusal = ""
        let buffer = try requireValue(
            VulkanDmaBuf.allocate(
                device: device, width: UInt32(width), height: UInt32(height),
                format: vulkanFormatForDrm(DrmFourcc.argb8888),
                usage: DmaBufImageUse.sampled.usage.rawValue, modifiers: [0], hostCached: true,
                report: { refusal = $0 }),
            "could not allocate linear memory: \(refusal)")
        let end = lseek(buffer.fileDescriptor, 0, SEEK_END)
        try requireTrue(end > 0, "unexpected memory")
        try unsafe mapped(buffer.fileDescriptor, byteCount: Int(end)) { bytes in
            let plane = buffer.planes[0]
            unsafe fill(
                UnsafeMutableRawBufferPointer(rebasing: bytes[Int(plane.offset)...]),
                stride: Int(plane.rowPitch), mode, in: space)
        }
        return buffer
    }

    /// One pixel of each column as the renderer shows `surface`.
    private static func shown(
        _ surface: UInt64, copy: UInt64, core: RenderCore<VulkanRenderGPU>
    ) throws -> [[Int]] {
        var read: RenderCorePixelCapture?
        try requireTrue(
            core.beginReadSurfaceTextureBGRA(copy, clientSurfaceID: surface) { read = $0 },
            "could not read the surface")
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while core.hasPendingCaptureWork, ContinuousClock.now < deadline {
            core.pollWork()
            sched_yield()
        }
        let image = try requireValue(read, "the surface has no pixels")
        return alphas.indices.map { column in
            let start = (height / 2 * image.width + column * columnWidth + columnWidth / 2) * 4
            return image.pixels[start..<(start + 4)].map(Int.init)
        }
    }

    private static func differ(_ a: [[Int]], _ b: [[Int]]) -> Bool {
        zip(a.joined(), b.joined()).contains { abs($0 - $1) > 2 }
    }

    /// A buffer in each mode shows what its premultiplied equivalent shows,
    /// in the working space and in another, and one buffer reads anew when
    /// its client declares another mode.
    @Test(arguments: Composing.allCases)
    func gpuDRM_everyAlphaModeShowsTheSamePicture(_ composing: Composing) throws {
        let node = try ExternalImageDmaBufTests.NodeCore(
            applicationName: "SurfaceAlphaTests", enableValidation: true,
            makeComposer: composing.maker)
        let core = node.core
        defer {
            core.waitForGpuIdle()
            withExtendedLifetime(node) {}
        }
        let validation = try #require(core.gpu.device.instance.validation)
        let surface: UInt64 = 7
        var copy: UInt64 = 0
        func shown() throws -> [[Int]] {
            copy += 1
            return try Self.shown(surface, copy: copy, core: core)
        }
        for space in [SurfaceColorSpace.sRGB, Self.wide] {
            var reference: [[Int]]?
            for mode in SurfaceAlpha.allCases {
                let buffer = try Self.buffer(device: core.gpu.device, mode, in: space)
                core.setClientSurfaceColor(
                    clientSurfaceID: surface, SurfaceColor(space: space, alpha: mode))
                try requireTrue(
                    core.registerSurfaceTexture(
                        clientSurfaceID: surface, fd: buffer.fileDescriptor,
                        width: UInt32(Self.width), height: UInt32(Self.height),
                        drmFormat: DrmFourcc.argb8888, modifier: buffer.modifier,
                        planes: buffer.planes.map {
                            DmaBufPlane(offset: $0.offset, rowPitch: $0.rowPitch)
                        },
                        contentGeneration: core.freshContentGeneration(), bufferIdentity: buffer,
                        client: 1, encoding: .undeclared),
                    "the buffer did not import")
                let pixels = try shown()
                let expected = reference ?? pixels
                reference = expected
                #expect(!Self.differ(pixels, expected), "\(mode): \(pixels), not \(expected)")
                if space.isSRGB {
                    let equivalent = Self.alphas.map {
                        Self.stored($0, .premultiplied, in: space).map(Int.init)
                    }
                    #expect(!Self.differ(pixels, equivalent), "\(mode): \(pixels)")
                }

                // The same image under every other mode and back.
                for other in SurfaceAlpha.allCases where other != mode {
                    core.setClientSurfaceColor(
                        clientSurfaceID: surface, SurfaceColor(space: space, alpha: other))
                    #expect(try Self.differ(shown(), pixels), "\(mode) read as \(other)")
                }
                core.setClientSurfaceColor(
                    clientSurfaceID: surface, SurfaceColor(space: space, alpha: mode))
                #expect(try !Self.differ(shown(), pixels), "\(mode) read again")
                core.releaseSurfaceTexture(clientSurfaceID: surface)
                core.waitForGpuIdle()
                core.releaseRetiredGpuResources()
                core.gpu.releaseClientImports(of: buffer)
            }
        }
        #expect(validation.errorCount == 0)
    }

    /// An image a client shares through memory shows the same way.
    @Test(arguments: Composing.allCases)
    func gpuDRM_uploadsCarryAlphaAsDeclared(_ composing: Composing) throws {
        let node = try ExternalImageDmaBufTests.NodeCore(
            applicationName: "SurfaceAlphaUploadTests", enableValidation: true,
            makeComposer: composing.maker)
        let core = node.core
        defer {
            core.waitForGpuIdle()
            withExtendedLifetime(node) {}
        }
        let validation = try #require(core.gpu.device.instance.validation)
        let equivalent = Self.alphas.map {
            Self.stored($0, .premultiplied, in: .sRGB).map(Int.init)
        }
        for (index, mode) in SurfaceAlpha.allCases.enumerated() {
            let surface = UInt64(index + 1)
            let stride = Self.width * 4
            let staging = try requireValue(
                core.makeClientStaging(byteCount: stride * Self.height),
                "the renderer stages no images")
            try unsafe Self.mapped(staging.descriptor, byteCount: staging.byteCount) { bytes in
                unsafe Self.fill(bytes, stride: stride, mode, in: .sRGB)
            }
            let upload = try requireValue(
                ClientUpload(
                    staging: staging, width: Self.width, height: Self.height, stride: stride,
                    format: .premultipliedBGRA, rows: nil, lease: nil,
                    receipt: ClientUploadReceipt()),
                "could not describe the upload")
            try requireTrue(
                core.registerClientUpload(clientSurfaceID: surface, upload: upload),
                "the renderer refused the upload")
            core.setClientSurfaceColor(
                clientSurfaceID: surface, SurfaceColor(space: .sRGB, alpha: mode))
            let pixels = try Self.shown(surface, copy: UInt64(index + 1), core: core)
            #expect(!Self.differ(pixels, equivalent), "\(mode): \(pixels), not \(equivalent)")
            core.releaseSurfaceTexture(clientSurfaceID: surface)
        }
        #expect(validation.errorCount == 0)
    }
}
