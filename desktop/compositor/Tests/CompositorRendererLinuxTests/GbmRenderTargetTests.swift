import Dispatch
import Drm
import Gbm
internal import DmaBufLayout
import Glibc
import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

/// The application allocates scanout storage before Vulkan imports it.
@Suite struct GbmRenderTargetTests {
    @Test(arguments: [DrmFourcc.argb8888, DrmFourcc.abgr16161616f])
    func gpuDRM_aGbmTargetRendersAndImportsElsewhere(_ drmFormat: UInt32) throws {
        let path = try requireProvisionedDrmRenderNode()
        let node = try requireValue(DrmDeviceLifetime(openingNode: path), "no render node")
        let gbm = try requireValue(GbmDevice(node), "no GBM device")
        let identity = try ScanoutBufferTests.renderNodeIdentity(node.fileDescriptor)
        try unsafe withRequiredVulkanGraphite(
            presentation: .dmaBuf,
            applicationName: "GbmRenderTargetTests",
            queueFamilyQualification: { getProperties, physical, _ in
                unsafe ScanoutBufferTests.physicalDevice(
                    physical, belongsToRenderNode: identity, getProperties: getProperties)
            }
        ) { device, context, recorder in
            try unsafe Self.renderAndImport(
                drmFormat, gbm: gbm, device: device, context: context, recorder: recorder)
        }
    }

