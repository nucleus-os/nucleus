import Glibc
internal import NucleusAppHostProtocols
import NucleusDmaBuf
import NucleusFoundation
import NucleusRenderModel
import NucleusSkiaGraphiteBridge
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

        // A client allocates from the format table the compositor advertises,
        // as linux-dmabuf feedback hands it, never with the driver's free choice:
        // a driver may pick a compressed layout the renderer cannot sample. This
        // test also draws each buffer's content on the GPU, so it keeps the
        // advertised modifiers the device can render into as well.
        let renderable = Set(
            core.gpu.renderTargetDmaBufFormats
                .filter { $0.format == DrmFourcc.argb8888 }
                .map(\.modifier))
        let advertised = images.dmaBufTarget.formats
            .filter { $0.fourcc == DrmFourcc.argb8888 && renderable.contains($0.modifier) }
            .map(\.modifier)
        try requireTrue(
            !advertised.isEmpty, "the renderer samples and renders no common ARGB8888 dma-buf")

        // A capture target in a layout the device cannot render into is refused
        // before any import. The client's buffer keeps its descriptor.
        let captureFd = unsafe memfd_create("nucleus-capture-target", 0)
        try requireTrue(
            captureFd >= 0 && ftruncate(captureFd, 64 * 64 * 4) == 0, "capture memfd")
        let refused = core.gpu.importCaptureTarget(
            fd: captureFd, width: 64, height: 64, drmFormat: DrmFourcc.argb8888,
            modifier: drmFormatModInvalid, planes: [DmaBufPlane(offset: 0, rowPitch: 256)])
        #expect(refused == nil, "an implicit layout is no render target")
        #expect(fcntl(captureFd, F_GETFD) != -1, "a refused target leaves the client's fd open")
        close(captureFd)
        let log = ReleaseLog()
        do {
            guard
                let firstBuffer = unsafe DRMScanoutBufferAllocation.allocate(
                    gbmDevice: gbmHandle, drmFormat: DrmFourcc.argb8888, width: 48, height: 48,
                    modifiers: advertised, usage: .renderableOnly, device: core.gpu.deviceHandle,
                    dispatch: core.gpu.deviceDispatch, keepDmaBufFdForKms: true),
                let outputBuffer = unsafe DRMScanoutBufferAllocation.allocate(
                    gbmDevice: gbmHandle, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                    modifiers: advertised, usage: .renderableOnly, device: core.gpu.deviceHandle,
                    dispatch: core.gpu.deviceDispatch, keepDmaBufFdForKms: false),
                let secondBuffer = unsafe DRMScanoutBufferAllocation.allocate(
                    gbmDevice: gbmHandle, drmFormat: DrmFourcc.argb8888, width: 32, height: 32,
                    modifiers: advertised, usage: .renderableOnly, device: core.gpu.deviceHandle,
                    dispatch: core.gpu.deviceDispatch, keepDmaBufFdForKms: true)
            else {
                throw VulkanLaneTestFailure.requirement(
                    "GBM allocation or DMA-BUF import failed")
            }
            // A capture into a client buffer imports duplicates: the client's
            // descriptor stays open for the buffer that owns it.
            do {
                let clientFd = unsafe firstBuffer.keptDmaBufFd
                let target = unsafe core.gpu.importCaptureTarget(
                    fd: clientFd, width: 48, height: 48, drmFormat: DrmFourcc.argb8888,
                    modifier: firstBuffer.modifier,
                    planes: firstBuffer.planes.map {
                        DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                    })
                #expect(target != nil, "a render-target layout imports as a capture target")
                #expect(fcntl(clientFd, F_GETFD) != -1, "a capture target borrows the client's fd")
            }
            // A noncopyable buffer cannot be consumed in a `defer`, so the
            // frames are checked while borrowing the buffers, which are
            // released afterwards on every path.
            var failure: (any Error)?
            do {
                try unsafe checkFrames(
                    first: firstBuffer, second: secondBuffer, output: outputBuffer,
                    images: images, core: core, log: log)
            } catch {
                failure = error
            }
            core.waitForGpuIdle()
            _ = unsafe firstBuffer.makeOwner()
            _ = unsafe secondBuffer.makeOwner()
            _ = unsafe outputBuffer.makeOwner()
            if let failure { throw failure }
        }
        core.waitForGpuIdle()
        core.shutdownRenderResources()
        images.invalidate()
        #expect(log.released == ["first", "second", "held"], "shutdown releases held frames")
        core.teardownDevice()
    }

    private func checkFrames(
        first firstBuffer: borrowing DRMScanoutBufferAllocation,
        second secondBuffer: borrowing DRMScanoutBufferAllocation,
        output outputBuffer: borrowing DRMScanoutBufferAllocation,
        images: WindowClientExternalImages,
        core: RenderCore<VulkanRenderGPU>, log: ReleaseLog
    ) throws {
        var green = nucleus.skia.Color()
        green.g = 1
        green.a = 1
        let firstReady = try unsafe paint(firstBuffer, size: 48, color: green, core: core)
        defer {
            core.waitForGpuIdle()
            withExtendedLifetime(firstReady) {}
        }
        var magenta = nucleus.skia.Color()
        magenta.r = 1
        magenta.b = 1
        magenta.a = 1
        let secondReady = try unsafe paint(secondBuffer, size: 32, color: magenta, core: core)
        defer {
            core.waitForGpuIdle()
            withExtendedLifetime(secondReady) {}
        }

        let first = unsafe DmaBufImageFrame.Parts(
            fd: firstBuffer.keptDmaBufFd,
            format: DmaBufFormat(
                fourcc: firstBuffer.drmFormat, modifier: firstBuffer.modifier),
            planes: firstBuffer.planes.map { ($0.offset, $0.stride) }, width: 48, height: 48)
        let second = unsafe DmaBufImageFrame.Parts(
            fd: secondBuffer.keptDmaBufFd,
            format: DmaBufFormat(
                fourcc: secondBuffer.drmFormat, modifier: secondBuffer.modifier),
            planes: secondBuffer.planes.map { ($0.offset, $0.stride) }, width: 32, height: 32)
        try requireTrue(
            images.dmaBufTarget.formats.contains(first.format),
            "the allocated format \(first.format) is not in the renderer's sampled table "
                + "\(images.dmaBufTarget.formats.filter { $0.fourcc == first.format.fourcc })")

        let surface = images.makeSurface()
        #expect(
            images.present(
                first.frame(acquireFence: firstReady.syncFd, log.handler("first")), on: surface)
        )
        #expect(!images.awaitingRelease, "a first frame retires nothing")
        let target = unsafe VulkanFrameTarget(
            image: outputBuffer.image.handle, width: 64, height: 64,
            format: vulkanFormatForDrm(outputBuffer.drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: core.gpu.graphicsFamily, hasAlpha: true, kind: .clientBackingStore)
        #expect(core.gpu.hasPendingAcquire(forClientSurface: surface))
        try checkComposition(core: core, surface: surface, target: target)
        #expect(!core.gpu.hasPendingAcquire(forClientSurface: surface))
        #expect(
            images.present(
                second.frame(acquireFence: secondReady.syncFd, log.handler("second")),
                on: surface))
        #expect(images.awaitingRelease)
        var resize = Transaction(contextId: compositorContextId)
        var resizedLayer = LayerPropertyUpdate(nodeId: 2)
        resizedLayer.bounds = Bounds(w: 16, h: 16)
        resizedLayer.content = .external(IOSurfaceID(raw: UInt32(surface)))
        resize.propertyUpdates = [resizedLayer]
        guard case .success = core.store.ingest(resize) else {
            throw VulkanLaneTestFailure.requirement("resized external image tree was rejected")
        }
        #expect(core.gpu.hasPendingAcquire(forClientSurface: surface))
        let resized = try captureComposition(core: core, target: target)
        #expect(!core.gpu.hasPendingAcquire(forClientSurface: surface))
        #expect(pixel(resized, x: 12, y: 12) == [255, 0, 255, 255])
        #expect(pixel(resized, x: 42, y: 12) == [255, 0, 0, 255])
        #expect(pixel(resized, x: 30, y: 30) == [0, 0, 255, 255])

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
    }

    private func paint(
        _ buffer: borrowing DRMScanoutBufferAllocation, size: Int32,
        color: nucleus.skia.Color, core: RenderCore<VulkanRenderGPU>
    ) throws -> DrmRenderSync {
        let producerContext = unsafe core.gpu.graphiteContext
        let recorder = unsafe producerContext.makeRecorder()
        let producerParams = unsafe ScanoutImageParams(
            image: buffer.image.handle, memory: nil, allocSize: 0,
            width: size, height: size, format: vulkanFormatForDrm(buffer.drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamilyIndex: core.gpu.graphicsFamily, hasAlpha: true)
        let producerSurface = unsafe ScanoutSurface.wrap(
            recorder: recorder, params: producerParams)
        try requireTrue(unsafe producerSurface.isValid(), "GBM producer surface is invalid")
        unsafe producerSurface.getCanvas().clear(color)
        let ready = try requireValue(
            unsafe DrmRenderSync(device: core.gpu.deviceHandle, dispatch: core.gpu.deviceDispatch),
            "could not create an exportable producer semaphore")
        core.frameSerial += 1
        let signal = unsafe UInt(bitPattern: UnsafeMutableRawPointer(ready.semaphore))
        let waits: [UInt] = []
        let recording = unsafe recorder.snapRecording()
        let submission = unsafe producerContext.submitWithSemaphores(
            recording, waits.span, signal, core.frameSerial, false)
        try requireTrue(submission.isOk(), "GBM producer submission failed")
        try requireTrue(ready.exportSyncFd(), "GBM producer did not export a sync_file")
        return ready
    }

    private func checkComposition(
        core: RenderCore<VulkanRenderGPU>, surface: UInt64, target: VulkanFrameTarget
    ) throws {
        core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: 32, logicalHeight: 32,
            pixelWidth: 64, pixelHeight: 64, fractionalScale: 2)
        var background = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 32, h: 32))
        background.visualStyle = VisualStyle(backgroundColor: Color(0, 0, 1, 1))
        var external = LayerCreated(
            nodeId: 2, kind: .container, position: Point2D(x: 4, y: 4),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 24, h: 24))
        external.initialContent = .external(IOSurfaceID(raw: UInt32(surface)))
        var foreground = LayerCreated(
            nodeId: 3, kind: .container, position: Point2D(x: 12, y: 12),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 8, h: 8))
        foreground.visualStyle = VisualStyle(backgroundColor: Color(1, 0, 0, 1))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [background, external, foreground]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
            LayerInserted(nodeId: 3, parentId: 1, index: 1),
        ]
        guard case .success = core.store.ingest(transaction) else {
            throw VulkanLaneTestFailure.requirement("external image tree was rejected")
        }
        let image = try captureComposition(core: core, target: target)
        #expect(pixel(image, x: 2, y: 2) == [255, 0, 0, 255])
        #expect(pixel(image, x: 12, y: 12) == [0, 255, 0, 255])
        #expect(pixel(image, x: 30, y: 30) == [0, 0, 255, 255])
    }

    private func captureComposition(
        core: RenderCore<VulkanRenderGPU>, target: VulkanFrameTarget
    ) throws -> RenderCorePixelCapture {
        try requireTrue(
            core.renderReady(backend: DmaBufTestPresenter(target: target)),
            "external image composition did not submit")
        var capture: RenderCorePixelCapture?
        _ = try requireValue(
            core.beginCaptureOutputBGRA(outputID: 1) { capture = $0 },
            "could not start output capture")
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while capture == nil && ContinuousClock.now < deadline {
            core.pollCaptureWork()
            sched_yield()
        }
        let image = try requireValue(capture, "external image capture did not complete")
        try requireTrue(
            image.width == 64 && image.height == 64, "invalid output capture dimensions")
        return image
    }

    private func pixel(_ image: RenderCorePixelCapture, x: Int, y: Int) -> [UInt8] {
        let offset = (y * image.width + x) * 4
        return Array(image.pixels[offset..<(offset + 4)])
    }

}

