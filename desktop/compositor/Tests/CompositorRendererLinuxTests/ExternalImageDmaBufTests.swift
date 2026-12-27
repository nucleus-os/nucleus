internal import DmaBufLayout
import FrameExecution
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

/// Records how a frame copy ended.
private final class CopyLog {
    private(set) var outcomes: [String] = []
    /// A finished copy's pixels, where it has any.
    private(set) var pixels: [UInt8]?
    var isDone: Bool { !outcomes.isEmpty }

    func receive(_ outcome: FrameCopyOutcome) {
        switch outcome {
        case .copied(let copied):
            outcomes.append("copied")
            pixels = copied?.bytes()
        case .failed: outcomes.append("failed")
        }
    }
}

/// The Linux window client's external-image service on a real Vulkan render
/// core: GBM buffers on the provisioned render node import through
/// `registerSurfaceTexture`, a replaced frame is released once the core
/// reports its retirement complete, a returned surface releases its current
/// frame, and shutdown releases the rest.
@MainActor
@Suite(.serialized) struct ExternalImageDmaBufTests {
    /// A render core on the provisioned render node and the scene it shows,
    /// with the node's GBM device and identity.
    @MainActor
    struct NodeCore {
        let drm: DrmDeviceLifetime
        let gbm: GbmDeviceLifetime
        let renderDevice: UInt64
        let scene: ScenePublisher<VulkanRenderGPU>
        var core: RenderCore<VulkanRenderGPU> { scene.core }

