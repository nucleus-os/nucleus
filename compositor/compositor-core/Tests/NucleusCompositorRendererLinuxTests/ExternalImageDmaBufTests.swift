import Glibc
internal import NucleusAppHostProtocols
import NucleusDmaBuf
import NucleusRenderModel
import NucleusWindowClientRender
import Testing
import Vulkan
import VulkanC

@testable import NucleusCompositorRendererLinux
@testable import NucleusRenderer
@testable import NucleusRendererVulkan

private struct IgnoredWakeSink: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

/// Records which frames were released, in order.
@MainActor
private final class ReleaseLog {
    private(set) var released: [String] = []
    func handler(_ name: String) -> @MainActor () -> Void {
        { [self] in released.append(name) }
    }
}

/// The Linux window client's external-image service on a real Vulkan render
/// core: GBM buffers on the provisioned render node import through
/// `registerSurfaceTexture`, a replaced frame is released once the core
/// reports its retirement complete, a returned surface releases its current
/// frame, and shutdown releases the rest.
@MainActor
@Suite(.serialized) struct ExternalImageDmaBufTests {
    @Test func gpuDRM_externalFramesImportAndReleaseInOrder() throws {
        let renderPath = try requireProvisionedDrmRenderNode()
        guard let drmFd = DrmDeviceFd(openingNode: renderPath) else {
            throw VulkanLaneTestFailure.requirement(
                "could not open required DRM render node \(renderPath)")
        }
        guard let gbm = GbmDevice(borrowingFd: drmFd.fd) else {
            throw VulkanLaneTestFailure.requirement(
                "GBM rejected required render node \(renderPath)")
        }
        let gbmHandle = try unsafe requireValue(gbm.handle, "GBM returned a null device")
        var deviceStat = stat()
        let statSucceeded = unsafe fstat(drmFd.fd, &deviceStat) == 0
        try requireTrue(statSucceeded, "fstat failed for DRM render node")
        let renderDevice = UInt64(deviceStat.st_rdev)
        let identity = try DRMScanoutBufferAllocationTests.renderNodeIdentity(drmFd.fd)

        let bootstrap = try requireValue(
            VulkanBootstrap.create(applicationName: "ExternalImageDmaBufTests"),
            "Vulkan bootstrap failed")
        let resourceHost = SwiftResourceHost()
        let core = try requireValue(
            RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap,
                qualification: .platformProbe { instance, physicalDevice, _ in
                    unsafe DRMScanoutBufferAllocationTests.physicalDevice(
                        physicalDevice.vkPhysicalDevice,
                        belongsToRenderNode: identity,
                        instance: instance.vkInstance)
                },
                store: RetainedTreeStore(resourceHost: resourceHost),
                resourceHost: resourceHost,
                asyncRenderWakeSink: IgnoredWakeSink()),
            "no Vulkan render core on the provisioned render node")
        let images = WindowClientExternalImages(core: core, renderDevice: renderDevice)
        core.onSurfaceReleaseSync = { [weak images] in images?.surfaceReleased($0) }
        #expect(images.dmaBufTarget.renderDevice == renderDevice)

        let log = ReleaseLog()
        do {
            guard
                let firstBuffer = unsafe DRMScanoutBufferAllocation.allocate(
                    gbmDevice: gbmHandle, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                    modifiers: [], usage: .renderableOnly, device: core.gpu.deviceHandle,
                    dispatch: core.gpu.deviceDispatch, keepDmaBufFdForKms: true),
                let secondBuffer = unsafe DRMScanoutBufferAllocation.allocate(
                    gbmDevice: gbmHandle, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                    modifiers: [], usage: .renderableOnly, device: core.gpu.deviceHandle,
                    dispatch: core.gpu.deviceDispatch, keepDmaBufFdForKms: true)
            else {
                throw VulkanLaneTestFailure.requirement(
                    "GBM allocation or DMA-BUF import failed")
            }
            let first = unsafe DmaBufImageFrame.Parts(
                fd: firstBuffer.keptDmaBufFd,
                format: DmaBufFormat(
                    fourcc: firstBuffer.drmFormat, modifier: firstBuffer.modifier),
                planes: firstBuffer.planes.map { ($0.offset, $0.stride) })
            let second = unsafe DmaBufImageFrame.Parts(
                fd: secondBuffer.keptDmaBufFd,
                format: DmaBufFormat(
                    fourcc: secondBuffer.drmFormat, modifier: secondBuffer.modifier),
                planes: secondBuffer.planes.map { ($0.offset, $0.stride) })
            try requireTrue(
                images.dmaBufTarget.formats.contains(first.format),
                "the allocated format is not in the renderer's sampled table")

            let surface = images.makeSurface()
            #expect(images.present(first.frame(log.handler("first")), on: surface))
            #expect(!images.awaitingRelease, "a first frame retires nothing")
            #expect(images.present(second.frame(log.handler("second")), on: surface))
            #expect(images.awaitingRelease)

            core.waitForGpuIdle()
            core.releaseRetiredGpuResources()
            #expect(log.released == ["first"])
            #expect(!images.awaitingRelease)

            let unsampled = DmaBufImageFrame.Parts(
                fd: first.fd,
                format: DmaBufFormat(fourcc: 0x2020_2020, modifier: first.format.modifier),
                planes: first.planes)
            #expect(!images.present(unsampled.frame(log.handler("unsampled")), on: surface))

            images.releaseSurface(surface)
            #expect(images.awaitingRelease)
            core.waitForGpuIdle()
            core.releaseRetiredGpuResources()
            #expect(log.released == ["first", "second"])

            let held = images.makeSurface()
            #expect(images.present(first.frame(log.handler("held")), on: held))

            // The core imported duplicates of the descriptors, so the buffers'
            // own owners can go now; each releases its image, BO and fd.
            _ = unsafe firstBuffer.makeOwner()
            _ = unsafe secondBuffer.makeOwner()
        }
        core.waitForGpuIdle()
        core.shutdownRenderResources()
        images.invalidate()
        #expect(log.released == ["first", "second", "held"], "shutdown releases held frames")
        core.teardownDevice()
    }
}

extension DmaBufImageFrame {
    /// A single-plane buffer's frame fields, reusable across presentations.
    fileprivate struct Parts {
        var fd: Int32
        var format: DmaBufFormat
        var planes: [(offset: UInt32, stride: UInt32)]

        func frame(_ onRelease: @escaping @MainActor () -> Void) -> DmaBufImageFrame {
            DmaBufImageFrame(
                width: 64, height: 64, format: format,
                planes: planes.map {
                    DmaBufImagePlane(fileDescriptor: fd, offset: $0.offset, rowPitch: $0.stride)
                },
                acquireFence: nil, onRelease: onRelease)
        }
    }
}