    static func renderAndImport(
        _ drmFormat: UInt32, gbm: GbmDevice, device: VulkanDeviceLifetime,
        context: nucleus.skia.GraphiteContext, recorder: nucleus.skia.Recorder
    ) throws {
        do {
            let renderable = device.dmaBufFormats(.renderTarget)
                .filter { $0.format == drmFormat }.map(\.modifier)
            try requireTrue(!renderable.isEmpty, "the device renders into no \(drmFormat)")
            var modifiers = renderable
            for _ in 0..<2 {
                let image = try requireValue(
                    GbmRenderTarget(
                        device: device, gbm: gbm, width: 64, height: 48, drmFormat: drmFormat,
                        modifiers: modifiers),
                    "allocating an exported \(drmFormat) image failed")
                #expect(modifiers.contains(image.modifier))
                modifiers = [image.modifier]
                #expect(image.width == 64 && image.height == 48)
                #expect(!image.planes.isEmpty && image.planes[0].rowPitch >= 64)
                #expect(fcntl(image.fileDescriptor, F_GETFD) != -1)

                // The frame draws into it and signals its completion fence.
                let completion = try requireValue(
                    RenderCompletionSemaphore(device: device), "no completion semaphore")
                let target = image.frameTarget(signaling: completion)
                #expect(target.signalSemaphore == completion.semaphore)
                let params = unsafe ScanoutImageParams(
                    image: target.image.handle.raw, memory: nil, allocSize: 0,
                    width: target.width, height: target.height, format: target.format,
                    tiling: target.tiling, initialLayout: target.initialLayout,
                    usageFlags: target.usageFlags, queueFamilyIndex: target.queueFamily,
                    hasAlpha: target.hasAlpha)
                let surface = unsafe ScanoutSurface.wrap(
                    recorder: recorder, params: params)
                try requireTrue(unsafe surface.isValid(), "Graphite rejected the exported image")
                var color = nucleus.skia.Color()
                color.r = 0.25
                color.g = 0.5
                color.b = 0.75
                color.a = 1
                unsafe surface.getCanvas().clear(color)
                let recording = unsafe recorder.snapRecording()
                let signal = unsafe UInt(
                    bitPattern: UnsafeMutableRawPointer(completion.semaphore.handle.raw))
                let waits: [UInt] = []
                let submitted = unsafe context.submitWithSemaphores(
                    recording, waits.span, signal, 1, false)
                try requireTrue(submitted.isOk(), "submitting the frame failed")
                let fence = try requireValue(
                    completion.exportSyncFile(), "the completion fence did not export")
                var readable = pollfd(fd: fence, events: Int16(POLLIN), revents: 0)
                #expect(unsafe poll(&readable, 1, 5_000) == 1, "the frame never completed")
                close(fence)
                _ = unsafe waitForGraphiteSerial(context: context, serial: 1)
                let pixels = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "reading the exported image back failed")
                #expect(pixels[0] >= 60 && pixels[0] <= 68)
                #expect(pixels[1] >= 124 && pixels[1] <= 132)
                #expect(pixels[2] >= 188 && pixels[2] <= 196)

                // Another importer, such as the compositor, samples the same
                // memory from the exported descriptor and layout.
                let imported = importDmaBufImage(
                    device: device,
                    descriptor: DmaBufImageDescriptor(
                        fd: dup(image.fileDescriptor), width: image.width,
                        height: image.height, drmFormat: drmFormat,
                        modifier: image.modifier, planes: image.planes, use: .sampled))
                let importedLayout = imported != nil
                #expect(importedLayout, "the exported layout did not import")
            }
        }
    }

    /// Compare allocation only. The Vulkan-export control must never reach
    /// a display. Keep three imports alive across each size transition.
    @Test func gpuDRM_retiringGbmTargetsReleaseTheirDescriptors() throws {
        let path = try requireProvisionedDrmRenderNode()
        let node = try requireValue(DrmDeviceLifetime(openingNode: path), "no render node")
        let gbm = try requireValue(GbmDevice(node), "no GBM device")
        let identity = try ScanoutBufferTests.renderNodeIdentity(node.fileDescriptor)
        #expect(!node.matches(0))
        try unsafe withRequiredVulkanGraphite(
            presentation: .dmaBuf, applicationName: "GbmRenderTargetTests",
            queueFamilyQualification: { getProperties, physical, _ in
                unsafe ScanoutBufferTests.physicalDevice(
                    physical, belongsToRenderNode: identity, getProperties: getProperties)
            }
        ) { device, _, _ in
            let format = DrmFourcc.argb8888
            let modifiers = device.dmaBufFormats(.renderTarget)
                .filter { $0.format == format }.map(\.modifier)
            var pool: [GbmRenderTarget] = []
            for width: UInt32 in [3840, 1920, 3840] {
                let height = width * 9 / 16
                for _ in 0..<3 {
                    if pool.count == 3 {
                        let retired = pool.removeFirst().fileDescriptor
                        #expect(fcntl(retired, F_GETFD) == -1 && errno == EBADF)
                    }
                    let start = DispatchTime.now().uptimeNanoseconds
                    let image = try requireValue(
                        GbmRenderTarget(
                            device: device, gbm: gbm, width: width, height: height,
                            drmFormat: format, modifiers: modifiers), "GBM allocation failed")
                    let imported = DispatchTime.now().uptimeNanoseconds
                    pool.append(image)
                    let bytes = lseek(image.fileDescriptor, 0, SEEK_END)
                    #expect(bytes >= Int(width * height * 4))
                    #expect(lseek(image.fileDescriptor, 0, SEEK_SET) == 0)
                    let before = DispatchTime.now().uptimeNanoseconds
                    let control = VulkanDmaBuf.allocate(
                        device: device, width: width, height: height,
                        format: vulkanFormatForDrm(format),
                        usage: DmaBufImageUse.renderTarget.usage.rawValue,
                        modifiers: [image.modifier], report: { print($0) })
                    let after = DispatchTime.now().uptimeNanoseconds
                    print(
                        "width=\(width) bytes=\(bytes) import_ns=\(imported - start) export_ns=\(control == nil ? 0 : after - before)"
                    )
                }
            }
        }
    }

    @Test func gpuDRM_aModifierOutsideTheDevicesListIsRefused() throws {
        let path = try requireProvisionedDrmRenderNode()
        let node = try requireValue(DrmDeviceLifetime(openingNode: path), "no render node")
        let gbm = try requireValue(GbmDevice(node), "no GBM device")
        let identity = try ScanoutBufferTests.renderNodeIdentity(node.fileDescriptor)
        try unsafe withRequiredVulkanGraphite(
            presentation: .dmaBuf,
            applicationName: "GbmRenderTargetTests",
            queueFamilyQualification: { getProperties, physical, _ in
                unsafe ScanoutBufferTests.physicalDevice(
                    physical, belongsToRenderNode: identity, getProperties: getProperties)
            }
        ) { device, _, _ in
            let invalid: UInt64 = 0x00ff_ffff_ffff_fff1
            #expect(
                GbmRenderTarget(
                    device: device, gbm: gbm, width: 16, height: 16, drmFormat: DrmFourcc.argb8888,
                    modifiers: [invalid]) == nil)
            #expect(
                GbmRenderTarget(
                    device: device, gbm: gbm, width: 16, height: 16, drmFormat: DrmFourcc.argb8888,
                    modifiers: []) == nil)
        }
    }
}
