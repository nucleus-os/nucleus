internal import DmaBufLayout
import Drm
import FrameExecution
import Foundation
import Glibc
import RenderModel
import CompositorDrmC
import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

// scanout-usage constraint is wired into the descriptor and that the plane-layout
// packing behaves. The mandatory GPU+GBM lane opens a DRM render node, creates
// a GBM device, allocates a renderable BO, imports it as a Vulkan image over the
// SAME Vulkan device, wraps it as a Graphite render-target surface, clears + draws
// a known color, reads it back, and releases it — proving the full GBM → Vulkan
// → Skia round-trip.
@Suite struct ScanoutBufferTests {
    @Test func scanoutUsageAndPlanePacking() {
        #expect(
            DrmFramebuffer.explicitModifierFlags == UInt32(DRM_MODE_FB_MODIFIERS),
            "explicit framebuffer modifiers must opt in through the addfb2 flag")
        // A render-target import carries Graphite's render-target usage (color
        // and input attachment) plus transfer-source for readback.
        let probeDesc = DmaBufImageDescriptor(
            fd: -1, width: 64, height: 64, drmFormat: DrmFourcc.xrgb8888,
            modifier: 0, planes: [DmaBufPlane(offset: 0, rowPitch: 256)], use: .renderTarget)
        #expect(
            probeDesc.use.usage.contains(.colorAttachmentBit)
                && probeDesc.use.usage.contains(.inputAttachmentBit)
                && probeDesc.use.usage.contains(.transferSrcBit),
            "render-target imports are drawable and readable")

        // Plane-layout packing: a single-plane XRGB layout marshals offset/stride.
        let layout = GbmPlaneLayout(offset: 0, stride: 256, handle: 7)
        #expect(
            layout.offset == 0 && layout.stride == 256 && layout.handle == 7, "plane-layout-fields")
        let planesAsDmaBuf = [layout].map {
            DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
        }
        #expect(
            planesAsDmaBuf.count == 1 && planesAsDmaBuf[0].rowPitch == 256, "plane-layout-to-dmabuf"
        )
    }

    @Test func gpuDRM_gbmRoundTrip() throws {
        try unsafe Self.withScanoutDevice(Self.runGbmImport)
    }

    /// Open GBM and Graphite on the same provisioned render node.
    static func withScanoutDevice(
        _ run: (
            GbmDeviceLifetime, VulkanDeviceLifetime, nucleus.skia.GraphiteContext,
            nucleus.skia.Recorder
        ) throws -> Void
    ) throws {
        let renderPath = try requireProvisionedDrmRenderNode()
        guard let drm = DrmDeviceLifetime(openingNode: renderPath) else {
            throw VulkanLaneTestFailure.requirement(
                "could not open required DRM render node \(renderPath)")
        }
        guard let gbm = GbmDeviceLifetime(drm: drm) else {
            throw VulkanLaneTestFailure.requirement(
                "GBM rejected required render node \(renderPath)")
        }
        let renderIdentity = try Self.renderNodeIdentity(drm.fileDescriptor)

        // Bring up the Vulkan device the Graphite context will use. The GBM
        // allocation and this device are required to be the same physical GPU.
        try unsafe withRequiredVulkanGraphite(
            presentation: .dmaBuf,
            applicationName: "ScanoutBufferTests",
            queueFamilyQualification: { getProperties, physicalDevice, _ in
                unsafe Self.physicalDevice(
                    physicalDevice,
                    belongsToRenderNode: renderIdentity,
                    getProperties: getProperties)
            }
        ) { device, context, recorder in
            try unsafe run(gbm, device, context, recorder)
        }
    }

    /// Read only after the last reuse. A readback between draws would
    /// introduce a layout transition absent from the presentation path.
    @Test func gpuDRM_finalPassPreservesPixelsAcrossRewrap() throws {
        try unsafe Self.withScanoutDevice { gbm, device, context, recorder in
            let format = DrmFourcc.xrgb8888
            let modifiers = device.dmaBufFormats(.renderTarget)
                .filter { $0.format == format }.map(\.modifier)
            let pass = try requireValue(
                unsafe FinalPass(
                    recorder: recorder, storage: ImageStorage(limits: .init(deviceBytes: 0))),
                "no final pass")
            let pipeline = OutputColorPipeline(
                color: .sRGBDefault, nightLightKelvin: 4000, targetBits: 8)
            let history = FinalPassHistory()
            let buffers = try (0..<3).map { _ in
                try requireValue(
                    ScanoutBuffer.allocate(
                        gbm: gbm, drmFormat: format, width: 64, height: 64,
                        modifiers: modifiers, usage: .renderableOnly, device: device),
                    "no render target")
            }
            var reference = [UInt8]()
            for (index, slot) in [0, 1, 2, 0].enumerated() {
                let frame = min(index, 2)
                let buffer = buffers[slot]
                let target = history.target(for: buffer)
                let damage = RegionRect(x: Int32(frame * 20), y: 7, width: 10, height: 35)
                let repair = target.begin(
                    pipeline: pipeline, damage: index == 3 ? Region() : Region(damage))
                if index == 3 {
                    #expect(
                        repair
                            == Region(rectangles: [
                                RegionRect(x: 20, y: 7, width: 10, height: 35),
                                RegionRect(x: 40, y: 7, width: 10, height: 35),
                            ]))
                } else {
                    #expect(repair == nil)
                }
                var halves = [UInt16]()
                for y in 0..<64 {
                    for x in 0..<64 {
                        let inside = x < frame * 20 + 10 && x % 20 < 10 && (7..<42).contains(y)
                        let pixel: [Float16] = [
                            Float16(x) / 64, Float16(y) / 64, inside ? 1 : 0, 1,
                        ]
                        halves += pixel.map(\.bitPattern)
                    }
                }
                let raster = nucleus.skia.makeRasterImageRGBAHalf(64, 64, halves.span)
                let source = unsafe recorder.makeTextureImage(raster)
                let params = unsafe ScanoutImageParams(
                    image: buffer.imageHandle.handle.raw, memory: nil, allocSize: 0,
                    width: 64, height: 64, format: vulkanFormatForDrm(format),
                    tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
                    initialLayout: repair == nil
                        ? VK_IMAGE_LAYOUT_UNDEFINED : VK_IMAGE_LAYOUT_GENERAL,
                    usageFlags: DmaBufImageUse.renderTarget.usage,
                    queueFamilyIndex: device.graphicsQueueFamily, hasAlpha: false)
                let surface = unsafe ScanoutSurface.wrap(recorder: recorder, params: params)
                try requireTrue(
                    unsafe pass.draw(
                        source, onto: surface, outputID: 1, pipeline: pipeline, repair: repair),
                    "conversion failed")
                let waits = [UInt64]()
                let serial = UInt64(index + 1)
                try requireTrue(
                    unsafe context.submitTransitioningTarget(
                        surface, recorder.snapRecording(), waits.span, 0,
                        VK_IMAGE_LAYOUT_GENERAL.rawValue,
                        device.graphicsQueueFamily, serial, false
                    ).isOk(), "submit failed")
                target.submitted()
                try requireTrue(
                    unsafe waitForGraphiteSerial(context: context, serial: serial), "wait failed")
                if index >= 2 {
                    let bytes = try requireValue(
                        unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                        "readback failed")
                    if index == 2 {
                        #expect(bytes[0] != bytes[(10 * 64 + 20) * 4])
                        reference = bytes
                    } else {
                        #expect(bytes == reference)
                    }
                }
            }
        }
    }

    /// Allocate a renderable GBM buffer, import it as a Vulkan image, wrap +
    /// draw + read back over the live Graphite context, then release it.
    static func runGbmImport(
        gbm: GbmDeviceLifetime, device: VulkanDeviceLifetime,
        context: nucleus.skia.GraphiteContext, recorder: nucleus.skia.Recorder
    ) throws {
        let width: UInt32 = 64
        let height: UInt32 = 64
        let graphicsFamily = device.graphicsQueueFamily

        // Allocate the scanout buffer from the device's render-target modifiers,
        // as an output does. A render node has no DRM master, so the buffer is
        // renderable only (no GBM_BO_USE_SCANOUT); the GPU half is fully
        // exercised without KMS master.
        let modifiers = device.dmaBufFormats(.renderTarget)
            .filter { $0.format == DrmFourcc.xrgb8888 }
            .map(\.modifier)
        try requireTrue(!modifiers.isEmpty, "the device renders into no XRGB8888 dma-buf")
        guard
            let buffer = ScanoutBuffer.allocate(
                gbm: gbm,
                drmFormat: DrmFourcc.xrgb8888,
                width: width, height: height,
                modifiers: modifiers,
                usage: .renderableOnly,
                device: device
            )
        else {
            throw VulkanLaneTestFailure.requirement(
                "GBM allocation or DMA-BUF Vulkan import failed")
        }

        // Wrap the imported image as a Graphite render-target surface, draw a known
        // color, submit, and read it back.
        do {
            let params = unsafe ScanoutImageParams(
                image: buffer.imageHandle.handle.raw,
                memory: nil,
                allocSize: 0,
                width: Int32(width),
                height: Int32(height),
                format: vulkanFormatForDrm(buffer.drmFormat),
                tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
                initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
                usageFlags: DmaBufImageUse.renderTarget.usage,
                queueFamilyIndex: graphicsFamily,
                hasAlpha: false)

            let surface = unsafe ScanoutSurface.wrap(recorder: recorder, params: params)
            let surfaceIsValid = unsafe surface.isValid()
            try requireTrue(
                surfaceIsValid,
                "Graphite rejected the imported GBM image")

            let canvas = unsafe surface.getCanvas()
            var color = nucleus.skia.Color()
            color.r = 0.25
            color.g = 0.5
            color.b = 0.75
            color.a = 1
            unsafe canvas.clear(color)
            var paint = nucleus.skia.Paint()
            paint.color = color
            paint.alpha = 1
            unsafe canvas.drawRect(
                nucleus.skia.RectF(x: 8, y: 8, width: 16, height: 16), paint)

            let recording = unsafe recorder.snapRecording()
            let submissionCompleted = unsafe submitGraphiteAndWait(
                context: context, recording: recording, serial: 1)
            try requireTrue(
                submissionCompleted,
                "GBM image submission did not complete")
            let pixels = try requireValue(
                unsafe readGraphiteSurfaceRGBA(
                    context: context, surface: surface),
                "GBM image readback failed")
            #expect(pixels.count == Int(width * height * 4))
            #expect(pixels[0] >= 60 && pixels[0] <= 68)
            #expect(pixels[1] >= 124 && pixels[1] <= 132)
            #expect(pixels[2] >= 188 && pixels[2] <= 196)
            #expect(pixels[3] >= 250)
        }
        // Releasing the buffer and the surface in either order is safe: each
        // retains its own device.
    }

    static func renderNodeIdentity(_ fd: Int32) throws -> (major: Int64, minor: Int64) {
        var deviceStat = stat()
        let statSucceeded = unsafe fstat(fd, &deviceStat) == 0
        try requireTrue(statSucceeded, "fstat failed for DRM render node")
        let deviceID = UInt64(deviceStat.st_rdev)
        return (
            Int64(((deviceID >> 8) & 0xfff) | ((deviceID >> 32) & ~0xfff)),
            Int64((deviceID & 0xff) | ((deviceID >> 12) & ~0xff))
        )
    }

    static func physicalDevice(
        _ physicalDevice: VkPhysicalDevice,
        belongsToRenderNode identity: (major: Int64, minor: Int64),
        getProperties: PFN_vkGetPhysicalDeviceProperties2
    ) -> Bool {
        let drm = unsafe vulkanDRMProperties(physicalDevice, query: getProperties)
        return unsafe drm.hasRender != 0
            && drm.renderMajor == identity.major
            && drm.renderMinor == identity.minor
    }
}
