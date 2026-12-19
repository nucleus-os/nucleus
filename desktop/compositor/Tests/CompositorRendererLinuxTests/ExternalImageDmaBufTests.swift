internal import DmaBufLayout
@testable import FramePlanning
import Drm
import Glibc
import NucleusGraphics
internal import NucleusRendering
import NucleusDmaBuf
import RenderModel
import SkiaGraphiteBridge
import WindowClientRender
import Testing
import Vulkan
import VulkanC

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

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
    /// A render core on the provisioned render node, with the node's GBM
    /// device and identity.
    @MainActor
    struct NodeCore {
        let drm: DrmDeviceLifetime
        let gbm: GbmDeviceLifetime
        let renderDevice: UInt64
        let core: RenderCore<VulkanRenderGPU>

        init(applicationName: String, enableValidation: Bool = false) throws {
            let renderPath = try requireProvisionedDrmRenderNode()
            guard let drm = DrmDeviceLifetime(openingNode: renderPath) else {
                throw VulkanLaneTestFailure.requirement(
                    "could not open required DRM render node \(renderPath)")
            }
            guard let gbm = GbmDeviceLifetime(drm: drm) else {
                throw VulkanLaneTestFailure.requirement(
                    "GBM rejected required render node \(renderPath)")
            }
            var deviceStat = stat()
            let statSucceeded = unsafe fstat(drm.fileDescriptor, &deviceStat) == 0
            try requireTrue(statSucceeded, "fstat failed for DRM render node")
            let identity = try ScanoutBufferTests.renderNodeIdentity(drm.fileDescriptor)
            let bootstrap = try requireValue(
                VulkanBootstrap.create(
                    applicationName: applicationName, pipelineCache: nil, presentation: .dmaBuf,
                    enableValidation: enableValidation),
                "Vulkan bootstrap failed")
            let resourceHost = SwiftResourceHost()
            self.drm = drm
            self.gbm = gbm
            renderDevice = UInt64(deviceStat.st_rdev)
            core = try requireValue(
                unsafe RenderCore<VulkanRenderGPU>.create(
                    bootstrap: bootstrap,
                    qualification: .platformProbe { getProperties, physicalDevice, _ in
                        unsafe ScanoutBufferTests.physicalDevice(
                            physicalDevice,
                            belongsToRenderNode: identity,
                            getProperties: getProperties)
                    },
                    store: RetainedTreeStore(resourceHost: resourceHost),
                    resourceHost: resourceHost,
                    asyncRenderWakeSink: IgnoredWakeSink()),
                "no Vulkan render core on the provisioned render node")
        }

        /// ARGB8888 modifiers the external images advertise and the device
        /// renders into.
        func renderableAdvertisedModifiers(_ images: WindowClientExternalImages) -> [UInt64] {
            let renderable = Set(
                core.gpu.renderTargetDmaBufFormats
                    .filter { $0.format == DrmFourcc.argb8888 }
                    .map(\.modifier))
            return images.dmaBufTarget.formats
                .filter { $0.fourcc == DrmFourcc.argb8888 && renderable.contains($0.modifier) }
                .map(\.modifier)
        }
    }

    @Test func gpuDRM_externalFramesImportAndReleaseInOrder() throws {
        let node = try NodeCore(applicationName: "ExternalImageDmaBufTests")
        let gbm = node.gbm
        let renderDevice = node.renderDevice
        let core = node.core
        defer { withExtendedLifetime(node) {} }
        let images = WindowClientExternalImages(core: core, renderDevice: renderDevice)
        core.onSurfaceReleaseSync = { [weak images] in images?.surfaceReleased($0) }
        #expect(images.dmaBufTarget.renderDevice == renderDevice)

        // A client allocates from the format table the compositor advertises,
        // as linux-dmabuf feedback hands it, never with the driver's free choice:
        // a driver may pick a compressed layout the renderer cannot sample. This
        // test also draws each buffer's content on the GPU, so it keeps the
        // advertised modifiers the device can render into as well.
        let advertised = node.renderableAdvertisedModifiers(images)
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
                let firstBuffer = ScanoutBuffer.allocate(
                    gbm: gbm, drmFormat: DrmFourcc.argb8888, width: 48, height: 48,
                    modifiers: advertised, usage: .renderableOnly, device: core.gpu.device,
                    keepDmaBufFdForKms: true),
                let outputBuffer = ScanoutBuffer.allocate(
                    gbm: gbm, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                    modifiers: advertised, usage: .renderableOnly, device: core.gpu.device,
                    keepDmaBufFdForKms: false),
                let secondBuffer = ScanoutBuffer.allocate(
                    gbm: gbm, drmFormat: DrmFourcc.argb8888, width: 32, height: 32,
                    modifiers: advertised, usage: .renderableOnly, device: core.gpu.device,
                    keepDmaBufFdForKms: true)
            else {
                throw VulkanLaneTestFailure.requirement(
                    "GBM allocation or DMA-BUF import failed")
            }
            // A capture into a client buffer imports duplicates: the client's
            // descriptor stays open for the buffer that owns it.
            do {
                let clientFd = firstBuffer.keptDmaBufFd
                let target = core.gpu.importCaptureTarget(
                    fd: clientFd, width: 48, height: 48, drmFormat: DrmFourcc.argb8888,
                    modifier: firstBuffer.modifier,
                    planes: firstBuffer.planes.map {
                        DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                    })
                #expect(target != nil, "a render-target layout imports as a capture target")
                #expect(fcntl(clientFd, F_GETFD) != -1, "a capture target borrows the client's fd")
            }
            defer { core.waitForGpuIdle() }
            try checkFrames(
                first: firstBuffer, second: secondBuffer, output: outputBuffer,
                images: images, core: core, log: log)
        }
        core.waitForGpuIdle()
        core.shutdownRenderResources()
        images.invalidate()
        #expect(log.released == ["first", "second", "held"], "shutdown releases held frames")
    }

    /// A buffer in a format without alpha covers what is behind it whatever
    /// its unused bits hold. An X server leaves them zero, and its windows
    /// are no more transparent for it.
    @Test func gpuDRM_aBufferWithoutAlphaCoversWhatIsBehindIt() throws {
        let node = try NodeCore(applicationName: "OpaqueFormatTests")
        let core = node.core
        defer { withExtendedLifetime(node) {} }
        let images = WindowClientExternalImages(core: core, renderDevice: node.renderDevice)
        core.onSurfaceReleaseSync = { [weak images] in images?.surfaceReleased($0) }
        let modifiers = node.renderableAdvertisedModifiers(images)
        guard
            let clientBuffer = ScanoutBuffer.allocate(
                gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: 48, height: 48,
                modifiers: modifiers, usage: .renderableOnly, device: core.gpu.device,
                keepDmaBufFdForKms: true),
            let outputBuffer = ScanoutBuffer.allocate(
                gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                modifiers: modifiers, usage: .renderableOnly, device: core.gpu.device,
                keepDmaBufFdForKms: false)
        else {
            throw VulkanLaneTestFailure.requirement("GBM allocation or DMA-BUF import failed")
        }
        defer { core.waitForGpuIdle() }
        // Green whose fourth byte is half: as alpha it would let half of
        // what is behind show.
        var green = nucleus.skia.Color()
        green.g = 1
        green.a = 0.5
        let ready = try paint(clientBuffer, width: 48, height: 48, color: green, core: core)
        defer {
            core.waitForGpuIdle()
            withExtendedLifetime(ready) {}
        }
        // The client describes the same memory as XRGB.
        let format = DmaBufFormat(fourcc: DrmFourcc.xrgb8888, modifier: clientBuffer.modifier)
        try requireTrue(
            images.dmaBufTarget.formats.contains(format),
            "the renderer samples no XRGB8888 in modifier \(clientBuffer.modifier)")
        let surface = images.makeSurface()
        try requireTrue(
            images.present(
                DmaBufImageFrame.Parts(
                    fd: clientBuffer.keptDmaBufFd, format: format,
                    planes: clientBuffer.planes.map { ($0.offset, $0.stride) },
                    width: 48, height: 48
                ).frame(acquireFence: ready.syncFd) {},
                on: surface),
            "the XRGB frame was not accepted")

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
        external.initialContent = .external(ClientSurfaceID(raw: UInt32(surface)))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [background, external]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
        ]
        guard case .success = core.store.ingest(transaction) else {
            throw VulkanLaneTestFailure.requirement("the tree was rejected")
        }
        let target = VulkanFrameTarget(
            image: outputBuffer.imageHandle, width: 64, height: 64,
            format: vulkanFormatForDrm(outputBuffer.drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: core.gpu.device.graphicsQueueFamily, hasAlpha: true,
            kind: .clientBackingStore)
        let image = try captureComposition(core: core, target: target)
        // BGRA: the blue behind the buffer shows beside it and not through it.
        #expect(pixel(image, x: 2, y: 2) == [255, 0, 0, 255])
        let covered = pixel(image, x: 30, y: 30)
        #expect(
            covered[0] < 8 && covered[1] > 100 && covered[2] < 8 && covered[3] == 255,
            "the blue behind an XRGB buffer shows through it: \(covered)")

        images.releaseSurface(surface)
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        core.shutdownRenderResources()
        images.invalidate()
    }

    /// Schedule two independent accumulators on one serial test target.
    /// A third, freshly attached output supplies the full-redraw reference.
    @Test func gpuDRM_stalledAndRejectedOutputsRecoverStableHandlePixels() throws {
        let node = try NodeCore(applicationName: "OutputDamageTests", enableValidation: true)
        let core = node.core
        let validation = try #require(core.gpu.device.instance.validation)
        let images = WindowClientExternalImages(core: core, renderDevice: node.renderDevice)
        let modifiers = node.renderableAdvertisedModifiers(images)
        func allocate() throws -> ScanoutBuffer {
            try requireValue(
                ScanoutBuffer.allocate(
                    gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                    modifiers: modifiers, usage: .renderableOnly, device: core.gpu.device,
                    keepDmaBufFdForKms: true), "could not allocate scanout storage")
        }
        let target = try allocate()
        let presenter = DmaBufTestPresenter(
            target: VulkanFrameTarget(
                image: target.imageHandle, width: 64, height: 64,
                format: vulkanFormatForDrm(target.drmFormat),
                tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
                initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
                usageFlags: DmaBufImageUse.renderTarget.usage,
                queueFamily: core.gpu.device.graphicsQueueFamily, hasAlpha: true,
                kind: .clientBackingStore))
        var producers: [(ScanoutBuffer, DrmRenderSync)] = []
        defer {
            core.waitForGpuIdle()
            core.shutdownRenderResources()
            withExtendedLifetime((node, producers, target)) {}
        }
        func attach(_ id: UInt64) {
            core.attachOutputGeometry(
                outputID: id, logicalX: 0, logicalY: 0, logicalWidth: 64, logicalHeight: 64,
                pixelWidth: 64, pixelHeight: 64, fractionalScale: 1)
        }
        func post(red: Bool, blue: Bool, changedX: Float?, reusing previous: ScanoutBuffer? = nil)
            throws
        {
            var left = nucleus.skia.Color()
            left.r = red ? 1 : 0
            left.a = 1
            var right = nucleus.skia.Color()
            right.b = blue ? 1 : 0
            right.a = 1
            let buffer = try previous ?? allocate()
            let ready = try paint(
                buffer, width: 64, height: 64, color: left, right: right, core: core)
            producers.append((buffer, ready))
            try requireTrue(
                core.registerSurfaceTexture(
                    clientSurfaceID: 42, fd: buffer.keptDmaBufFd, width: 64, height: 64,
                    drmFormat: buffer.drmFormat, modifier: buffer.modifier,
                    planes: buffer.planes.map {
                        DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                    }, contentGeneration: core.freshContentGeneration(),
                    acquireFenceFd: dup(ready.syncFd), bufferIdentity: buffer),
                "could not replace the client image")
            var transaction = Transaction(contextId: compositorContextId)
            if let changedX {
                var update = LayerPropertyUpdate(nodeId: 1)
                update.content = .external(ClientSurfaceID(raw: 42))
                update.contentDamage = RenderRect(x: changedX, y: 0, w: 32, h: 64)
                transaction.propertyUpdates = [update]
            } else {
                var layer = LayerCreated(
                    nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
                    anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 64, h: 64))
                layer.initialContent = .external(ClientSurfaceID(raw: 42))
                transaction.created = [layer]
                transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
            }
            guard case .success = core.store.ingest(transaction) else {
                throw VulkanLaneTestFailure.requirement("the scene rejected a client update")
            }
        }
        func render(_ id: UInt64, expecting outcome: OutputRenderOutcome = .submitted) {
            var result: OutputRenderOutcome?
            var samples: [RenderFrameTelemetry] = []
            core.renderWithScanout(backend: presenter, outputs: [id]) { _, actual, frame in
                result = actual
                if let frame { samples.append(frame) }
            }
            #expect(samples.map(\.outputID) == (outcome == .submitted ? [id] : []))
            core.waitForGpuIdle()
            #expect(result == outcome)
        }
        func copy(_ id: UInt64) throws -> [UInt8]? {
            var result: [UInt8]?
            var failed = false
            _ = try requireValue(
                core.copyShownFrame(
                    FrameCopyRequest(outputID: id, width: 64, height: 64, destination: .pixels)
                ) { event in
                    if case .copied(let pixels) = event { result = pixels?.bytes() }
                    if case .failed = event { failed = true }
                }, "could not request a frame copy")
            try waitForCopy(core: core) { failed || result != nil }
            return result
        }
        attach(1)
        attach(2)
        try post(red: false, blue: false, changedX: nil)
        render(1)
        render(2)
        try post(red: true, blue: false, changedX: 0)
        render(2)
        // Repaint the first, now retired, allocation. Both halves differ
        // from its old contents. Damage is relative to the second frame.
        core.releaseRetiredGpuResources()
        try post(red: true, blue: true, changedX: 32, reusing: producers[0].0)
        render(2)
        #expect(core.lastFrameTelemetry.damagePixelCount == 32 * 64)
        render(1)
        attach(3)
        render(3)
        let expected = try #require(try copy(3))
        #expect(Array(expected.prefix(4)) == [0, 0, 255, 255])
        #expect(Array(expected.suffix(4)) == [255, 0, 0, 255])
        #expect(try copy(1) == expected)
        #expect(try copy(2) == expected)

        try post(red: false, blue: true, changedX: 0)
        presenter.reject = true
        render(1, expecting: .rejected)
        #expect(try copy(1) == nil)
        presenter.reject = false
        try post(red: true, blue: true, changedX: 0)
        try post(red: true, blue: false, changedX: 32)
        render(1)
        #expect(core.lastFrameTelemetry.fullDamage)
        render(2)
        core.detachOutputGeometry(outputID: 3)
        attach(3)
        render(3)
        let repaired = try #require(try copy(3))
        #expect(repaired != expected)
        #expect(try copy(1) == repaired)
        #expect(try copy(2) == repaired)
        #expect(validation.errorCount == 0)
    }

    /// Replace the surface before the first GPU read of its direct frame.
    /// Both the image and its acquire belong to the older attachment.
    @Test func gpuDRM_lateCopyPinsTheAcceptedAttachment() throws {
        let node = try NodeCore(applicationName: "ScanoutCopyTests")
        let core = node.core
        let images = WindowClientExternalImages(core: core, renderDevice: node.renderDevice)
        let modifiers = node.renderableAdvertisedModifiers(images)
        let presenter = DmaBufTestPresenter()
        let surface: UInt64 = 17
        presenter.scannedOut = surface
        core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: 64,
            logicalHeight: 64, pixelWidth: 64, pixelHeight: 64, fractionalScale: 1)
        let log = ReleaseLog()
        var producers: [(ScanoutBuffer, DrmRenderSync)] = []
        defer {
            core.waitForGpuIdle()
            core.shutdownRenderResources()
            withExtendedLifetime((node, producers)) {}
        }
        func attach(_ name: String, red: Bool) throws {
            let buffer = try requireValue(
                ScanoutBuffer.allocate(
                    gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                    modifiers: modifiers, usage: .renderableOnly, device: core.gpu.device,
                    keepDmaBufFdForKms: true), "could not allocate a client buffer")
            var color = nucleus.skia.Color()
            color.r = red ? 1 : 0
            color.b = red ? 0 : 1
            color.a = 1
            let ready = try paint(buffer, width: 64, height: 64, color: color, core: core)
            producers.append((buffer, ready))
            try requireTrue(
                core.registerSurfaceTexture(
                    clientSurfaceID: surface, fd: buffer.keptDmaBufFd, width: 64, height: 64,
                    drmFormat: buffer.drmFormat, modifier: buffer.modifier,
                    planes: buffer.planes.map {
                        DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                    },
                    contentGeneration: core.freshContentGeneration(),
                    acquireFenceFd: dup(ready.syncFd),
                    retaining: ClientAttachment(retired: log.handler(name))), "client import failed"
            )
        }
        try attach("shown", red: true)
        try requireTrue(core.renderWithScanout(backend: presenter), "direct frame was refused")
        #expect(core.gpu.hasPendingAcquire(forClientSurface: surface))
        try attach("successor", red: false)
        core.releaseRetiredGpuResources()
        #expect(log.released.isEmpty)
        #expect(!core.gpu.hasRetiringClientImages)
        let request = FrameCopyRequest<VulkanFrameTarget>(
            outputID: 1, width: 16, height: 16, destination: .pixels)
        var pixels: [UInt8]?
        var events: [String] = []
        _ = try requireValue(
            core.copyShownFrame(request) { event in
                events.append(Self.name(event))
                if case .copied(let result) = event { pixels = result?.bytes() }
            }, "could not request a copy")
        try waitForCopy(core: core) { pixels != nil || events.last == "failed" }
        let bytes = try requireValue(pixels, "the direct frame has no pixels")
        #expect(events == ["unchanged", "copied"])
        #expect(Array(bytes.prefix(4)) == [0, 0, 255, 255])
        #expect(core.gpu.hasPendingAcquire(forClientSurface: surface))
        core.releaseRetiredGpuResources()
        #expect(log.released.isEmpty)

        let beforeCopy = core.lastSubmittedSerial
        let canceled = try requireValue(
            core.copyShownFrame(request) {
                events.append(Self.name($0))
            }, "could not request a second copy")
        core.cancelFrameCopy(canceled)
        core.detachOutputGeometry(outputID: 1)
        core.releaseRetiredGpuResources(completedSubmissionSerial: beforeCopy)
        #expect(core.gpu.hasRetiringClientImages)
        #expect(log.released.isEmpty)
        try waitForCopy(core: core) { !core.hasPendingCaptureWork }
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        #expect(events == ["unchanged", "copied", "unchanged"])
        #expect(log.released == ["shown"])
        var successor: RenderCorePixelCapture?
        _ = try requireValue(
            core.beginReadSurfaceTextureBGRA(clientSurfaceID: surface) {
                successor = $0
            }, "could not read successor")
        #expect(!core.gpu.hasPendingAcquire(forClientSurface: surface))
        core.releaseSurfaceTexture(clientSurfaceID: surface)
        try waitForCopy(core: core) { !core.hasPendingCaptureWork }
        let read = try requireValue(successor, "missing successor pixels")
        #expect(Array(read.pixels.prefix(4)) == [255, 0, 0, 255])
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        #expect(log.released == ["shown", "successor"])
        #expect(!core.gpu.hasRetiringClientImages)
    }

    /// A 4K copy holds the pixels of the frame that took it, including
    /// when the output scans a client buffer out directly.
    @Test func gpuDRM_frameCopiesMatchPresentedPixelsAt4K() throws {
        let node = try NodeCore(applicationName: "FrameCopyTests")
        let core = node.core
        defer { withExtendedLifetime(node) {} }
        let images = WindowClientExternalImages(core: core, renderDevice: node.renderDevice)
        core.onSurfaceReleaseSync = { [weak images] in images?.surfaceReleased($0) }
        let modifiers = node.renderableAdvertisedModifiers(images)
        let width: Int32 = 3840
        let height: Int32 = 2160
        guard
            let outputBuffer = ScanoutBuffer.allocate(
                gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: UInt32(width),
                height: UInt32(height),
                modifiers: modifiers, usage: .renderableOnly, device: core.gpu.device,
                keepDmaBufFdForKms: false),
            let clientBuffer = ScanoutBuffer.allocate(
                gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: UInt32(width),
                height: UInt32(height),
                modifiers: modifiers, usage: .renderableOnly, device: core.gpu.device,
                keepDmaBufFdForKms: true)
        else {
            throw VulkanLaneTestFailure.requirement("GBM allocation or DMA-BUF import failed")
        }
        defer { core.waitForGpuIdle() }
        let target = VulkanFrameTarget(
            image: outputBuffer.imageHandle, width: width, height: height,
            format: vulkanFormatForDrm(outputBuffer.drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: core.gpu.device.graphicsQueueFamily, hasAlpha: true,
            kind: .clientBackingStore)
        let presenter = DmaBufTestPresenter(target: target)
        core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: Double(width),
            logicalHeight: Double(height), pixelWidth: UInt32(width), pixelHeight: UInt32(height),
            fractionalScale: 1)
        var background = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: Float(width), h: Float(height)))
        background.visualStyle = VisualStyle(backgroundColor: Color(0, 0, 1, 1))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [background]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        guard case .success = core.store.ingest(transaction) else {
            throw VulkanLaneTestFailure.requirement("the 4K tree was rejected")
        }
        // Each frame repaints the whole output a new color.
        var shade = 0
        func repaint() throws -> Color {
            shade += 1
            let color = Color(Float(shade % 2), Float(shade / 2 % 2), 1, 1)
            var update = LayerPropertyUpdate(nodeId: 1)
            update.visualStyle = .set(VisualStyle(backgroundColor: color))
            var change = Transaction(contextId: compositorContextId)
            change.propertyUpdates = [update]
            guard case .success = core.store.ingest(change) else {
                throw VulkanLaneTestFailure.requirement("the repaint was rejected")
            }
            return color
        }
        func pass() throws -> Duration {
            let started = ContinuousClock.now
            try requireTrue(core.renderWithScanout(backend: presenter), "the frame did not present")
            let elapsed = ContinuousClock.now - started
            core.waitForGpuIdle()
            return elapsed
        }
        // Warm the pipelines, then time frames without copies.
        for _ in 0..<3 {
            _ = try repaint()
            _ = try pass()
        }
        var plain: [Duration] = []
        for _ in 0..<5 {
            _ = try repaint()
            plain.append(try pass())
        }

        let stride = Int(width) * 4
        let memfd = unsafe memfd_create(
            "nucleus-frame-copy", UInt32(MFD_CLOEXEC | MFD_ALLOW_SEALING))
        try requireTrue(memfd >= 0 && ftruncate(memfd, off_t(stride * Int(height))) == 0, "memfd")
        defer { close(memfd) }
        var copied: [Duration] = []
        for _ in 0..<5 {
            let color = try repaint()
            let memory = try requireValue(
                FrameCopyMemory(fd: memfd, offset: 0, stride: stride, height: Int(height)),
                "could not map the copy's memory")
            var events: [String] = []
            _ = try requireValue(
                core.requestFrameCopy(
                    FrameCopyRequest(
                        outputID: 1, width: width, height: height,
                        destination: .memory(memory))
                ) { event in events.append(Self.name(event)) },
                "could not ask for a frame copy")
            copied.append(try pass())
            try waitForCopy(core: core) { events.last == "copied" || events.last == "failed" }
            #expect(events == ["presented", "copied"])
            #expect(
                try Self.pixel(memfd, stride: stride, x: 1920, y: 1080)
                    == Self.bgra(color), "the copy holds the frame that took it")
        }
        // A finished copy leaves no mapping of the memory: its owner can seal
        // it against writes, as the control socket does before handing it on.
        #expect(
            fcntl(memfd, F_ADD_SEALS, Int32(0x8)) == 0,
            "a finished copy still maps its memory: errno \(errno)")
        // Preserve the cold first copy and all subsequent observations.
        // Evaluate the refresh budget across matched runs off the test path.
        print("4K frame copy host durations plain \(plain) copied \(copied)")

        // A small layer, whose changes damage only itself.
        var badge = LayerCreated(
            nodeId: 2, kind: .container, position: Point2D(x: 100, y: 100),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 50, h: 40))
        badge.visualStyle = VisualStyle(backgroundColor: Color(1, 1, 1, 1))
        var addBadge = Transaction(contextId: compositorContextId)
        addBadge.created = [badge]
        addBadge.inserted = [LayerInserted(nodeId: 2, parentId: 0, index: 1)]
        guard case .success = core.store.ingest(addBadge) else {
            throw VulkanLaneTestFailure.requirement("the badge was rejected")
        }
        _ = try pass()

        // Nothing changes: the copy holds what the output shows.
        var unchangedEvents: [String] = []
        var unchangedPixels: [UInt8]?
        var shownFrame: UInt64?
        _ = try requireValue(
            core.requestFrameCopy(
                FrameCopyRequest(outputID: 1, width: 64, height: 36, destination: .pixels)
            ) { event in
                unchangedEvents.append(Self.name(event))
                if case .unchanged(let frame) = event { shownFrame = frame }
                if case .copied(let pixels) = event { unchangedPixels = pixels?.bytes() }
            },
            "could not ask for a frame copy")
        #expect(!core.renderWithScanout(backend: presenter), "an unchanged frame presents nothing")
        try waitForCopy(core: core) { unchangedPixels != nil || unchangedEvents.last == "failed" }
        #expect(unchangedEvents == ["unchanged", "copied"])

        // A copy that waits for a change asks for no frame and stays through
        // a pass that draws nothing new; the next frame that changes the
        // output takes it, numbered one past the frame shown, with what it
        // changed.
        var waitingEvents: [String] = []
        var waitingFrame: UInt64?
        var waitingDamage: [FrameCopyRegion]?
        _ = try requireValue(
            core.requestFrameCopy(
                FrameCopyRequest(
                    outputID: 1, width: 64, height: 36, destination: .pixels,
                    waitsForChange: true)
            ) { event in
                waitingEvents.append(Self.name(event))
                if case .presented(_, let frame, let damage) = event {
                    waitingFrame = frame
                    waitingDamage = damage
                }
            },
            "could not ask for a waiting frame copy")
        #expect(!core.renderWithScanout(backend: presenter), "a waiting copy asks for no frame")
        #expect(waitingEvents.isEmpty, "a frame that drew nothing new took the waiting copy")
        var recolor = LayerPropertyUpdate(nodeId: 2)
        recolor.visualStyle = .set(VisualStyle(backgroundColor: Color(1, 0, 0, 1)))
        var change = Transaction(contextId: compositorContextId)
        change.propertyUpdates = [recolor]
        guard case .success = core.store.ingest(change) else {
            throw VulkanLaneTestFailure.requirement("the badge's recolor was rejected")
        }
        _ = try pass()
        try waitForCopy(core: core) {
            waitingEvents.last == "copied" || waitingEvents.last == "failed"
        }
        #expect(waitingEvents == ["presented", "copied"])
        #expect(waitingFrame == shownFrame.map { $0 + 1 }, "the copy's frame follows the shown one")
        #expect(
            waitingDamage == [FrameCopyRegion(x: 100, y: 100, width: 50, height: 40)],
            "the recolored badge is the frame's damage")

        // A layer copy draws only its subtree, as it is now, over
        // transparency: the badge, without the background around it.
        var layerEvents: [String] = []
        var layerPixels: [UInt8]?
        _ = try requireValue(
            core.copyLayers(
                LayerCopyRequest(
                    contextID: compositorContextId.raw, rootLayerID: 2, outputID: 1,
                    logicalX: 90, logicalY: 90, logicalWidth: 70, logicalHeight: 60, width: 70,
                    height: 60, destination: .pixels)
            ) { event in
                layerEvents.append(Self.name(event))
                if case .copied(let pixels) = event { layerPixels = pixels?.bytes() }
            },
            "could not copy the badge's layers")
        try waitForCopy(core: core) { layerPixels != nil || layerEvents.last == "failed" }
        #expect(layerEvents == ["unchanged", "copied"])
        let layer = try requireValue(layerPixels, "the layer copy has no pixels")
        func layerPixel(_ x: Int, _ y: Int) -> [UInt8] {
            let offset = (y * 70 + x) * 4
            return Array(layer[offset..<(offset + 4)])
        }
        #expect(layerPixel(35, 30) == [0, 0, 255, 255], "the badge is in the copy")
        #expect(layerPixel(3, 3) == [0, 0, 0, 0], "the background is not in the badge's copy")

        // The output scans the client buffer out directly: the copy is of it.
        var orange = nucleus.skia.Color()
        orange.r = 1
        orange.g = 0.5
        orange.a = 1
        let ready = try paint(clientBuffer, width: width, height: height, color: orange, core: core)
        defer {
            core.waitForGpuIdle()
            withExtendedLifetime(ready) {}
        }
        let surface = images.makeSurface()
        let log = ReleaseLog()
        try requireTrue(
            images.present(
                DmaBufImageFrame.Parts(
                    fd: clientBuffer.keptDmaBufFd,
                    format: DmaBufFormat(
                        fourcc: clientBuffer.drmFormat, modifier: clientBuffer.modifier),
                    planes: clientBuffer.planes.map { ($0.offset, $0.stride) },
                    width: Int(width), height: Int(height)
                ).frame(acquireFence: ready.syncFd, log.handler("client")),
                on: surface),
            "the client frame was not accepted")
        presenter.scannedOut = surface
        _ = try repaint()
        var scanoutEvents: [String] = []
        var scanoutPixels: [UInt8]?
        _ = try requireValue(
            core.requestFrameCopy(
                FrameCopyRequest(outputID: 1, width: 64, height: 36, destination: .pixels)
            ) { event in
                scanoutEvents.append(Self.name(event))
                if case .copied(let pixels) = event { scanoutPixels = pixels?.bytes() }
            },
            "could not ask for a frame copy")
        _ = core.renderWithScanout(backend: presenter)
        try waitForCopy(core: core) { scanoutPixels != nil || scanoutEvents.last == "failed" }
        #expect(scanoutEvents == ["presented(direct)", "copied"])
        let pixels = try requireValue(scanoutPixels, "the scanned-out copy has no pixels")
        let center = (18 * 64 + 32) * 4
        let shown = Array(pixels[center..<(center + 4)])
        #expect(
            shown[0] < 8 && abs(Int(shown[1]) - 128) < 8 && shown[2] > 247 && shown[3] > 247,
            "the copy holds the client buffer the output scanned out: \(shown)")
        #expect(!core.gpu.hasPendingAcquire(forClientSurface: surface))
        presenter.scannedOut = nil
        images.releaseSurface(surface)
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        core.shutdownRenderResources()
        images.invalidate()
    }

    private static func name(_ event: FrameCopyEvent) -> String {
        switch event {
        case .presented(let direct, _, _): direct ? "presented(direct)" : "presented"
        case .unchanged: "unchanged"
        case .copied: "copied"
        case .failed: "failed"
        }
    }

    private func waitForCopy(core: RenderCore<VulkanRenderGPU>, until done: () -> Bool) throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !done(), ContinuousClock.now < deadline {
            core.pollCaptureWork()
            sched_yield()
        }
        try requireTrue(done(), "the frame copy did not finish")
    }

    /// The BGRA bytes at (`x`, `y`) of a copy in `memfd`.
    private static func pixel(_ memfd: Int32, stride: Int, x: Int, y: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let read = bytes.withUnsafeMutableBytes {
            unsafe pread(memfd, $0.baseAddress, 4, off_t(y * stride + x * 4))
        }
        try requireTrue(read == 4, "could not read the copy")
        return bytes
    }

    private static func bgra(_ color: Color) -> [UInt8] {
        [color.b, color.g, color.r, color.a].map { UInt8(($0 * 255).rounded()) }
    }

    private func checkFrames(
        first firstBuffer: ScanoutBuffer,
        second secondBuffer: ScanoutBuffer,
        output outputBuffer: ScanoutBuffer,
        images: WindowClientExternalImages,
        core: RenderCore<VulkanRenderGPU>, log: ReleaseLog
    ) throws {
        var green = nucleus.skia.Color()
        green.g = 1
        green.a = 1
        let firstReady = try paint(firstBuffer, width: 48, height: 48, color: green, core: core)
        defer {
            core.waitForGpuIdle()
            withExtendedLifetime(firstReady) {}
        }
        var magenta = nucleus.skia.Color()
        magenta.r = 1
        magenta.b = 1
        magenta.a = 1
        let secondReady = try paint(secondBuffer, width: 32, height: 32, color: magenta, core: core)
        defer {
            core.waitForGpuIdle()
            withExtendedLifetime(secondReady) {}
        }

        let first = DmaBufImageFrame.Parts(
            fd: firstBuffer.keptDmaBufFd,
            format: DmaBufFormat(
                fourcc: firstBuffer.drmFormat, modifier: firstBuffer.modifier),
            planes: firstBuffer.planes.map { ($0.offset, $0.stride) }, width: 48, height: 48)
        let second = DmaBufImageFrame.Parts(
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
        let target = VulkanFrameTarget(
            image: outputBuffer.imageHandle, width: 64, height: 64,
            format: vulkanFormatForDrm(outputBuffer.drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: core.gpu.device.graphicsQueueFamily, hasAlpha: true,
            kind: .clientBackingStore)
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
        resizedLayer.content = .external(ClientSurfaceID(raw: UInt32(surface)))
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

    func paint(
        _ buffer: ScanoutBuffer, width: Int32, height: Int32,
        color: nucleus.skia.Color, right: nucleus.skia.Color? = nil,
        blends: Int = 0,
        core: RenderCore<VulkanRenderGPU>
    ) throws -> DrmRenderSync {
        let producerContext = unsafe core.gpu.graphiteContext
        let recorder = unsafe producerContext.makeRecorder()
        let producerParams = unsafe ScanoutImageParams(
            image: buffer.imageHandle.handle.raw, memory: nil, allocSize: 0,
            width: width, height: height, format: vulkanFormatForDrm(buffer.drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamilyIndex: core.gpu.device.graphicsQueueFamily, hasAlpha: true)
        let producerSurface = unsafe ScanoutSurface.wrap(
            recorder: recorder, params: producerParams)
        try requireTrue(unsafe producerSurface.isValid(), "GBM producer surface is invalid")
        unsafe producerSurface.getCanvas().clear(color)
        if blends > 0 {
            var paint = nucleus.skia.Paint()
            paint.color = color
            paint.color.a = 0.5
            let rect = nucleus.skia.RectF(x: 0, y: 0, width: Float(width), height: Float(height))
            for _ in 0..<blends {
                unsafe producerSurface.getCanvas().drawRect(rect, paint)
            }
        }
        if let right {
            var paint = nucleus.skia.Paint()
            paint.color = right
            paint.blend = .src
            unsafe producerSurface.getCanvas().drawRect(
                nucleus.skia.RectF(
                    x: Float(width / 2), y: 0, width: Float(width / 2), height: Float(height)),
                paint)
        }
        let ready = try requireValue(
            DrmRenderSync(device: core.gpu.device),
            "could not create an exportable producer semaphore")
        core.frameSerial += 1
        let signal = unsafe UInt(bitPattern: UnsafeMutableRawPointer(ready.semaphore.handle.raw))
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
        external.initialContent = .external(ClientSurfaceID(raw: UInt32(surface)))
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
        var capture: RenderCorePixelCapture?
        var completed = false
        _ = try requireValue(
            core.requestFrameCopy(
                FrameCopyRequest(outputID: 1, width: 64, height: 64, destination: .pixels)
            ) { event in
                switch event {
                case .copied(let pixels):
                    capture = pixels.flatMap { pixels in
                        pixels.bytes().map {
                            RenderCorePixelCapture(
                                pixels: $0, width: pixels.width, height: pixels.height)
                        }
                    }
                    completed = true
                case .failed: completed = true
                case .presented, .unchanged: break
                }
            },
            "could not ask for a frame copy")
        try requireTrue(
            core.renderWithScanout(backend: DmaBufTestPresenter(target: target)),
            "external image composition did not submit")
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !completed && ContinuousClock.now < deadline {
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
private final class DmaBufTestPresenter: DirectScanoutPresenter {

    private let target: VulkanFrameTarget?
    /// The client surface the output scans out directly; nil composites.
    var scannedOut: UInt64?
    var reject = false

    init(target: VulkanFrameTarget? = nil) { self.target = target }

    func tryDirectScanout(_ outputID: UInt64) -> UInt64? { outputID == 1 ? scannedOut : nil }

    func presentableOutputIDs() -> [UInt64] { [1] }
    func isReadyToPresent(_ outputID: UInt64) -> Bool { true }
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}
    func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? { target }
    func present(_ outputID: UInt64) -> Bool { !reject }
    func didPresentFrame() {}
    func pauseSession() {}
    func resumeSession() {}
}