        init(
            applicationName: String, enableValidation: Bool = false,
            makeComposer: RenderCore<VulkanRenderGPU>.ComposerMaker? = nil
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
            var deviceStat = stat()
            let statSucceeded = unsafe fstat(drm.fileDescriptor, &deviceStat) == 0
            try requireTrue(statSucceeded, "fstat failed for DRM render node")
            let resourceHost = SwiftResourceHost()
            self.drm = drm
            self.gbm = gbm
            renderDevice = UInt64(deviceStat.st_rdev)
            let core = try makeRenderCore(
                on: drm, applicationName: applicationName, enableValidation: enableValidation,
                resourceHost: resourceHost, makeComposer: makeComposer)
            scene = ScenePublisher(
                store: RetainedTreeStore(resourceHost: resourceHost), core: core,
                wake: IgnoredWakeSink())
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
        let log = ReleaseLog()
        let captureFd = unsafe memfd_create("nucleus-capture-target", 0)
        try requireTrue(
            captureFd >= 0 && ftruncate(captureFd, 64 * 64 * 4) == 0, "capture memfd")
        let refused = core.gpu.importCaptureTarget(
            fd: captureFd, width: 64, height: 64, drmFormat: DrmFourcc.argb8888,
            modifier: drmFormatModInvalid, planes: [DmaBufPlane(offset: 0, rowPitch: 256)],
            buffer: log, client: 1, holdingFrame: false)
        #expect(refused == nil, "an implicit layout is no render target")
        #expect(fcntl(captureFd, F_GETFD) != -1, "a refused target leaves the client's fd open")
        close(captureFd)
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
                    },
                    buffer: firstBuffer, client: 1, holdingFrame: false)
                #expect(target != nil, "a render-target layout imports as a capture target")
                #expect(fcntl(clientFd, F_GETFD) != -1, "a capture target borrows the client's fd")
            }
            defer { core.waitForGpuIdle() }
            try checkFrames(
                first: firstBuffer, second: secondBuffer, output: outputBuffer,
                images: images, scene: node.scene, log: log)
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
        let node = try NodeCore(
            applicationName: "OpaqueFormatTests", enableValidation: VulkanFrameCapture.enabled)
        if VulkanFrameCapture.enabled {
            try requireTrue(
                unsafe node.core.gpu.graphiteContext.labelRenderPasses(), "no Vulkan capture labels"
            )
        }
        let scene = node.scene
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
        let ready = try VulkanFrameCapture.record(
            "client-argb", device: core.gpu.device,
            target: ("Client backing", clientBuffer.imageHandle)
        ) {
            try paint(clientBuffer, width: 48, height: 48, color: green, core: core)
        }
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
                ).frame(acquireFence: ready.fence?.fileDescriptor) {},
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
        guard case .success = scene.store.ingest(transaction) else {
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
        let image = try VulkanFrameCapture.record(
            "opaque-xrgb", device: core.gpu.device,
            target: ("Composition target", outputBuffer.imageHandle)
        ) {
            try captureComposition(scene: scene, target: target)
        }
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
        let scene = node.scene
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
                    acquireFenceFd: dup(ready.fence?.fileDescriptor ?? -1),
                    bufferIdentity: buffer),
                "could not replace the client image")
            var transaction = Transaction(contextId: compositorContextId)
            if let changedX {
                var update = LayerPropertyUpdate(nodeId: 1)
                update.content = .external(ClientSurfaceID(raw: 42))
                update.contentDamage = [RenderRect(x: changedX, y: 0, w: 32, h: 64)]
                transaction.propertyUpdates = [update]
            } else {
                var layer = LayerCreated(
                    nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
                    anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 64, h: 64))
                layer.initialContent = .external(ClientSurfaceID(raw: 42))
                transaction.created = [layer]
                transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
            }
            guard case .success = scene.store.ingest(transaction) else {
                throw VulkanLaneTestFailure.requirement("the scene rejected a client update")
            }
        }
        @discardableResult
        func render(
            _ id: UInt64, expecting outcome: OutputRenderOutcome = .submitted
        ) -> RenderFrameTelemetry? {
            var reports: [OutputFrameReport] = []
            scene.renderWithScanout(backend: presenter, outputs: [id]) { reports.append($0) }
            #expect(reports.map(\.outputID) == [id])
            #expect(reports.map(\.outcome) == [outcome])
            let telemetry = reports.first?.telemetry
            #expect(telemetry?.outputID == (outcome == .submitted ? id : nil))
            core.waitForGpuIdle()
            return telemetry
        }
        func copy(_ id: UInt64) throws -> [UInt8]? {
            let copied = CopyLog()
            try requireTrue(
                core.copyShownFrame(
                    id, FrameCopyRequest(outputID: id, width: 64, height: 64, destination: .pixels),
                    completion: copied.receive), "could not request a frame copy")
            try waitForCopy(core: core) { copied.isDone }
            return copied.pixels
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
        #expect(render(2)?.damagePixelCount == 32 * 64)
        render(1)
        attach(3)
        render(3)
        let expected = try #require(try copy(3))
        #expect(Array(expected.prefix(4)) == [0, 0, 255, 255])
        #expect(Array(expected.suffix(4)) == [255, 0, 0, 255])
        #expect(try copy(1) == expected)
        #expect(try copy(2) == expected)

        try post(red: false, blue: true, changedX: 0)
        presenter.answer = .refused
        render(1, expecting: .rejected)
        #expect(try copy(1) == nil)
        presenter.answer = .accepted
        try post(red: true, blue: true, changedX: 0)
        try post(red: true, blue: false, changedX: 32)
        #expect(render(1)?.fullDamage == true)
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

    /// A display that answers later shows a frame only once it accepts it.
    /// Meanwhile the scene moves on, the other output keeps drawing, and
    /// copies wait to learn what is shown.
    @Test func gpuDRM_aFrameShowsOnceItsDisplayAcceptsIt() throws {
        let node = try NodeCore(applicationName: "LateAnswerTests", enableValidation: true)
        let scene = node.scene
        let core = node.core
        let validation = try #require(core.gpu.device.instance.validation)
        let images = WindowClientExternalImages(core: core, renderDevice: node.renderDevice)
        let target = try requireValue(
            ScanoutBuffer.allocate(
                gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                modifiers: node.renderableAdvertisedModifiers(images), usage: .renderableOnly,
                device: core.gpu.device, keepDmaBufFdForKms: false),
            "could not allocate the outputs' target")
        let presenter = DmaBufTestPresenter(
            target: VulkanFrameTarget(
                image: target.imageHandle, width: 64, height: 64,
                format: vulkanFormatForDrm(target.drmFormat),
                tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
                initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
                usageFlags: DmaBufImageUse.renderTarget.usage,
                queueFamily: core.gpu.device.graphicsQueueFamily, hasAlpha: true,
                kind: .clientBackingStore))
        defer {
            core.waitForGpuIdle()
            core.shutdownRenderResources()
            withExtendedLifetime((node, target)) {}
        }
        func attach(_ id: UInt64) {
            core.attachOutputGeometry(
                outputID: id, logicalX: 0, logicalY: 0, logicalWidth: 64, logicalHeight: 64,
                pixelWidth: 64, pixelHeight: 64, fractionalScale: 1)
        }
        func render(
            _ id: UInt64, _ answer: PresentationAnswer = .accepted
        ) -> OutputFrameReport? {
            presenter.answer = answer
            var report: OutputFrameReport?
            scene.renderWithScanout(backend: presenter, outputs: [id]) { report = $0 }
            core.waitForGpuIdle()
            return report
        }
        // Two small squares over a background: what one changes is its own
        // damage.
        func square(_ id: UInt64, at position: Float, side: Float, _ color: Color) -> LayerCreated {
            var layer = LayerCreated(
                nodeId: id, kind: .container, position: Point2D(x: position, y: position),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: side, h: side))
            layer.visualStyle = VisualStyle(backgroundColor: color)
            return layer
        }
        let blue = Color(0, 0, 1, 1)
        let red = Color(1, 0, 0, 1)
        let green = Color(0, 1, 0, 1)
        var create = Transaction(contextId: compositorContextId)
        create.created = [
            square(1, at: 0, side: 64, blue), square(2, at: 0, side: 16, blue),
            square(3, at: 40, side: 8, blue),
        ]
        create.inserted = [1, 2, 3].enumerated().map {
            LayerInserted(nodeId: UInt64($1), parentId: 0, index: UInt32($0))
        }
        try scene.store.ingest(create).get()
        func paint(_ id: UInt64, _ color: Color) throws {
            var update = LayerPropertyUpdate(nodeId: id)
            update.visualStyle = .set(VisualStyle(backgroundColor: color))
            var change = Transaction(contextId: compositorContextId)
            change.propertyUpdates = [update]
            try scene.store.ingest(change).get()
        }
        /// The BGRA bytes inside the first square.
        func square(of copy: CopyLog) -> [UInt8]? {
            copy.pixels.map { Array($0[(8 * 64 + 8) * 4..<(8 * 64 + 9) * 4]) }
        }
        let request = FrameCopyRequest<VulkanFrameTarget>(
            outputID: 1, width: 64, height: 64, destination: .pixels)
        attach(1)
        attach(2)
        #expect(render(1)?.outcome == .submitted)
        #expect(render(2)?.outcome == .submitted)

        let firstShown = core.admission.shownFrame(outputID: 1)

        // The display takes its time over the first square's change. The
        // frame names the copy it took before the display answers.
        try paint(2, red)
        let drawn = CopyLog()
        try requireTrue(core.requestFrameCopy(1, request, completion: drawn.receive), "no copy")
        let drawing = try #require(render(1, .pending))
        let offer = try #require(presenter.undecided)
        #expect(drawing.outcome == .offered)
        #expect(drawing.telemetry?.frameSerial == offer.serial)
        #expect(drawing.copies?.ids == [1])
        #expect(drawing.copies?.frame == firstShown &+ 1)
        #expect(drawing.copies?.damage == [FrameCopyRegion(x: 0, y: 0, width: 16, height: 16)])
        let shown = CopyLog()
        let dropped = CopyLog()
        try requireTrue(core.copyShownFrame(2, request, completion: shown.receive), "no copy")
        try requireTrue(core.copyShownFrame(3, request, completion: dropped.receive), "no copy")
        core.cancelFrameCopy(3)
        // Nothing else reaches that output until it answers; the other one
        // draws both changes and nothing between them.
        try paint(3, green)
        #expect(render(1)?.outcome == .blocked)
        #expect(render(2)?.telemetry?.damagePixelCount == 16 * 16 + 8 * 8)
        core.pollWork()
        #expect(!drawn.isDone && !shown.isDone)
        #expect(core.admission.shownFrame(outputID: 1) == firstShown)

        core.settle(offer, accepted: true)
        try waitForCopy(core: core) { drawn.isDone && shown.isDone }
        #expect(square(of: drawn) == Self.bgra(red))
        #expect(square(of: shown) == Self.bgra(red))
        #expect(core.admission.shownFrame(outputID: 1) == firstShown &+ 1)
        // The frame after it repairs the newer change alone, and the answer
        // counts once.
        #expect(render(1)?.telemetry?.damagePixelCount == 8 * 8)
        core.settle(offer, accepted: false)
        #expect(render(1)?.outcome == .unchanged)

        // A refused frame was never shown: its copy fails, and the next frame
        // draws everything again.
        try paint(2, green)
        let refused = CopyLog()
        try requireTrue(core.requestFrameCopy(4, request, completion: refused.receive), "no copy")
        #expect(render(1, .pending)?.copies?.ids == [4])
        core.settle(try #require(presenter.undecided), accepted: false)
        #expect(refused.outcomes == ["failed"])
        #expect(core.admission.shownFrame(outputID: 1) == firstShown &+ 2)
        #expect(render(1)?.telemetry?.fullDamage == true)

        // An output that goes away takes its undecided frame with it.
        try paint(2, blue)
        let orphaned = CopyLog()
        try requireTrue(core.requestFrameCopy(5, request, completion: orphaned.receive), "no copy")
        #expect(render(1, .pending)?.outcome == .offered)
        core.detachOutputGeometry(outputID: 1)
        #expect(orphaned.outcomes == ["failed"])
        attach(1)
        let reattached = core.admission.shownFrame(outputID: 1)
        #expect(reattached != firstShown &+ 2, "an output's frame numbers do not repeat")
        core.settle(try #require(presenter.undecided), accepted: true)
        #expect(core.admission.shownFrame(outputID: 1) == reattached)
        #expect(render(1)?.telemetry?.fullDamage == true)
        #expect(drawn.outcomes == ["copied"] && shown.outcomes == ["copied"])
        #expect(!dropped.isDone)
        #expect(validation.errorCount == 0)
    }

    /// The scene can move on between the request for a frame and its drawing.
    /// A frame of a publication that was replaced meanwhile fails before it
    /// draws, and leaves the output and its copies to the next.
    @Test func gpuDRM_aReplacedPublicationDrawsNothing() throws {
        let node = try NodeCore(applicationName: "ReplacedPublicationTests")
        let scene = node.scene
        let core = node.core
        let images = WindowClientExternalImages(core: core, renderDevice: node.renderDevice)
        let target = try requireValue(
            ScanoutBuffer.allocate(
                gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                modifiers: node.renderableAdvertisedModifiers(images), usage: .renderableOnly,
                device: core.gpu.device, keepDmaBufFdForKms: false),
            "could not allocate the output's target")
        let presenter = DmaBufTestPresenter(
            target: VulkanFrameTarget(
                image: target.imageHandle, width: 64, height: 64,
                format: vulkanFormatForDrm(target.drmFormat),
                tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
                initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
                usageFlags: DmaBufImageUse.renderTarget.usage,
                queueFamily: core.gpu.device.graphicsQueueFamily, hasAlpha: true,
                kind: .clientBackingStore))
        defer {
            core.waitForGpuIdle()
            core.shutdownRenderResources()
            withExtendedLifetime((node, target)) {}
        }
        core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: 64, logicalHeight: 64,
            pixelWidth: 64, pixelHeight: 64, fractionalScale: 1)
        let unshown = core.admission.shownFrame(outputID: 1)
        var layer = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 64, h: 64))
        layer.visualStyle = VisualStyle(backgroundColor: Color(1, 0, 0, 1))
        var create = Transaction(contextId: compositorContextId)
        create.created = [layer]
        create.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        try scene.store.ingest(create).get()
        let earlier = try requireValue(scene.publish(), "no room for the scene")
        var update = LayerPropertyUpdate(nodeId: 1)
        update.visualStyle = .set(VisualStyle(backgroundColor: Color(0, 1, 0, 1)))
        var change = Transaction(contextId: compositorContextId)
        change.propertyUpdates = [update]
        try scene.store.ingest(change).get()
        let current = try requireValue(scene.publish(), "no room for the scene")

        let copy = CopyLog()
        try requireTrue(
            core.requestFrameCopy(
                1, FrameCopyRequest(outputID: 1, width: 64, height: 64, destination: .pixels),
                completion: copy.receive), "no copy")
        var reports: [OutputFrameReport] = []
        core.renderReady(backend: presenter, adopted: earlier) { reports.append($0) }
        #expect(reports.map(\.outcome) == [.failed(.planning)])
        #expect(reports.first?.copies == nil)
        #expect(!copy.isDone)
        #expect(core.admission.shownFrame(outputID: 1) == unshown)

        core.renderReady(backend: presenter, adopted: current) { reports.append($0) }
        #expect(reports.last?.outcome == .submitted)
        #expect(reports.last?.copies?.ids == [1])
        try waitForCopy(core: core) { copy.isDone }
        #expect(copy.pixels.map { Array($0.prefix(4)) } == Self.bgra(Color(0, 1, 0, 1)))
    }

    /// Replace the surface before the first GPU read of its direct frame, and
    /// before the display accepts it where that takes a while. Both the image
    /// and its acquire belong to the older attachment.
    @Test(arguments: [PresentationAnswer.accepted, .pending])
    func gpuDRM_lateCopyPinsTheAcceptedAttachment(answer: PresentationAnswer) throws {
        let node = try NodeCore(applicationName: "ScanoutCopyTests")
        let scene = node.scene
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
                    acquireFenceFd: dup(ready.fence?.fileDescriptor ?? -1),
                    retaining: ClientAttachment(retired: log.handler(name))), "client import failed"
            )
        }
        try attach("shown", red: true)
        presenter.answer = answer
        let unshown = core.admission.shownFrame(outputID: 1)
        let drawn = core.lastSubmittedSerial
        let accepted = scene.renderWithScanout(backend: presenter)
        #expect(accepted == (answer == .accepted))
        #expect(core.lastSubmittedSerial == drawn, "a direct frame drew")
        if answer == .pending {
            // A refused buffer was never shown, and the next frame offers it
            // again.
            core.settle(try #require(presenter.undecided), accepted: false)
            #expect(core.admission.shownFrame(outputID: 1) == unshown)
            scene.renderWithScanout(backend: presenter)
        }
        #expect(core.gpu.hasPendingAcquire(forClientSurface: surface))
        try attach("successor", red: false)
        if answer == .pending { core.settle(try #require(presenter.undecided), accepted: true) }
        #expect(core.admission.shownFrame(outputID: 1) == unshown &+ 1)
        core.releaseRetiredGpuResources()
        #expect(log.released.isEmpty)
        #expect(!core.gpu.hasRetiringClientImages)
        let request = FrameCopyRequest<VulkanFrameTarget>(
            outputID: 1, width: 16, height: 16, destination: .pixels)
        let copy = CopyLog()
        try requireTrue(
            core.copyShownFrame(1, request, completion: copy.receive), "could not request a copy")
        try waitForCopy(core: core) { copy.isDone }
        let bytes = try requireValue(copy.pixels, "the direct frame has no pixels")
        #expect(Array(bytes.prefix(4)) == [0, 0, 255, 255])
        #expect(core.gpu.hasPendingAcquire(forClientSurface: surface))
        core.releaseRetiredGpuResources()
        #expect(log.released.isEmpty)

        let beforeCopy = core.lastSubmittedSerial
        let cancelled = CopyLog()
        try requireTrue(
            core.copyShownFrame(2, request, completion: cancelled.receive),
            "could not request a second copy")
        core.cancelFrameCopy(2)
        core.detachOutputGeometry(outputID: 1)
        core.releaseRetiredGpuResources(completedSubmissionSerial: beforeCopy)
        #expect(core.gpu.hasRetiringClientImages)
        #expect(log.released.isEmpty)
        try waitForCopy(core: core) { !core.hasPendingCaptureWork }
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        #expect(copy.outcomes == ["copied"] && !cancelled.isDone)
        #expect(log.released == ["shown"])
        var successor: RenderCorePixelCapture?
        try requireTrue(
            core.beginReadSurfaceTextureBGRA(3, clientSurfaceID: surface) {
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

    /// A client that captures into one buffer again and again has it
    /// imported once, and each capture leaves the frame it copied there,
    /// whatever the buffer held before. A reader of the buffer imports it
    /// once too, and the client's release closes both imports.
    @Test func gpuDRM_aCaptureDestinationImportsOnceWhileItLives() throws {
        let node = try NodeCore(applicationName: "CaptureReuseTests", enableValidation: true)
        let scene = node.scene
        let core = node.core
        defer { withExtendedLifetime(node) {} }
        let validation = try #require(core.gpu.device.instance.validation)
        let images = WindowClientExternalImages(core: core, renderDevice: node.renderDevice)
        core.onSurfaceReleaseSync = { [weak images] in images?.surfaceReleased($0) }
        let modifiers = node.renderableAdvertisedModifiers(images)
        guard
            let outputBuffer = ScanoutBuffer.allocate(
                gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                modifiers: modifiers, usage: .renderableOnly, device: core.gpu.device,
                keepDmaBufFdForKms: false),
            let destination = ScanoutBuffer.allocate(
                gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                modifiers: modifiers, usage: .renderableOnly, device: core.gpu.device,
                keepDmaBufFdForKms: true)
        else {
            throw VulkanLaneTestFailure.requirement("GBM allocation or DMA-BUF import failed")
        }
        defer { core.waitForGpuIdle() }
        let presenter = DmaBufTestPresenter(
            target: VulkanFrameTarget(
                image: outputBuffer.imageHandle, width: 64, height: 64,
                format: vulkanFormatForDrm(outputBuffer.drmFormat),
                tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
                initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
                usageFlags: DmaBufImageUse.renderTarget.usage,
                queueFamily: core.gpu.device.graphicsQueueFamily, hasAlpha: true,
                kind: .clientBackingStore))
        core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: 64, logicalHeight: 64,
            pixelWidth: 64, pixelHeight: 64, fractionalScale: 1)
        var background = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 64, h: 64))
        background.visualStyle = VisualStyle(backgroundColor: Color(0, 0, 0, 1))
        var create = Transaction(contextId: compositorContextId)
        create.created = [background]
        create.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        try scene.store.ingest(create).get()
        let planes = destination.planes.map {
            DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
        }
        let surface: UInt64 = 9
        let start = core.gpu.clientImports
        for (copy, color) in zip(
            UInt64(1)...,
            [Color(1, 0, 0, 1), Color(0, 1, 0, 1), Color(0, 0, 1, 1)])
        {
            var update = LayerPropertyUpdate(nodeId: 1)
            update.visualStyle = .set(VisualStyle(backgroundColor: color))
            var change = Transaction(contextId: compositorContextId)
            change.propertyUpdates = [update]
            try scene.store.ingest(change).get()
            let into = try requireValue(
                core.frameCopyTarget(
                    fd: destination.keptDmaBufFd, width: 64, height: 64,
                    drmFormat: destination.drmFormat, modifier: destination.modifier,
                    planes: planes, buffer: destination, client: 1),
                "the client's buffer is no capture target")
            let copied = CopyLog()
            try requireTrue(
                core.requestFrameCopy(
                    copy, FrameCopyRequest(outputID: 1, width: 64, height: 64, destination: into),
                    completion: copied.receive),
                "could not ask for a frame copy")
            try requireTrue(scene.renderWithScanout(backend: presenter), "the frame did not submit")
            try waitForCopy(core: core) { copied.isDone }
            #expect(copied.outcomes == ["copied"])
            core.waitForGpuIdle()

            // The client reads its buffer back, as a surface would show it.
            try requireTrue(
                core.registerSurfaceTexture(
                    clientSurfaceID: surface, fd: destination.keptDmaBufFd, width: 64, height: 64,
                    drmFormat: destination.drmFormat, modifier: destination.modifier,
                    planes: planes, contentGeneration: core.freshContentGeneration(),
                    retaining: ClientAttachment(retired: {}), bufferIdentity: destination,
                    client: 1),
                "the captured buffer did not import")
            var read: RenderCorePixelCapture?
            try requireTrue(
                core.beginReadSurfaceTextureBGRA(copy, clientSurfaceID: surface) { read = $0 },
                "could not read the captured buffer")
            try waitForCopy(core: core) { !core.hasPendingCaptureWork }
            let captured = try requireValue(read, "the captured buffer has no pixels")
            #expect(Array(captured.pixels.prefix(4)) == Self.bgra(color))
            core.releaseSurfaceTexture(clientSurfaceID: surface)
            core.waitForGpuIdle()
            core.releaseRetiredGpuResources()
        }

        let counts = core.gpu.clientImports
        #expect(counts.captureImports - start.captureImports == 1)
        #expect(counts.captureReuses - start.captureReuses == 2)
        #expect(counts.imports - start.imports == 1)
        #expect(counts.reuses - start.reuses == 2)
        #expect(core.gpu.clientImportResidency.idle == 2)
        core.gpu.releaseClientImports(of: destination)
        #expect(core.gpu.clientImportResidency.idle == 0)
        #expect(validation.errorCount == 0)
    }

    /// A 4K copy holds the pixels of the frame that took it, including
    /// when the output scans a client buffer out directly.
    @Test func gpuDRM_frameCopiesMatchPresentedPixelsAt4K() throws {
        let node = try NodeCore(applicationName: "FrameCopyTests")
        let scene = node.scene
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
        guard case .success = scene.store.ingest(transaction) else {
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
            guard case .success = scene.store.ingest(change) else {
                throw VulkanLaneTestFailure.requirement("the repaint was rejected")
            }
            return color
        }
        @discardableResult
        func pass(
            expecting outcome: OutputRenderOutcome = .submitted
        ) throws -> OutputFrameReport {
            var reported: OutputFrameReport?
            scene.renderWithScanout(backend: presenter) { reported = $0 }
            let report = try requireValue(reported, "the pass reported nothing")
            try requireTrue(report.outcome == outcome, "the frame came to \(report.outcome)")
            core.waitForGpuIdle()
            return report
        }
        _ = try repaint()
        try pass()

        let stride = Int(width) * 4
        let memfd = unsafe memfd_create(
            "nucleus-frame-copy", UInt32(MFD_CLOEXEC | MFD_ALLOW_SEALING))
        try requireTrue(memfd >= 0 && ftruncate(memfd, off_t(stride * Int(height))) == 0, "memfd")
        defer { close(memfd) }
        for copy in 1...UInt64(5) {
            let color = try repaint()
            let memory = try requireValue(
                FrameCopyMemory(fd: memfd, offset: 0, stride: stride, height: Int(height)),
                "could not map the copy's memory")
            let copied = CopyLog()
            try requireTrue(
                core.requestFrameCopy(
                    copy,
                    FrameCopyRequest(
                        outputID: 1, width: width, height: height,
                        destination: .memory(memory)), completion: copied.receive),
                "could not ask for a frame copy")
            #expect(try pass().copies?.ids == [copy])
            try waitForCopy(core: core) { copied.isDone }
            #expect(copied.outcomes == ["copied"])
            #expect(
                try Self.pixel(memfd, stride: stride, x: 1920, y: 1080)
                    == Self.bgra(color), "the copy holds the frame that took it")
        }
        // A finished copy leaves no mapping of the memory: its owner can seal
        // it against writes, as the control socket does before handing it on.
        #expect(
            fcntl(memfd, F_ADD_SEALS, Int32(0x8)) == 0,
            "a finished copy still maps its memory: errno \(errno)")

        // A small layer, whose changes damage only itself.
        var badge = LayerCreated(
            nodeId: 2, kind: .container, position: Point2D(x: 100, y: 100),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 50, h: 40))
        badge.visualStyle = VisualStyle(backgroundColor: Color(1, 1, 1, 1))
        var addBadge = Transaction(contextId: compositorContextId)
        addBadge.created = [badge]
        addBadge.inserted = [LayerInserted(nodeId: 2, parentId: 0, index: 1)]
        guard case .success = scene.store.ingest(addBadge) else {
            throw VulkanLaneTestFailure.requirement("the badge was rejected")
        }
        try pass()

        // Nothing changes: the copy holds what the output shows.
        let unchanged = CopyLog()
        try requireTrue(
            core.requestFrameCopy(
                6, FrameCopyRequest(outputID: 1, width: 64, height: 36, destination: .pixels),
                completion: unchanged.receive), "could not ask for a frame copy")
        let nothingNew = try pass(expecting: .unchanged)
        let shownCopies = try requireValue(
            nothingNew.copies, "the unchanged frame took no copy")
        #expect(shownCopies.ids == [6])
        try waitForCopy(core: core) { unchanged.isDone }
        #expect(unchanged.pixels != nil)

        // A copy that waits for a change asks for no frame and stays through
        // a pass that draws nothing new; the next frame that changes the
        // output takes it, numbered one past the frame shown, with what it
        // changed.
        let waiting = CopyLog()
        try requireTrue(
            core.requestFrameCopy(
                7,
                FrameCopyRequest(
                    outputID: 1, width: 64, height: 36, destination: .pixels,
                    waitsForChange: true), completion: waiting.receive),
            "could not ask for a waiting frame copy")
        #expect(
            try pass(expecting: .unchanged).copies == nil,
            "a frame that drew nothing new took the waiting copy")
        var recolor = LayerPropertyUpdate(nodeId: 2)
        recolor.visualStyle = .set(VisualStyle(backgroundColor: Color(1, 0, 0, 1)))
        var change = Transaction(contextId: compositorContextId)
        change.propertyUpdates = [recolor]
        guard case .success = scene.store.ingest(change) else {
            throw VulkanLaneTestFailure.requirement("the badge's recolor was rejected")
        }
        let recolored = try pass()
        let changed = try requireValue(recolored.copies, "the changed frame took no copy")
        #expect(changed.ids == [7])
        #expect(changed.frame == shownCopies.frame + 1, "the copy's frame follows the shown one")
        #expect(
            changed.damage == [FrameCopyRegion(x: 100, y: 100, width: 50, height: 40)],
            "the recolored badge is the frame's damage")
        try waitForCopy(core: core) { waiting.isDone }
        #expect(waiting.outcomes == ["copied"])

        // A layer copy draws only its subtree, as it is now, over
        // transparency: the badge, without the background around it.
        let badgeCopy = CopyLog()
        let current = try requireValue(scene.publish(), "the store had no room for the scene")
        try requireTrue(
            core.copyLayers(
                8,
                LayerCopyRequest(
                    contextID: compositorContextId.raw, rootLayerID: 2, outputID: 1,
                    logicalX: 90, logicalY: 90, scale: 1, width: 70, height: 60,
                    destination: .pixels), adopted: current,
                completion: badgeCopy.receive),
            "could not copy the badge's layers")
        try waitForCopy(core: core) { badgeCopy.isDone }
        let layer = try requireValue(badgeCopy.pixels, "the layer copy has no pixels")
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
                ).frame(acquireFence: ready.fence?.fileDescriptor, log.handler("client")),
                on: surface),
            "the client frame was not accepted")
        presenter.scannedOut = surface
        _ = try repaint()
        let scannedOut = CopyLog()
        try requireTrue(
            core.requestFrameCopy(
                9, FrameCopyRequest(outputID: 1, width: 64, height: 36, destination: .pixels),
                completion: scannedOut.receive), "could not ask for a frame copy")
        // A client's buffer is composed by nobody, so nothing was drawn and
        // what it changed is not known.
        let direct = try pass()
        #expect(direct.telemetry == nil)
        #expect(direct.copies?.ids == [9])
        #expect(direct.copies?.frame == changed.frame + 1)
        #expect(direct.copies?.damage == nil)
        try waitForCopy(core: core) { scannedOut.isDone }
        let pixels = try requireValue(scannedOut.pixels, "the scanned-out copy has no pixels")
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

    /// A capture into a buffer that holds an earlier frame draws what changed
    /// since, what the client says it lacks and the cursor, and leaves the
    /// rest. It draws everything when frames went by in between.
    @Test func gpuDRM_aCaptureDrawsOnlyWhatItsBufferLacks() throws {
        let node = try NodeCore(applicationName: "SparseCaptureTests", enableValidation: true)
        let scene = node.scene
        let core = node.core
        let validation = try #require(core.gpu.device.instance.validation)
        defer { withExtendedLifetime(node) {} }
        let images = WindowClientExternalImages(core: core, renderDevice: node.renderDevice)
        core.onSurfaceReleaseSync = { [weak images] in images?.surfaceReleased($0) }
        let modifiers = node.renderableAdvertisedModifiers(images)
        let side: UInt32 = 64
        func allocate(keepsFd: Bool) throws -> ScanoutBuffer {
            try requireValue(
                ScanoutBuffer.allocate(
                    gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: side, height: side,
                    modifiers: modifiers, usage: .renderableOnly, device: core.gpu.device,
                    keepDmaBufFdForKms: keepsFd), "no buffer")
        }
        let output = try allocate(keepsFd: false)
        let captured = try allocate(keepsFd: true)
        defer { core.waitForGpuIdle() }
        let presenter = DmaBufTestPresenter(
            target: VulkanFrameTarget(
                image: output.imageHandle, width: Int32(side), height: Int32(side),
                format: vulkanFormatForDrm(output.drmFormat),
                tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
                initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
                usageFlags: DmaBufImageUse.renderTarget.usage,
                queueFamily: core.gpu.device.graphicsQueueFamily, hasAlpha: true,
                kind: .clientBackingStore))
        core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: Double(side),
            logicalHeight: Double(side), pixelWidth: side, pixelHeight: side, fractionalScale: 1)
        var background = LayerCreated(
            nodeId: 1, kind: .container, bounds: Bounds(w: Float(side), h: Float(side)))
        background.visualStyle = VisualStyle(backgroundColor: Color(0, 0, 1, 1))
        var badge = LayerCreated(
            nodeId: 2, kind: .container, position: Point2D(x: 8, y: 8),
            bounds: Bounds(w: 8, h: 8))
        badge.visualStyle = VisualStyle(backgroundColor: Color(1, 1, 1, 1))
        var create = Transaction(contextId: compositorContextId)
        create.created = [background, badge]
        create.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 0, index: 1),
        ]
        try scene.store.ingest(create).get()

        func recolorBadge(_ color: Color) throws {
            var update = LayerPropertyUpdate(nodeId: 2)
            update.visualStyle = .set(VisualStyle(backgroundColor: color))
            var change = Transaction(contextId: compositorContextId)
            change.propertyUpdates = [update]
            try scene.store.ingest(change).get()
        }
        func pass() throws -> OutputFrameReport {
            var reported: OutputFrameReport?
            scene.renderWithScanout(backend: presenter) { reported = $0 }
            core.waitForGpuIdle()
            return try requireValue(reported, "the pass reported nothing")
        }
        var nextCopy: UInt64 = 0
        func copy(
            to destination: FrameCopyDestination<VulkanFrameTarget>,
            contents: FrameCopyContents? = nil, cursor: OutputCursor? = nil
        ) throws -> (log: CopyLog, frame: UInt64) {
            nextCopy += 1
            let log = CopyLog()
            try requireTrue(
                core.requestFrameCopy(
                    nextCopy,
                    FrameCopyRequest(
                        outputID: 1, width: Int32(side), height: Int32(side),
                        destination: destination, cursor: cursor, contents: contents),
                    completion: log.receive), "no copy")
            let report = try pass()
            let copies = try requireValue(report.copies, "the frame took no copy")
            try waitForCopy(core: core) { log.isDone }
            #expect(log.outcomes == ["copied"])
            return (log, copies.frame)
        }
        /// Capture into the client's buffer; returns the frame it holds.
        func capture(
            _ contents: FrameCopyContents? = nil, cursor: OutputCursor? = nil
        ) throws -> UInt64 {
            let target = try requireValue(
                core.frameCopyTarget(
                    fd: captured.keptDmaBufFd, width: side, height: side,
                    drmFormat: captured.drmFormat, modifier: captured.modifier,
                    planes: captured.planes.map {
                        DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                    }, buffer: captured, client: 1, holdingFrame: contents != nil),
                "the buffer is no capture target")
            return try copy(to: target, contents: contents, cursor: cursor).frame
        }
        var orange = nucleus.skia.Color()
        orange.r = 1
        orange.g = 0.5
        orange.a = 1
        var fences: [Any] = []
        /// Mark every pixel the next capture leaves alone.
        func scribble() throws {
            fences.append(
                try paint(
                    captured, width: Int32(side), height: Int32(side), color: orange, core: core))
            core.waitForGpuIdle()
        }
        /// The capture buffer's pixels at `points`, read by showing it.
        func read(_ points: [(Int, Int)]) throws -> [[UInt8]] {
            let surface = images.makeSurface()
            let released = ReleaseLog()
            try requireTrue(
                images.present(
                    DmaBufImageFrame.Parts(
                        fd: captured.keptDmaBufFd,
                        format: DmaBufFormat(
                            fourcc: captured.drmFormat, modifier: captured.modifier),
                        planes: captured.planes.map { ($0.offset, $0.stride) },
                        width: Int(side), height: Int(side)
                    ).frame(acquireFence: nil, released.handler("captured")), on: surface),
                "the captured buffer cannot be shown")
            presenter.scannedOut = surface
            defer {
                presenter.scannedOut = nil
                images.releaseSurface(surface)
                core.waitForGpuIdle()
                core.releaseRetiredGpuResources()
            }
            let shown = try copy(to: .pixels)
            let pixels = try requireValue(shown.log.pixels, "no pixels")
            return points.map { x, y in
                Array(pixels[(y * Int(side) + x) * 4..<(y * Int(side) + x + 1) * 4])
            }
        }
        let blue = Self.bgra(Color(0, 0, 1, 1))
        let red = Self.bgra(Color(1, 0, 0, 1))
        let green = Self.bgra(Color(0, 1, 0, 1))
        func isOrange(_ pixel: [UInt8]) -> Bool {
            pixel[0] < 8 && abs(Int(pixel[1]) - 128) < 8 && pixel[2] > 247
        }

        let first = try capture()
        #expect(try read([(40, 40)]) == [blue])
        // The badge is red in the next frame; the client lacks a corner.
        _ = try pass()
        let shown = try capture()
        #expect(shown != first)
        try recolorBadge(Color(1, 0, 0, 1))
        try scribble()
        let cursor = OutputCursor(
            pixels: [UInt8](repeating: 255, count: 4 * 4 * 4), width: 4, height: 4, x: 30, y: 30,
            generation: 1)
        let next = try capture(
            FrameCopyContents(
                frame: shown, stale: [FrameCopyRegion(x: 56, y: 56, width: 8, height: 8)]),
            cursor: cursor)
        #expect(next == shown &+ 1)
        let sparse = try read([(12, 12), (60, 60), (32, 32), (40, 40), (12, 40)])
        #expect(sparse[0] == red)
        #expect(sparse[1] == blue)
        #expect(sparse[2] == [255, 255, 255, 255])
        #expect(isOrange(sparse[3]) && isOrange(sparse[4]), "\(sparse)")

        // Frames the client never saw went by: nothing in the buffer counts.
        try recolorBadge(Color(1, 1, 0, 1))
        _ = try pass()
        try recolorBadge(Color(0, 1, 0, 1))
        try scribble()
        _ = try capture(FrameCopyContents(frame: next, stale: []))
        #expect(try read([(12, 12), (40, 40)]) == [green, blue])
        withExtendedLifetime(fences) {}
        #expect(validation.errorCount == 0)
        core.shutdownRenderResources()
        images.invalidate()
    }

    private func waitForCopy(core: RenderCore<VulkanRenderGPU>, until done: () -> Bool) throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !done(), ContinuousClock.now < deadline {
            core.pollWork()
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
        scene: ScenePublisher<VulkanRenderGPU>, log: ReleaseLog
    ) throws {
        let core = scene.core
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
                first.frame(
                    acquireFence: firstReady.fence?.fileDescriptor, log.handler("first")),
                on: surface)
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
        try checkComposition(scene: scene, surface: surface, target: target)
        #expect(!core.gpu.hasPendingAcquire(forClientSurface: surface))
        #expect(
            images.present(
                second.frame(
                    acquireFence: secondReady.fence?.fileDescriptor, log.handler("second")),
                on: surface))
        #expect(images.awaitingRelease)
        var resize = Transaction(contextId: compositorContextId)
        var resizedLayer = LayerPropertyUpdate(nodeId: 2)
        resizedLayer.bounds = Bounds(w: 16, h: 16)
        resizedLayer.content = .external(ClientSurfaceID(raw: UInt32(surface)))
        resize.propertyUpdates = [resizedLayer]
        guard case .success = scene.store.ingest(resize) else {
            throw VulkanLaneTestFailure.requirement("resized external image tree was rejected")
        }
        #expect(core.gpu.hasPendingAcquire(forClientSurface: surface))
        let resized = try captureComposition(scene: scene, target: target)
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
        let serial = core.submissions.allocate()
        let signal = unsafe UInt64(
            UInt(bitPattern: UnsafeMutableRawPointer(ready.semaphore.handle.raw)))
        let waits: [UInt64] = []
        let recording = unsafe recorder.snapRecording()
        let submission = unsafe producerContext.submitWithSemaphores(
            recording, waits.span, signal, serial, false)
        try requireTrue(submission.isOk(), "GBM producer submission failed")
        try requireTrue(ready.exportFence(), "GBM producer did not export a sync_file")
        return ready
    }

    private func checkComposition(
        scene: ScenePublisher<VulkanRenderGPU>, surface: UInt64, target: VulkanFrameTarget
    ) throws {
        scene.core.attachOutputGeometry(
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
        guard case .success = scene.store.ingest(transaction) else {
            throw VulkanLaneTestFailure.requirement("external image tree was rejected")
        }
        let image = try captureComposition(scene: scene, target: target)
        #expect(pixel(image, x: 2, y: 2) == [255, 0, 0, 255])
        #expect(pixel(image, x: 12, y: 12) == [0, 255, 0, 255])
        #expect(pixel(image, x: 30, y: 30) == [0, 0, 255, 255])
    }

    func captureComposition(
        scene: ScenePublisher<VulkanRenderGPU>, target: VulkanFrameTarget
    ) throws -> RenderCorePixelCapture {
        let core = scene.core
        var capture: RenderCorePixelCapture?
        var completed = false
        try requireTrue(
            core.requestFrameCopy(
                1, FrameCopyRequest(outputID: 1, width: 64, height: 64, destination: .pixels)
            ) { outcome in
                if case .copied(let pixels?) = outcome {
                    capture = pixels.bytes().map {
                        RenderCorePixelCapture(
                            pixels: $0, width: pixels.width, height: pixels.height)
                    }
                }
                completed = true
            },
            "could not ask for a frame copy")
        try requireTrue(
            scene.renderWithScanout(backend: DmaBufTestPresenter(target: target)),
            "external image composition did not submit")
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !completed && ContinuousClock.now < deadline {
            core.pollWork()
            sched_yield()
        }
        let image = try requireValue(capture, "external image capture did not complete")
        try requireTrue(
            image.width == 64 && image.height == 64, "invalid output capture dimensions")
        return image
    }

    func pixel(_ image: RenderCorePixelCapture, x: Int, y: Int) -> [UInt8] {
        let offset = (y * image.width + x) * 4
        return Array(image.pixels[offset..<(offset + 4)])
    }

}