extension DmaBufImageFrame {
    /// A single-plane buffer's frame fields, reusable across presentations.
    fileprivate struct Parts {
        var fd: Int32
        var format: DmaBufFormat
        var planes: [(offset: UInt32, stride: UInt32)]
        var width: Int = 64
        var height: Int = 64

        func frame(acquireFence: Int32? = nil, _ onRelease: @escaping @MainActor () -> Void)
            -> DmaBufImageFrame
        {
            DmaBufImageFrame(
                width: width, height: height, format: format,
                planes: planes.map {
                    DmaBufImagePlane(fileDescriptor: fd, offset: $0.offset, rowPitch: $0.stride)
                },
                acquireFence: acquireFence, onRelease: onRelease)
        }
    }
}

@MainActor
private final class DmaBufTestPresenter: PresentationBackend {
    typealias GPU = VulkanRenderGPU

    private let target: VulkanFrameTarget

    init(target: VulkanFrameTarget) { self.target = target }

    func presentableOutputIDs() -> [UInt64] { [1] }
    func isReadyToPresent(_ outputID: UInt64) -> Bool { outputID == 1 }
    func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? { outputID == 1 ? target : nil }
    func present(_ outputID: UInt64) -> Bool { outputID == 1 }
    func didPresentFrame() {}
    func pauseSession() {}
    func resumeSession() {}
}
