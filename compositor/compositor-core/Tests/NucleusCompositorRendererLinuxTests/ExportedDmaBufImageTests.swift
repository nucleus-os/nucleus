internal import NucleusDmaBufLayout
import Glibc
import NucleusSkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import NucleusCompositorRendererLinux
@testable import NucleusRenderer
@testable import NucleusRendererVulkan

/// A Wayland client's backing store: a render target the renderer allocates
/// and exports as a DMA-BUF, in a modifier from an explicit list, whose
/// completion fence the frame's submission signals.
@Suite struct ExportedDmaBufImageTests {
    @Test(arguments: [DrmFourcc.argb8888, DrmFourcc.abgr16161616f])
    func gpuDRM_anExportedImageRendersAndImportsElsewhere(_ drmFormat: UInt32) throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .platformDefault,
            applicationName: "ExportedDmaBufImageTests"
        ) { device, context, recorder in
            try unsafe Self.renderAndImport(
                drmFormat, device: device, context: context, recorder: recorder)
        }
    }

    static func renderAndImport(
        _ drmFormat: UInt32, device: VulkanDeviceLifetime,
        context: nucleus.skia.GraphiteContext, recorder: nucleus.skia.Recorder
    ) throws {
        do {
            let renderable = device.dmaBufFormats(.renderTarget)
                .filter { $0.format == drmFormat }.map(\.modifier)
            try requireTrue(!renderable.isEmpty, "the device renders into no \(drmFormat)")
            // A list holding one modifier leaves the driver no choice.
            for modifiers in [renderable, [renderable[0]]] {
                let image = try requireValue(
                    ExportedDmaBufImage.allocate(
                        device: device, width: 64, height: 48, drmFormat: drmFormat,
                        modifiers: modifiers),
                    "allocating an exported \(drmFormat) image failed")
                #expect(modifiers.contains(image.modifier))
                #expect(image.width == 64 && image.height == 48)
                #expect(!image.planes.isEmpty && image.planes[0].rowPitch >= 64)
                #expect(fcntl(image.fileDescriptor, F_GETFD) != -1)

                // The frame draws into it and signals its completion fence.
                let completion = try requireValue(
                    RenderCompletionSemaphore(device: device), "no completion semaphore")
                let target = image.frameTarget(signaling: completion)
                #expect(unsafe target.signalSemaphore == completion.semaphore)
                let params = unsafe ScanoutImageParams(
                    image: target.image, memory: nil, allocSize: 0,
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
                let signal = unsafe UInt(bitPattern: UnsafeMutableRawPointer(completion.semaphore))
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
                let imported = unsafe importDmaBufImage(
                    device: device,
                    descriptor: DmaBufImageDescriptor(
                        fd: dup(image.fileDescriptor), width: image.width,
                        height: image.height, drmFormat: drmFormat,
                        modifier: image.modifier, planes: image.planes, use: .sampled))
                let importedLayout = unsafe imported != nil
                #expect(importedLayout, "the exported layout did not import")
            }
        }
    }

    @Test func gpuDRM_aModifierOutsideTheDevicesListIsRefused() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .platformDefault,
            applicationName: "ExportedDmaBufImageTests"
        ) { device, _, _ in
            let invalid: UInt64 = 0x00ff_ffff_ffff_fff1
            #expect(
                ExportedDmaBufImage.allocate(
                    device: device, width: 16, height: 16, drmFormat: DrmFourcc.argb8888,
                    modifiers: [invalid]) == nil)
            #expect(
                ExportedDmaBufImage.allocate(
                    device: device, width: 16, height: 16, drmFormat: DrmFourcc.argb8888,
                    modifiers: []) == nil)
        }
    }
}