extension DmaBufImageFrame {
    /// A single-plane buffer's frame fields, reusable across presentations.
    struct Parts {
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

/// Presents every frame into one target, or scans out the surface it is told.
final class DmaBufTestPresenter: DirectScanoutPresenter {

    private let target: VulkanFrameTarget?
    /// The client surface the output scans out directly; nil composites.
    var scannedOut: UInt64?
    /// What the display answers when handed a frame.
    var answer = PresentationAnswer.accepted
    /// The frame it has not answered yet.
    private(set) var undecided: FrameOffer?

    init(target: VulkanFrameTarget? = nil) { self.target = target }

    func tryDirectScanout(_ offer: FrameOffer) -> DirectScanoutAnswer {
        guard offer.outputID == 1, let scannedOut else { return .compose }
        switch answer {
        case .accepted: return .accepted(clientSurfaceID: scannedOut)
        case .refused: return .compose
        case .pending:
            undecided = offer
            return .pending(clientSurfaceID: scannedOut)
        }
    }

    func presentableOutputIDs() -> [UInt64] { [1] }
    func isReadyToPresent(_ outputID: UInt64) -> Bool { true }
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}
    func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? { target }
    func present(_ frame: RecordedFrame) -> PresentationAnswer {
        if answer == .pending { undecided = frame.offer }
        return answer
    }
    func didPresentFrame() {}
}
