internal import DmaBufLayout
import Drm
import EncodedImageTestSupport
import FrameExecution
import FramePlanning
import FramePlanningTestSupport
import Gbm
import Glibc
import NucleusDmaBuf
import NucleusGraphics
internal import NucleusRendering
import NucleusTypography
import PaintingVulkan
import RenderModel
import SkiaGraphiteBridge
import Testing
import TextBackend
import Vulkan
import VulkanC
import WindowClientRender

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

/// A window shows its paintings, its pictures and what its views' clients give
/// them, in buffers it has in turn with its compositor. Its host is told of
/// each frame and of each buffer, whatever fails.
@MainActor
@Suite(.serialized) struct NativeWindowTests {
    /// The buffers a window is drawn into, in turn, as its presenter has them.
    /// Its compositor has each in between.
    private final class Buffers: PresentationBackend {
        final class Buffer {
            let image: GbmRenderTarget
            let done: RenderCompletionSemaphore
            var holdsFrame = false

            init(_ image: GbmRenderTarget, _ done: RenderCompletionSemaphore) {
                self.image = image
                self.done = done
            }
        }

        private let pool: [Buffer]
        private let history = FinalPassHistory()
        private var turn = 0
        private var current: Buffer { pool[turn] }
        /// The one with the frame shown last.
        private(set) var shown: Buffer?
        /// What the last frame wrote into it; nil for all of it.
        private(set) var written: Region?
        /// How often the images that the last frame shared with others changed
        /// hands for it. Each came from its other holder and went back, but
        /// for a buffer that was drawn whole: nobody has to hand over what is
        /// not kept.
        private(set) var handovers = 0
        /// Whether the device is to note how long it draws a frame.
        var measuresGPU = false

        init(_ gpu: VulkanRenderGPU, on drm: DrmDeviceLifetime) throws {
            let gbm = try requireValue(GbmDevice(drm), "no GBM device")
            let modifiers = gpu.renderTargetDmaBufFormats
                .filter { $0.format == DrmFourcc.argb8888 }.map(\.modifier)
            pool = try (0..<3).map { _ in
                Buffer(
                    try requireValue(
                        GbmRenderTarget(
                            device: gpu.device, gbm: gbm, width: UInt32(side),
                            height: UInt32(side), drmFormat: DrmFourcc.argb8888,
                            modifiers: modifiers), "no buffer"),
                    try requireValue(
                        RenderCompletionSemaphore(device: gpu.device), "no semaphore"))
            }
        }

        func presentableOutputIDs() -> [UInt64] { [1] }
        func isReadyToPresent(_ outputID: UInt64) -> Bool { true }
        func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}
        func holdsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool {
            contentRange == .standard
        }
        func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? {
            current.image.frameTarget(
                signaling: current.done, holdingFrame: current.holdsFrame,
                measureGPU: measuresGPU)
        }
        func finalPassTarget(_ outputID: UInt64) -> FinalPassHistory.Target? {
            history.target(for: current)
        }
        func didSubmitTarget(_ frame: RecordedFrame) -> Bool {
            guard let fence = current.done.exportSyncFile() else { return false }
            defer { close(fence) }
            var readable = pollfd(fd: fence, events: Int16(POLLIN), revents: 0)
            guard unsafe poll(&readable, 1, 5_000) == 1 else { return false }
            current.holdsFrame = true
            return true
        }
        func present(_ frame: RecordedFrame) -> PresentationAnswer {
            (shown, written) = (current, frame.written)
            let sampled = Set(
                frame.contributions.filter { $0.path == .sampled }.map(\.clientSurfaceID))
            handovers = (frame.written == nil ? 1 : 2) + 2 * sampled.count
            turn = (turn + 1) % pool.count
            return .accepted
        }
        func didPresentFrame() {}
    }

    /// Draws as the composer it holds does, but makes nothing ahead of frames,
    /// and refuses them when it is told to.
    private final class UnpreparedComposer: FrameComposer {
        let composer: VulkanFrameComposer
        /// What frames hold that it has no way to draw.
        var unsupported: String?
        init(_ composer: VulkanFrameComposer) { self.composer = composer }

        func warmup() -> @Sendable () -> Int { { 0 } }

        var kept: any FrameKeeper { composer.kept }
        func upload(_ raster: nucleus.skia.RasterImage) -> MadeImage<SampledImage> {
            composer.upload(raster)
        }
        func makeKept(_ format: CompositionFormat) -> MadeImage<AnyObject> {
            composer.makeKept(format)
        }
        func render(
            _ frame: PreparedFrame, as serial: UInt64, into target: VulkanFrameTarget,
            history: FinalPassHistory.Target?, copies: [ComposerCopy<VulkanFrameTarget>],
            showing source: any ComposerSource
        ) throws(ComposerFailure) -> DrawnFrame {
            if let unsupported {
                throw ComposerFailure(.unsupported(unsupported), isPainted: false)
            }
            return try composer.render(
                frame, as: serial, into: target, history: history, copies: copies,
                showing: source)
        }
        func copy(
            _ copies: [ComposerCopy<VulkanFrameTarget>], of subject: ComposerSubject,
            as serial: UInt64, showing source: any ComposerSource
        ) throws(ComposerFailure) -> DrawnCopies {
            try composer.copy(copies, of: subject, as: serial, showing: source)
        }
        func finished(through graphite: UInt64) -> UInt64 { composer.finished(through: graphite) }
        func takeTime(of serial: UInt64, with graphite: SubmissionTime) -> SubmissionTime {
            composer.takeTime(of: serial, with: graphite)
        }
        func forget(output: UInt64) { composer.forget(output: output) }
        func relieveMemory() { composer.relieveMemory() }
        func shutdown() { composer.shutdown() }
    }

    /// A window's renderer and what it shows.
    @MainActor private final class Window {
        let node: ExternalImageDmaBufTests.NodeCore
        let images: WindowClientExternalImages
        let log = ReleaseLog()
        private(set) var buffers: Buffers
        let surface: UInt64
        private(set) var picture: UInt64 = 0
        /// The buffers lent to it, and what draws each.
        private var lent: [(ScanoutBuffer, DrmRenderSync)] = []
        var core: RenderCore<VulkanRenderGPU> { node.core }
        private var host: SwiftResourceHost { node.scene.store.resourceHost }
        /// How many pipelines its frames had to wait for.
        private(set) var compiled: UInt64 = 0

        init(isPrepared: Bool = true) throws {
            node = try ExternalImageDmaBufTests.NodeCore(
                applicationName: "Native windows", enableValidation: true,
                makeComposer: { gpu, driver in
                    let composer = VulkanFrameComposer(gpu, driver)
                    return isPrepared ? composer : composer.map(UnpreparedComposer.init)
                })
            images = WindowClientExternalImages(core: node.core, renderDevice: node.renderDevice)
            buffers = try Buffers(node.core.gpu, on: node.drm)
            surface = images.makeSurface()
            node.core.onSurfaceReleaseSync = { [weak images] in images?.surfaceReleased($0) }
            core.attachOutputGeometry(
                outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: Double(side) / 1.5,
                logicalHeight: Double(side) / 1.5, pixelWidth: UInt32(side),
                pixelHeight: UInt32(side), fractionalScale: 1.5)
            try build()
        }

        func close() {
            core.waitForGpuIdle()
            core.shutdownRenderResources()
            images.invalidate()
        }

        /// A background, two paintings with a picture in them, a lent buffer, and
        /// a rounded plate that throws a shadow over all of them. Only Graphite
        /// can draw the second painting, for its curve.
        private func build() throws {
            picture = host.images.register(
                ImageSource(
                    content: .raw(
                        RawPixelBuffer(
                            width: 8, height: 8, order: .rgba, isPremultiplied: true,
                            pixels: (0..<64).flatMap { [UInt8($0 * 3), 40, 90, 255] }))))
            func layer(_ id: UInt64, _ x: Float, _ y: Float, _ side: Float) -> LayerCreated {
                FrameDriverTests.layer(id, x: x, y: y, w: side, h: side)
            }
            var ground = layer(1, 0, 0, 96)
            ground.visualStyle = VisualStyle(backgroundColor: Color(0.1, 0.2, 0.3, 1))
            var painting = layer(2, 6, 5, 32)
            painting.initialContent = .paint(try paint(0, withCurve: false))
            var sketch = layer(5, 4, 54, 32)
            sketch.initialContent = .paint(try paint(0, withCurve: true))
            var view = layer(3, 46, 8, 32)
            view.initialContent = .external(ClientSurfaceID(raw: UInt32(surface)))
            var plate = layer(4, 30, 30, 36)
            plate.visualStyle = VisualStyle(
                backgroundColor: Color(0.7, 0.4, 0.2, 0.8),
                shadow: LayerShadow(
                    offsetX: 2, offsetY: 3, blurRadius: 5, color: Color(r: 0, g: 0, b: 0, a: 0.6)))
            var transaction = Transaction(contextId: compositorContextId)
            transaction.created = [ground, painting, sketch, view, plate]
            transaction.inserted = transaction.created.enumerated().map {
                LayerInserted(nodeId: $1.nodeId, parentId: 0, index: UInt32($0))
            }
            var corners = LayerPropertyUpdate(nodeId: 4)
            corners.cornerRadii = (9, 9, 9, 9)
            transaction.propertyUpdates = [corners]
            try node.scene.store.ingest(transaction).get()
        }

        private func paint(_ step: Int, withCurve: Bool) throws -> PaintContentHandle {
            var payload: [UInt8] = []
            var commands = [
                PaintCommand(
                    kind: .roundedRect, x: 0, y: 0, w: 32, h: 32, radius: 6,
                    color: Color(0.6, 0.4, 0.2, 1)),
                PaintCommand(kind: .image, x: 3, y: 3, w: 16, h: 16, imageHandle: picture),
                PaintCommand(
                    kind: .rect, x: Float(3 + step * 5 % 20), y: 22, w: 6, h: 6,
                    color: Color(1, 1, 1, 1)),
            ]
            if withCurve {
                let curve = try requireValue(
                    PaintPayload.append(
                        to: &payload, verbs: [.move, .cubic], points: [4, 26, 12, 4, 20, 30, 28, 6]),
                    "no curve")
                commands.append(
                    PaintCommand(
                        kind: .path, x: 2, y: 2, w: 28, h: 28, strokeWidth: 2.5,
                        color: Color(r: 0.2, g: 0.6, b: 0.8, a: 0.9),
                        payloadOffset: curve.offset, payloadLength: curve.length, stroke: true))
            }
            return host.paintContents.register(commands, payload: payload, width: 32, height: 32)
        }

        func edit(_ update: LayerPropertyUpdate) throws {
            var transaction = Transaction(contextId: compositorContextId)
            transaction.propertyUpdates = [update]
            try node.scene.store.ingest(transaction).get()
        }

        /// Have its paintings show the white square elsewhere.
        func repaint(_ step: Int) throws {
            for (layer, withCurve) in [(UInt64(2), false), (5, true)] {
                var update = LayerPropertyUpdate(nodeId: layer)
                update.content = .paint(try paint(step, withCurve: withCurve))
                try edit(update)
            }
        }

        /// Lend its view another buffer, left of `color` and right of black,
        /// whose drawing it has to wait for.
        func lend(_ color: nucleus.skia.Color, named name: String) throws {
            let buffer = try requireValue(
                ScanoutBuffer.allocate(
                    gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: 32, height: 32,
                    modifiers: node.renderableAdvertisedModifiers(images),
                    usage: .renderableOnly, device: core.gpu.device, keepDmaBufFdForKms: true),
                "no buffer for the view")
            var black = nucleus.skia.Color()
            black.a = 1
            let ready = try ExternalImageDmaBufTests().paint(
                buffer, width: 32, height: 32, color: color, right: black, core: core)
            lent.append((buffer, ready))
            let isShown = images.present(
                DmaBufImageFrame.Parts(
                    fd: buffer.keptDmaBufFd,
                    format: DmaBufFormat(fourcc: buffer.drmFormat, modifier: buffer.modifier),
                    planes: buffer.planes.map { ($0.offset, $0.stride) }, width: 32, height: 32
                ).frame(acquireFence: ready.fence?.fileDescriptor, log.handler(name)),
                on: surface)
            try requireTrue(isShown, "the view refused its buffer")
            try damageView()
        }

        /// Move the plate and its shadow away from the view.
        func clearView() throws {
            var move = LayerPropertyUpdate(nodeId: 4)
            move.position = Point2D(x: 60, y: 60)
            try edit(move)
        }

        func damageView(w: Float = 32, h: Float = 32) throws {
            var update = LayerPropertyUpdate(nodeId: 3)
            update.content = .external(ClientSurfaceID(raw: UInt32(surface)))
            update.contentDamage = [RenderRect(x: 0, y: 0, w: w, h: h)]
            try edit(update)
        }

        /// Have the view show `video`, which holds `format` as `encoding` says.
        func show(
            _ video: VulkanDmaBuf, _ format: UInt32, as encoding: YCbCrEncoding
        ) throws {
            let (width, height) = (YCbCrImageTests.width, YCbCrImageTests.height)
            try requireTrue(
                core.registerSurfaceTexture(
                    clientSurfaceID: surface, fd: video.fileDescriptor, width: UInt32(width),
                    height: UInt32(height), drmFormat: format, modifier: video.modifier,
                    planes: video.planes.map {
                        DmaBufPlane(offset: $0.offset, rowPitch: $0.rowPitch)
                    },
                    contentGeneration: core.freshContentGeneration(), bufferIdentity: video,
                    client: 1, encoding: encoding), "the video did not import as \(encoding)")
            // More than the view, whatever its size is by now.
            try damageView(w: 64, h: 64)
        }

        /// What the view's client holds in memory.
        private var memory = [UInt8](repeating: 0, count: 32 * 32 * 4)

        /// Have the view show what its client left in memory, once `pixel`, blue
        /// first, is in each of `rows`. Only these are sent, or all without any.
        func upload(
            _ pixel: [UInt8], rows: Range<Int>? = nil,
            format: ClientPixelFormat = .premultipliedBGRA
        ) throws {
            for at in ((rows ?? 0..<32).lowerBound * 32)..<((rows ?? 0..<32).upperBound * 32) {
                memory.replaceSubrange(at * 4..<at * 4 + 4, with: pixel)
            }
            try sendMemory(rows: rows, format: format)
        }

        /// Have the view show `pixels`, 32 to a row, from its client's memory.
        func upload(pixels: [UInt8]) throws {
            memory = pixels
            try sendMemory(rows: nil, format: .premultipliedBGRA)
        }

        /// Have the view's client declare the colors of its buffers.
        func declare(_ color: SurfaceColor) throws {
            try requireTrue(
                core.setClientSurfaceColor(clientSurfaceID: surface, color),
                "the renderer cannot read \(color)")
            try damageView()
        }

        private func sendMemory(rows: Range<Int>?, format: ClientPixelFormat) throws {
            let staging = try requireValue(
                core.makeClientStaging(byteCount: memory.count), "the renderer stages no images")
            let mapped = unsafe mmap(
                nil, memory.count, PROT_READ | PROT_WRITE, MAP_SHARED, staging.descriptor, 0)
            try requireTrue(unsafe mapped != MAP_FAILED, "could not map the staging")
            unsafe UnsafeMutableRawBufferPointer(start: mapped, count: memory.count)
                .copyBytes(from: memory)
            unsafe munmap(mapped, memory.count)
            let upload = try requireValue(
                ClientUpload(
                    staging: staging, width: 32, height: 32, stride: 32 * 4, format: format,
                    rows: rows.map { [$0] }, lease: nil, receipt: ClientUploadReceipt()),
                "could not describe the upload")
            try requireTrue(
                core.registerClientUpload(clientSurfaceID: surface, upload: upload),
                "the renderer refused the upload")
            try damageView()
        }

        /// Ask for the scene's next frame as it is now.
        func ask() throws -> OutputRenderOutcome {
            let published = try requireValue(node.scene.publish(), "no room for the scene")
            var outcome: OutputRenderOutcome?
            core.renderReady(backend: buffers, adopted: published) {
                outcome = $0.outcome
                compiled += $0.telemetry?.compiledPipelines ?? 0
            }
            return try requireValue(outcome, "the window has no report")
        }

        /// The same, and wait until the GPU is done.
        func show() throws -> OutputRenderOutcome {
            let outcome = try ask()
            core.waitForGpuIdle()
            core.releaseRetiredGpuResources()
            return outcome
        }

        /// Show frames until the last has nothing new, and its picture is in.
        func settle() throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while try show() != .unchanged
                || core.frameDriver?.imageResidency(handle: picture) != .resident
            {
                try requireTrue(ContinuousClock.now < deadline, "the window never settled")
            }
        }

        /// The pixels that `ask` has the renderer copy and give to what it is
        /// handed.
        private func taken(
            _ what: String, _ ask: (@escaping (FrameCopyOutcome) -> Void) throws -> Bool
        ) throws -> [UInt8] {
            let copied = try finished(what, ask)
            return try requireValue(copied?.bytes(), "\(what) has no pixels")
        }

        /// Wait for the copy that `ask` asks for. One into an image has no
        /// pixels to give.
        @discardableResult private func finished(
            _ what: String, _ ask: (@escaping (FrameCopyOutcome) -> Void) throws -> Bool
        ) throws -> FrameCopyPixels? {
            var ended: FrameCopyOutcome?
            let isTaken = try ask { ended = $0 }
            try requireTrue(isTaken, "\(what) was refused")
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while ended == nil, ContinuousClock.now < deadline {
                core.pollWork()
                sched_yield()
            }
            guard case .copied(let pixels) = ended else {
                throw VulkanLaneTestFailure.requirement("\(what) was not copied")
            }
            return pixels
        }

        /// Its next frame, as `request` copies it.
        func nextFrame(_ request: FrameCopyRequest<VulkanFrameTarget>) throws -> [UInt8] {
            try taken("the next frame") { done in
                guard core.requestFrameCopy(1, request, completion: done) else { return false }
                return try ask() == .submitted
            }
        }

        /// What it shows now, as `request` copies it.
        func shownFrame(_ request: FrameCopyRequest<VulkanFrameTarget>) throws -> [UInt8] {
            try taken("the shown frame") { core.copyShownFrame(2, request, completion: $0) }
        }

        /// Have both its paintings show `source`, one of them alone.
        func show(_ source: ImageSource) throws {
            picture = host.images.register(source)
            let command = PaintCommand(kind: .image, x: 0, y: 0, w: 32, h: 32, imageHandle: picture)
            let clear = PaintCommand(kind: .rect, x: 0, y: 0, w: 1, h: 1, color: Color(0, 0, 0, 0))
            for (layer, count) in [(UInt64(2), 0), (5, DirectPainting.maximumCommands)] {
                var update = LayerPropertyUpdate(nodeId: layer)
                update.content = .paint(
                    host.paintContents.register(
                        [command] + Array(repeating: clear, count: count), width: 32, height: 32))
                try edit(update)
            }
        }

        /// Have its plate show `label`, and nothing cut its corners, so that
        /// Graphite draws the label without a texture.
        func write(_ label: PaintCommand) throws {
            var update = LayerPropertyUpdate(nodeId: 4)
            update.cornerRadii = (0, 0, 0, 0)
            update.content = .paint(host.paintContents.register([label], width: 36, height: 36))
            try edit(update)
        }

        /// The plate and its shadow over nothing, at twice their size.
        func plate() throws -> [UInt8] {
            let published = try requireValue(node.scene.publish(), "no room for the scene")
            return try taken("the plate") {
                core.copyLayers(
                    3, Self.plate(into: .pixels), adopted: published, completion: $0)
            }
        }

        /// The same, drawn into a buffer that a client lends for it.
        func plateInBuffer() throws -> [UInt8] {
            let buffer = try requireValue(
                ScanoutBuffer.allocate(
                    gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: UInt32(plateSide),
                    height: UInt32(plateSide),
                    modifiers: node.renderableAdvertisedModifiers(images),
                    usage: .renderableOnly, device: core.gpu.device, keepDmaBufFdForKms: true),
                "no buffer for the plate")
            let planes = buffer.planes.map {
                DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
            }
            let target = try requireValue(
                core.frameCopyTarget(
                    fd: buffer.keptDmaBufFd, width: buffer.width, height: buffer.height,
                    drmFormat: buffer.drmFormat, modifier: buffer.modifier, planes: planes,
                    buffer: buffer, client: 1), "the buffer is no capture target")
            let published = try requireValue(node.scene.publish(), "no room for the scene")
            try finished("the plate") {
                core.copyLayers(3, Self.plate(into: target), adopted: published, completion: $0)
            }
            core.waitForGpuIdle()
            defer { core.gpu.releaseClientImports(of: buffer) }
            return try read(
                DmaBufImageDescriptor(
                    fd: dup(buffer.keptDmaBufFd), width: buffer.width, height: buffer.height,
                    drmFormat: buffer.drmFormat, modifier: buffer.modifier, planes: planes,
                    use: .renderTarget))
        }

        private static func plate(
            into destination: FrameCopyDestination<VulkanFrameTarget>
        ) -> LayerCopyRequest<VulkanFrameTarget> {
            LayerCopyRequest(
                contextID: compositorContextId.raw, rootLayerID: 4, outputID: 1, logicalX: 20,
                logicalY: 20, scale: 2, width: plateSide, height: plateSide,
                destination: destination)
        }

        /// What its view's client shows, as the client's own pixels.
        func clientPixels() throws -> [UInt8] {
            var read: RenderCorePixelCapture?
            try requireTrue(
                core.beginReadSurfaceTextureBGRA(4, clientSurfaceID: surface) { read = $0 },
                "the client was not read")
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while core.hasPendingCaptureWork, ContinuousClock.now < deadline {
                core.pollWork()
                sched_yield()
            }
            return try requireValue(read, "the client has no pixels").pixels
        }

        /// Have its view show a snapshot of what its client shows now.
        func freeze() throws {
            let snapshot = host.snapshots.reserve()
            try requireTrue(
                core.captureSurfaceSnapshot(snapshot, of: surface), "no snapshot was taken")
            var update = LayerPropertyUpdate(nodeId: 3)
            update.content = .snapshot(snapshot)
            try edit(update)
        }

        /// Have it drawn into buffers that hold nothing yet, and so whole.
        func renewBuffers() throws { buffers = try Buffers(core.gpu, on: node.drm) }

        /// Its pixels, read from the buffer as its compositor reads it.
        func pixels() throws -> [UInt8] {
            let image = try requireValue(buffers.shown, "nothing was shown").image
            return try read(
                DmaBufImageDescriptor(
                    fd: dup(image.fileDescriptor), width: image.width, height: image.height,
                    drmFormat: image.drmFormat, modifier: image.modifier,
                    planes: image.planes, use: .renderTarget))
        }

        /// The pixels of a buffer the renderer gave back to whoever lent it.
        private func read(_ image: DmaBufImageDescriptor) throws -> [UInt8] {
            let gpu = core.gpu
            guard let imported = importDmaBufImage(device: gpu.device, descriptor: image)
            else { throw VulkanLaneTestFailure.requirement("the buffer did not import") }
            let read = VkOwnedImageBox(consuming: imported)
            defer { withExtendedLifetime(read) {} }
            let recorder = unsafe gpu.graphiteContext.makeRecorder()
            let surface = unsafe ScanoutSurface.wrap(
                recorder: recorder,
                params: ScanoutImageParams(
                    image: read.borrowed.handle.raw, memory: nil, allocSize: 0,
                    width: Int32(image.width), height: Int32(image.height),
                    format: vulkanFormatForDrm(image.drmFormat),
                    tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
                    initialLayout: VK_IMAGE_LAYOUT_GENERAL,
                    usageFlags: DmaBufImageUse.renderTarget.usage,
                    queueFamilyIndex: VK_QUEUE_FAMILY_FOREIGN_EXT, hasAlpha: true))
            defer { core.waitForGpuIdle() }
            return try requireValue(
                unsafe readGraphiteSurfaceRGBA(context: gpu.graphiteContext, surface: surface),
                "no readback")
        }

        /// Bring up another device in place of the one it lost.
        func replaceDevice() throws {
            let (bootstrap, qualification) = try makeBootstrap(
                on: node.drm, applicationName: "Native windows", enableValidation: true)
            try requireTrue(
                core.replaceLostDevice(bootstrap: bootstrap, qualification: qualification),
                "no device replaced the lost one")
            try renewBuffers()
        }

        func expectNoValidationErrors() throws {
            #expect(try #require(core.gpu.device.instance.validation).errorCount == 0)
        }
    }

    private nonisolated static let side: Int32 = 144
    /// The size of what its plate is copied into.
    private nonisolated static let plateSide: Int32 = 120

    /// The ground's color, which nothing else covers but the layers over it.
    private static let ground = SIMD4<Double>(0.1, 0.2, 0.3, 1)

    /// `color` over the ground as a window's buffer holds it, or nil where that
    /// depends on how a buffer blends what it has no room for.
    private static func overGround(_ color: SIMD4<Double>) -> [UInt8]? {
        let isWithin = (0..<3).allSatisfy { (0...1).contains(color[$0]) }
        guard isWithin || color.w == 1 else { return nil }
        let shown = (color + ground * (1 - color.w))
            .clamped(lowerBound: SIMD4(), upperBound: SIMD4(1, 1, 1, 1))
        return (0..<4).map { UInt8((shown[$0] * 255).rounded()) }
    }

    /// The pixels of a window's `shown` in `columns` of `rows`.
    private static func pixels(
        _ shown: [UInt8], _ columns: Range<Int>, _ rows: Range<Int>
    ) -> [UInt8] {
        rows.flatMap { row in
            let start = row * Int(side)
            return shown[(start + columns.lowerBound) * 4..<(start + columns.upperBound) * 4]
        }
    }

    /// Whether pixels are the same but for `tolerance` in each channel.
    private static func isClose(_ one: [UInt8], _ other: [UInt8], within tolerance: Int) -> Bool {
        zip(one, other).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }
    }

    /// `pixels` with red and blue in each other's place.
    private static func swizzled(_ pixels: [UInt8]) -> [UInt8] {
        var result = pixels
        for at in stride(from: 0, to: result.count, by: 4) { result.swapAt(at, at + 2) }
        return result
    }

    /// The pixel at (`x`, `y`) points, in order red, green, blue, alpha.
    private static func pixel(_ pixels: [UInt8], _ x: Double, _ y: Double) -> [UInt8] {
        let at = (Int(y * 1.5) * Int(side) + Int(x * 1.5)) * 4
        return Array(pixels[at..<(at + 4)])
    }

    /// How many pixels of two windows differ by more than `tolerance`, and by
    /// how much at most.
    private static func difference(
        _ one: [UInt8], _ other: [UInt8], beyond tolerance: Int
    ) -> (count: Int, largest: Int, first: String) {
        var (count, largest, first) = (0, 0, "")
        for at in stride(from: 0, to: one.count, by: 4) {
            let most = (at..<(at + 4)).map { abs(Int(one[$0]) - Int(other[$0])) }.max() ?? 0
            guard most > tolerance else { continue }
            if count == 0 {
                first =
                    "(\(at / 4 % Int(side)), \(at / 4 / Int(side))) \(one[at..<(at + 4)]) "
                    + "and \(other[at..<(at + 4)])"
            }
            count += 1
            largest = max(largest, most)
        }
        return (count, largest, first)
    }

    private static func color(_ r: Float, _ g: Float, _ b: Float) -> nucleus.skia.Color {
        nucleus.skia.Color(r: r, g: g, b: b, a: 1)
    }

    /// The same edits reach two windows, one of which gets new buffers for each
    /// frame and so is drawn whole. The other one looks the same, writes only
    /// what its buffer lacks, and lets go of the buffers that the frames after
    /// it no longer show. The renderer takes every buffer from its holder and
    /// gives it back, which neither pixels nor validation would show it leaving
    /// out.
    @Test func gpuDRM_aRepairedWindowLooksAsOneDrawnWhole() throws {
        let windows = try [Window(), Window()]
        defer { for window in windows { window.close() } }
        let composer = try requireValue(
            windows[0].core.composer as? VulkanFrameComposer, "no native renderer")
        var repaired = 0
        // Where the paintings' white squares and the view's buffer were last.
        var (square, green) = (0.0, Float(0))
        for step in 0..<14 {
            var shown: [[UInt8]] = []
            try windows[1].renewBuffers()
            let before = composer.work
            if step.isMultiple(of: 4) { green = Float(4 + step) / 20 }
            if step % 3 != 2 { square = Double(step * 5 % 20) }
            for window in windows {
                if step.isMultiple(of: 4) {
                    try window.lend(Self.color(0.1, green, 0.6), named: "buffer \(step)")
                }
                if step % 3 != 2 {
                    try window.repaint(step)
                } else {
                    var move = LayerPropertyUpdate(nodeId: 4)
                    move.position = Point2D(x: 28 + Float(step) * 1.25, y: 30 - Float(step) / 3)
                    try window.edit(move)
                }
                if step == 0 {
                    try window.settle()
                } else {
                    #expect(try window.show() == .submitted)
                }
                shown.append(try window.pixels())
            }
            if step > 0 { #expect(windows[1].buffers.written == nil, "step \(step)") }
            if windows[0].buffers.written != nil { repaired += 1 }
            let difference = Self.difference(shown[0], shown[1], beyond: 0)
            #expect(
                difference.count == 0,
                "step \(step): \(difference.count) pixels differ, by \(difference.largest) at most: \(difference.first)"
            )
            let lent = Self.pixel(shown[0], 50, 12)
            let expected = [0.1, Double(green), 0.6, 1].map { UInt8(($0 * 255).rounded()) }
            #expect(Self.isClose(lent, expected, within: 1), "step \(step): \(lent)")
            // Farther right the plate's shadow reaches it.
            if square < 15 {
                #expect(
                    Self.pixel(shown[0], 12 + square, 30) == [255, 255, 255, 255], "step \(step)")
            }
            #expect(windows[0].log.released == windows[1].log.released, "step \(step)")
            // The first step takes several frames.
            if step > 0 {
                #expect(composer.work.submissions - before.submissions == 1, "step \(step)")
                #expect(
                    composer.work.handovers - before.handovers == windows[0].buffers.handovers,
                    "step \(step)")
            }
        }
        #expect(repaired > 6, "only \(repaired) frames kept what a buffer held")
        #expect(windows[0].log.released == ["buffer 0", "buffer 4", "buffer 8"])
        for window in windows { try window.expectNoValidationErrors() }
    }

    /// Checks a copy of the window that shows `shown`, whose pixels are blue
    /// first where the window's are red first.
    private static func expect(
        _ copy: [UInt8], of request: FrameCopyRequest<VulkanFrameTarget>, toShow shown: [UInt8],
        _ what: String
    ) {
        let (width, height) = (Int(request.width), Int(request.height))
        let result = CopyReference(swizzled(shown), width: Int(side)).check(
            copy, width: width, height: height, of: request.source
        ) { x, y in
            guard let cursor = request.cursor else { return nil }
            let (column, row) = (x - Int(cursor.x), y - Int(cursor.y))
            guard (0..<Int(cursor.width)).contains(column), (0..<Int(cursor.height)).contains(row)
            else { return nil }
            let at = (row * Int(cursor.width) + column) * 4
            return Array(cursor.pixels[at..<at + 4])
        }
        #expect(result.wrong == 0, "\(what): \(result)")
        #expect(result.compared * 3 > width * height, "\(what): \(result)")
        #expect((result.pointed > 0) == (request.cursor != nil), "\(what): \(result)")
    }

    /// What is taken of a window looks as the window does: its next frame, the
    /// one it shows, some of its layers over nothing, what its client shows,
    /// and the snapshot that stands in for the client afterwards. The second
    /// client is brighter than the window's buffers can say.
    @Test(arguments: [
        SurfaceColorSpace.sRGB,
        .parametric(primaries: .bt2020, transfer: .perceptualQuantizer(referenceWhite: 203)),
    ])
    func gpuDRM_whatIsTakenOfAWindowLooksAsItDoes(_ space: SurfaceColorSpace) throws {
        let window = try Window()
        defer { window.close() }
        let color = SurfaceColor(space: space, alpha: .premultiplied)
        try window.lend(Self.color(0.8, 0.4, 0.2), named: "buffer")
        window.core.setClientSurfaceColor(clientSurfaceID: window.surface, color)
        try window.settle()
        let client = try requireValue(
            Self.overGround(ColorReference.shown(SIMD4(0.8, 0.4, 0.2, 1), as: color)), "no color")
        // Translucent and partly outside, as an arrow at an edge is.
        let pointer = OutputCursor(
            pixels: (0..<144).flatMap { pixel -> [UInt8] in
                let alpha = pixel % 12 * 23
                return [UInt8(alpha / 4), UInt8(alpha / 2), UInt8(alpha), UInt8(alpha)]
            }, width: 12, height: 12, x: -3, y: 40, generation: 1)
        typealias Request = FrameCopyRequest<VulkanFrameTarget>
        let requests: [(name: String, request: Request)] = [
            (
                "whole",
                Request(outputID: 1, width: Self.side, height: Self.side, destination: .pixels)
            ),
            (
                "with the pointer",
                Request(
                    outputID: 1, width: Self.side, height: Self.side, destination: .pixels,
                    cursor: pointer)
            ),
            (
                "a part, enlarged",
                Request(
                    outputID: 1, source: FrameCopyRegion(x: 60, y: 9, width: 48, height: 40),
                    width: 72, height: 60, destination: .pixels)
            ),
            (
                "shrunk, with the pointer",
                Request(
                    outputID: 1, width: Self.side / 2, height: Self.side / 2, destination: .pixels,
                    cursor: pointer)
            ),
        ]
        for (step, (name, request)) in requests.enumerated() {
            try window.repaint(step + 1)
            let next = try window.nextFrame(request)
            let shown = try window.pixels()
            Self.expect(next, of: request, toShow: shown, "the next frame, \(name)")
            try Self.expect(
                window.shownFrame(request), of: request, toShow: shown, "the shown frame, \(name)")
        }
        // Nothing in the corner, and neither the plate nor its shadow is opaque.
        let plate = try window.plate()
        #expect(Array(plate.prefix(4)) == [0, 0, 0, 0])
        let alphas = Set(stride(from: 3, to: plate.count, by: 4).map { plate[$0] })
        let most = try #require(alphas.max())
        #expect(most > 204 && most < 255 && alphas.count > 20)
        // The shadow's 0.6 is under the plate's 0.8.
        let middle = Array(plate[(56 * Int(Self.plateSide) + 56) * 4..<(56 * 120 + 57) * 4])
        #expect(Self.isClose(middle, [41, 82, 143, 235], within: 2), "\(middle)")
        let texts = TextSystem()
        try requireTrue(SkiaTextLayoutBackend.install(in: texts), "no text backend")
        let layout = try requireValue(
            SkiaTextLayoutBackend().createLayout(
                AttributedText(runs: [TextRun(text: "Agfy", font: Font(pointSize: 12))]),
                containerWidth: 34, paragraphStyle: ParagraphStyle(), scale: 1), "no layout")
        defer { SkiaTextLayoutBackend().releaseLayout(layout.handle) }
        var label = PaintCommand(
            kind: .textLayout, x: 3, y: 8, w: 32, h: 16, color: Color(0.9, 0.8, 0.4, 1),
            textLayoutHandle: layout.handle.rawValue)
        label.overridesForeground = true
        try window.write(label)
        // It has pixels of the label alone, wherever it is drawn.
        let labeled = try window.plate()
        #expect(stride(from: 3, to: labeled.count, by: 4).contains { labeled[$0] == 255 })
        let lent = try Self.swizzled(window.plateInBuffer())
        #expect(Self.difference(labeled, lent, beyond: 1).count == 0)

        // The left half of what the client drew, and the black right of it.
        let own = try Self.swizzled(window.clientPixels())
        #expect(own.count == 32 * 32 * 4)
        #expect(Self.isClose(Array(own[0..<4]), client, within: 2), "\(own[0..<4])")
        #expect(Array(own.suffix(4)) == [0, 0, 0, 255])

        // The client goes once it is in the snapshot, which looks as it did.
        #expect(try window.show() == .submitted)
        let before = try window.pixels()
        #expect(Self.isClose(Self.pixel(before, 50, 12), client, within: 2))
        try window.freeze()
        window.images.releaseSurface(window.surface)
        #expect(try window.show() == .submitted)
        #expect(window.log.released == ["buffer"])
        for step in 6..<8 {
            try window.repaint(step)
            #expect(try window.show() == .submitted)
            let after = try window.pixels()
            // The view's part of the window, which nothing else changed. Where
            // its enlarged halves meet, the client's buffer blends them as the
            // client encodes them, and the snapshot as the window does.
            for columns in [69..<92, 94..<117] {
                let (one, other) = (
                    Self.pixels(before, columns, 12..<60), Self.pixels(after, columns, 12..<60)
                )
                #expect(Self.isClose(one, other, within: 1), "step \(step), \(columns)")
            }
        }
        try window.expectNoValidationErrors()
    }

    /// A picture's gain map brightens it as far as the display can show, by
    /// itself and inside a painting, and it follows the display.
    @Test func gpuDRM_aGainMapIsAsBrightAsTheDisplayCanShow() throws {
        let window = try Window()
        defer { window.close() }
        // The gain map leaves its left half gray and gives the right half up to
        // four times the light.
        let picture = ImageSource(
            content: .encoded(
                bytes: TestUltraHDR.encode(width: 64, height: 64, gray: 128, boostStops: 2)),
            maxWidth: 64, maxHeight: 64)
        try window.settle()
        try window.show(picture)
        for (headroom, code) in [(Float(1), 128), (2, 176), (8, 239), (1, 128)] {
            window.core.setOutputHeadroom(outputID: 1, headroom: headroom)
            try window.settle()
            let shown = try window.pixels()
            // Clear of the plate and its shadow, in the left half and the right.
            for (left, right, y) in [(10.0, 34.0, 12.0), (8.0, 32.0, 80.0)] {
                for (x, code) in [(left, 128), (right, code)] {
                    let pixel = Self.pixel(shown, x, y)
                    #expect(abs(Int(pixel[0]) - code) <= 2, "\(pixel) at \(x), \(headroom)")
                }
            }
        }
        try window.expectNoValidationErrors()
    }

    /// The device notes how long it draws the frames of one window, and not of
    /// the other. Both show the same for the same work.
    @Test func gpuDRM_measuringAWindowsFramesChangesNothingOfThem() throws {
        let windows = try [Window(), Window()]
        defer { for window in windows { window.close() } }
        for window in windows {
            try window.lend(Self.color(0.2, 0.6, 0.4), named: "lent")
            try window.settle()
        }
        windows[0].buffers.measuresGPU = true
        var measured: [[UInt64?]] = [[], []]
        for (index, window) in windows.enumerated() {
            window.core.onFrameRecord = {
                if case .completed(_, .finished(let nanoseconds)) = $0 {
                    measured[index].append(nanoseconds)
                }
            }
        }
        for step in 1...6 {
            let work = try windows.map { window in
                let composer = try requireValue(
                    window.core.composer as? VulkanFrameComposer, "no native renderer")
                let before = composer.work
                // Every other frame has nothing to be painted first.
                if step.isMultiple(of: 2) {
                    try window.repaint(step)
                } else {
                    var move = LayerPropertyUpdate(nodeId: 4)
                    move.position = Point2D(x: 28 + Float(step), y: 30)
                    try window.edit(move)
                }
                #expect(try window.show() == .submitted)
                return composer.work.since(before)
            }
            #expect(work[0] == work[1], "step \(step)")
            #expect(try windows[0].pixels() == windows[1].pixels(), "step \(step)")
        }
        #expect(measured[0].count == 6 && measured[0].allSatisfy { $0 != nil })
        #expect(measured[1] == Array(repeating: nil, count: 6))
        for window in windows { try window.expectNoValidationErrors() }
    }

    /// Graphite submits a frame's paintings by themselves, and the device's
    /// time for the frame counts both. A frame with neither painting nor
    /// shadow to draw is timed alone, and no part passes for the whole.
    @Test func gpuDRM_theTimeOfAFrameCoversItsPaintings() throws {
        let window = try Window()
        defer { window.close() }
        try window.lend(Self.color(0.2, 0.6, 0.4), named: "lent")
        try window.settle()
        window.buffers.measuresGPU = true
        let composer = try requireValue(
            window.core.composer as? VulkanFrameComposer, "no native renderer")
        // Far longer than any frame, to tell the parts of a sum apart.
        let paintings = UInt64.max / 2
        func time(paintings: UInt64?) -> UInt64? {
            composer.takeTime(
                of: window.core.lastSubmittedSerial, with: .init(gpuNanoseconds: paintings)
            ).gpuNanoseconds
        }

        try window.repaint(1)
        #expect(try window.show() == .submitted)
        #expect(try requireValue(time(paintings: paintings), "no time") > paintings)
        // It is taken once. After that Graphite's does not pass for it.
        #expect(time(paintings: 7) == nil)

        try window.repaint(2)
        #expect(try window.show() == .submitted)
        #expect(time(paintings: nil) == nil)

        var move = LayerPropertyUpdate(nodeId: 4)
        move.position = Point2D(x: 34, y: 30)
        try window.edit(move)
        #expect(try window.show() == .submitted)
        #expect(try requireValue(time(paintings: paintings), "no time") < paintings)
        try window.expectNoValidationErrors()
    }

    /// A window shows what a client leaves in memory: all of it, the rows it
    /// changed, without the alpha it does not mean, and as it goes from a buffer
    /// of its own to memory and back. A repaired window looks as one drawn
    /// whole. Nobody hands over the image of the client's memory.
    @Test func gpuDRM_aWindowShowsItsClientsMemory() throws {
        let windows = try [Window(), Window()]
        defer { for window in windows { window.close() } }
        let composer = try requireValue(
            windows[0].core.composer as? VulkanFrameComposer, "no native renderer")
        /// Shows what `change` did in both, the second of which is drawn whole.
        /// The first takes its own buffer if that holds a frame, and gives it
        /// back. It does both with a lent one.
        func show(
            _ step: String, isLent: Bool = false, _ change: (Window) throws -> Void
        ) throws -> [UInt8] {
            let before = composer.work
            try windows[1].renewBuffers()
            let shown = try windows.map { window in
                try change(window)
                #expect(try window.show() == .submitted, "\(step)")
                return try window.pixels()
            }
            let difference = Self.difference(shown[0], shown[1], beyond: 0)
            #expect(
                difference.count == 0,
                "\(step): \(difference.count) pixels differ, by \(difference.largest) at most: \(difference.first)"
            )
            #expect(windows[1].buffers.written == nil, "\(step)")
            #expect(windows[0].log.released == windows[1].log.released, "\(step)")
            let handovers = (windows[0].buffers.written == nil ? 1 : 2) + (isLent ? 2 : 0)
            #expect(composer.work.handovers - before.handovers == handovers, "\(step)")
            return shown[0]
        }

        for window in windows {
            try window.lend(Self.color(0.2, 0.8, 0.2), named: "lent")
            try window.settle()
        }
        let first = try show("all of it") { try $0.upload([30, 60, 90, 128]) }
        // Half of the ground, 0.1, 0.2 and 0.3, is under it.
        for (shown, expected) in zip(Self.pixel(first, 50, 12), [103, 85, 68, 255]) {
            #expect(abs(Int(shown) - expected) <= 1)
        }
        let rows = try show("some rows") { try $0.upload([200, 100, 50, 255], rows: 8..<14) }
        #expect(Self.pixel(rows, 50, 12) == Self.pixel(first, 50, 12))
        #expect(Self.pixel(rows, 50, 18) == [50, 100, 200, 255])
        let opaque = try show("no alpha") {
            try $0.upload([10, 20, 240, 7], format: .opaqueBGRX)
        }
        #expect(Self.pixel(opaque, 50, 12) == [240, 20, 10, 255])
        let moved = try show("something else") { try $0.repaint(3) }
        #expect(Self.pixel(moved, 50, 12) == [240, 20, 10, 255])
        let lent = try show("a buffer again", isLent: true) {
            try $0.lend(Self.color(0.2, 0.2, 0.8), named: "lent again")
        }
        #expect(Self.pixel(lent, 50, 12) == [51, 51, 204, 255])
        for window in windows { try window.expectNoValidationErrors() }
    }

    /// A client's colors look as the standards define them, whatever space and
    /// alpha it declares for them: enlarged to the display's scale, shrunk, and
    /// after it declares them anew without another buffer.
    @Test(arguments: SurfaceAlpha.allCases)
    func gpuDRM_aClientsColorsLookAsItDeclaresThem(_ alpha: SurfaceAlpha) throws {
        let window = try Window()
        defer { window.close() }
        try window.clearView()
        let patches = ColorPatches(alpha)
        try window.upload(pixels: patches.pixels)
        try window.settle()
        // Adobe RGB (1998) as its profile maps it to D50.
        let profile = SurfaceColorSpace.calibrated(
            transfer: .curve(.power(2.19921875)),
            toXYZ: [
                0.60974, 0.20528, 0.14919, 0.31111, 0.62567, 0.06322, 0.01947, 0.06087, 0.74457,
            ])
        let camera = SurfaceTransfer.curve(
            .inverseCameraCurve(alpha: 1.099, power: 0.45, slope: 4.5, beta: 0.018))
        let spaces: [(name: String, space: SurfaceColorSpace)] = [
            ("sRGB", .sRGB),
            ("Display P3", .parametric(primaries: .displayP3, transfer: .curve(.sRGB))),
            ("linear", .parametric(primaries: .sRGB, transfer: .curve(.linear))),
            ("BT.2020", .parametric(primaries: .bt2020, transfer: camera)),
            (
                "PQ",
                .parametric(
                    primaries: .bt2020, transfer: .perceptualQuantizer(referenceWhite: 203))
            ),
            (
                "HLG",
                .parametric(
                    primaries: .bt2020,
                    transfer: .hybridLogGamma(referenceWhite: 203, peak: 1000, systemGamma: 1.2))
            ),
            ("a profile", profile),
        ]
        /// Checks the middle of each patch, `side` pixels wide, in `space`.
        func check(_ shown: [UInt8], as space: SurfaceColorSpace, patch side: Int, _ step: String) {
            var (compared, wrong, first) = (0, 0, "")
            for row in 0..<8 {
                for column in 0..<8 {
                    let color = patches.shown(column: column, row: row, as: space)
                    guard let expected = Self.overGround(color) else { continue }
                    compared += 1
                    let (x, y) = (69 + column * side + side / 2, 12 + row * side + side / 2)
                    let index = (y * Int(Self.side) + x) * 4
                    let pixel = Array(shown[index..<index + 4])
                    guard !Self.isClose(pixel, expected, within: 2) else { continue }
                    if wrong == 0 {
                        first = "color \(row), alpha \(column): \(pixel), expected \(expected)"
                    }
                    wrong += 1
                }
            }
            #expect(wrong == 0, "\(step): \(wrong) of \(compared) patches are wrong: \(first)")
            #expect(compared >= 24, "\(step): only \(compared) patches compared")
        }
        var seen: [String: [UInt8]] = [:]
        for (name, space) in spaces {
            // The window is settled in premultiplied sRGB.
            if !space.isSRGB || alpha != .premultiplied {
                try window.declare(SurfaceColor(space: space, alpha: alpha))
                #expect(try window.show() == .submitted, "\(name)")
            }
            let shown = try window.pixels()
            check(shown, as: space, patch: 6, name)
            #expect(!seen.values.contains(shown), "\(name) changed nothing")
            seen[name] = shown
        }
        // A client that declares what its display is described as declares the
        // display's whole profile.
        try window.declare(SurfaceColor(space: .icc(TestPNG.displayP3Profile()), alpha: alpha))
        #expect(try window.show() == .submitted)
        let named = try #require(seen["Display P3"])
        #expect(Self.difference(try window.pixels(), named, beyond: 1).count == 0)

        try window.declare(SurfaceColor(space: profile, alpha: alpha))
        var shrink = LayerPropertyUpdate(nodeId: 3)
        shrink.bounds = Bounds(w: 16, h: 16)
        try window.edit(shrink)
        #expect(try window.show() == .submitted)
        check(try window.pixels(), as: profile, patch: 3, "shrunk")
        try window.expectNoValidationErrors()
    }

    /// A client's video looks as it declares, in every encoding and in the
    /// colors it declares besides: at its own size, enlarged, shrunk, and after
    /// it declares one buffer anew.
    @Test(arguments: [DrmFourcc.nv12, DrmFourcc.p010])
    func gpuDRM_aClientsVideoLooksAsItDeclares(_ format: UInt32) throws {
        let window = try Window()
        defer { window.close() }
        let composer = try requireValue(
            window.core.composer as? VulkanFrameComposer, "no native renderer")
        try window.clearView()
        // Eight patches of one color each, in two rows.
        func patch(_ column: Int, _ row: Int) -> YCbCrImageTests.Sample {
            YCbCrImageTests.patches[(column + row) % YCbCrImageTests.patches.count]
        }
        let video = try YCbCrImageTests.buffer(format, device: window.core.gpu.device) {
            patch($0 / 16, $1 / 8)
        }
        try window.settle()
        // Its size in the window's pixels.
        var (width, height) = (48.0, 48.0)
        func resize(_ w: Float, _ h: Float) throws {
            var update = LayerPropertyUpdate(nodeId: 3)
            update.bounds = Bounds(w: w, h: h)
            try window.edit(update)
            (width, height) = (Double(w) * 1.5, Double(h) * 1.5)
        }
        /// Shows the next frame, and checks the middle of each patch in it.
        @discardableResult func show(
            _ step: String, as encoding: YCbCrEncoding, _ color: SurfaceColor = .sRGB
        ) throws -> [UInt8] {
            #expect(try window.show() == .submitted, "\(step)")
            let shown = try window.pixels()
            var compared = 0
            for row in 0..<2 {
                for column in 0..<4 {
                    let stored = YCbCrImageTests.color(of: patch(column, row), format, encoding)
                    guard
                        let expected = Self.overGround(ColorReference.shown(stored, as: color))
                    else { continue }
                    compared += 1
                    let x = 69 + Int((Double(column) + 0.5) / 4 * width)
                    let y = 12 + Int((Double(row) + 0.5) / 2 * height)
                    let at = (y * Int(Self.side) + x) * 4
                    let pixel = Array(shown[at..<at + 4])
                    #expect(
                        Self.isClose(pixel, expected, within: 2),
                        "\(step), patch \(column), \(row): \(pixel), expected \(expected)")
                }
            }
            #expect(compared == 8, "\(step)")
            return shown
        }

        var seen: Set<[UInt8]> = []
        for matrix in YCbCrEncoding.Matrix.allCases {
            for range in YCbCrEncoding.Range.allCases {
                let encoding = YCbCrEncoding(matrix: matrix, range: range)
                try window.show(video, format, as: encoding)
                #expect(seen.insert(try show("\(matrix) \(range)", as: encoding)).inserted)
            }
        }
        // As many of its pixels as the window has there, then more and fewer.
        for (w, h) in [(128 / 3, 32 / 3), (46, 40), (12, 9)] as [(Float, Float)] {
            try resize(w, h)
            for x in YCbCrEncoding.ChromaPosition.allCases {
                for y in YCbCrEncoding.ChromaPosition.allCases {
                    let encoding = YCbCrEncoding(chromaX: x, chromaY: y)
                    try window.show(video, format, as: encoding)
                    #expect(
                        seen.insert(try show("\(w) by \(h), \(x) \(y)", as: encoding)).inserted)
                }
            }
        }

        // What it does not decode to sRGB is converted after.
        let encoding = YCbCrEncoding(matrix: .bt2020)
        try window.show(video, format, as: encoding)
        var color = SurfaceColor.sRGB
        for transfer in [
            SurfaceTransfer.perceptualQuantizer(referenceWhite: 203),
            .hybridLogGamma(referenceWhite: 203, peak: 1000, systemGamma: 1.2),
        ] {
            color = SurfaceColor(space: .parametric(primaries: .bt2020, transfer: transfer))
            try window.declare(color)
            #expect(seen.insert(try show("\(transfer)", as: encoding, color)).inserted)
        }

        // Frames of one encoding make nothing after its first.
        let (waited, work) = (window.compiled, composer.work)
        for step in 0..<3 {
            try window.show(video, format, as: encoding)
            try show("frame \(step)", as: encoding, color)
        }
        #expect(window.compiled == waited)
        #expect(composer.work.pipelines == work.pipelines)
        #expect(composer.work.descriptorWrites == work.descriptorWrites)
        #expect(composer.work.submissions == work.submissions + 3)
        try window.expectNoValidationErrors()
    }

    /// A frame that holds something the composer cannot draw is not drawn
    /// without it: the window keeps the frame before, and the next one it can
    /// draw is whole.
    @Test func gpuDRM_aWindowIsNotDrawnWithoutWhatItsComposerCannotDraw() throws {
        let window = try Window(isPrepared: false)
        defer { window.close() }
        let composer = try requireValue(
            window.core.composer as? UnpreparedComposer, "no native renderer")
        try window.lend(Self.color(0.2, 0.8, 0.2), named: "first")
        try window.settle()
        let before = try window.pixels()
        #expect(Self.pixel(before, 50, 12) == [51, 204, 51, 255])

        composer.unsupported = "a picture"
        try window.damageView()
        #expect(try window.show() == .failed(.recording))
        #expect(try window.pixels() == before)
        try window.repaint(2)
        #expect(try window.show() == .failed(.recording))
        composer.unsupported = nil

        try window.lend(Self.color(0.2, 0.2, 0.8), named: "second")
        #expect(window.core.gpu.hasPendingAcquire(forClientSurface: window.surface))
        #expect(try window.show() == .submitted)
        #expect(!window.core.gpu.hasPendingAcquire(forClientSurface: window.surface))
        let after = try window.pixels()
        #expect(Self.pixel(after, 50, 12) == [51, 51, 204, 255])
        // The white square moved while no frame could show it.
        #expect(Self.pixel(after, 22, 30) == [255, 255, 255, 255])
        try window.expectNoValidationErrors()
    }

    /// The composer's pipelines are made before a window's first frame. A frame
    /// that has to wait for one of them reports it, as it does Graphite's.
    @Test func gpuDRM_aFrameReportsThePipelinesItWaitsFor() throws {
        /// How many pipelines the frames of a window waited for, and how many
        /// its composer made.
        func pipelines(isPrepared: Bool) throws -> (waited: UInt64, made: Int) {
            let window = try Window(isPrepared: isPrepared)
            defer { window.close() }
            try window.lend(Self.color(0.2, 0.6, 0.4), named: "lent")
            try window.settle()
            for step in 1..<3 {
                try window.repaint(step)
                #expect(try window.show() == .submitted)
            }
            try window.expectNoValidationErrors()
            let composer =
                window.core.composer as? VulkanFrameComposer
                ?? (window.core.composer as? UnpreparedComposer)?.composer
            return (window.compiled, try requireValue(composer, "no composer").work.pipelines)
        }
        // Both wait for the same ones of Graphite's.
        let prepared = try pipelines(isPrepared: true)
        let unprepared = try pipelines(isPrepared: false)
        #expect(unprepared.made > 0 && unprepared.made < prepared.made)
        #expect(unprepared.waited == prepared.waited + UInt64(unprepared.made))
    }

    /// A window can become eligible for scanout after it has started drawing,
    /// move between displays and return to ordinary composition. Each change
    /// must reach the buffer without compiling a pipeline on the frame thread.
    @Test func gpuDRM_displayPreferencesUsePreparedConversions() throws {
        let window = try Window()
        defer { window.close() }
        let composer = try requireValue(
            window.core.composer as? VulkanFrameComposer, "no native renderer")
        try window.lend(Self.color(0.2, 0.6, 0.4), named: "lent")
        try window.settle()
        let original = try window.pixels()
        let made = composer.work.pipelines
        let waited = window.compiled

        var display = OutputColorState.sRGBDefault
        display.primaries = .displayP3
        func converted(_ transfer: OutputTransferFunction) throws -> [UInt8] {
            display.transfer = transfer
            window.core.setOutputColor(outputID: 1, color: display, targetBits: 8)
            #expect(try window.show() == .submitted)
            return try window.pixels()
        }
        let p3 = try converted(.sRGB)
        let gamma = try converted(.gamma(2.2))
        let lighter = try converted(.gamma(2.8))
        // A difference from dithering alone would not prove the curve changed.
        #expect(Self.difference(p3, original, beyond: 2).count > 0)
        #expect(Self.difference(gamma, p3, beyond: 2).count > 0)
        #expect(Self.difference(lighter, gamma, beyond: 2).count > 0)
        #expect(try converted(.sRGB) == p3)
        window.core.clearOutputColor(outputID: 1)
        #expect(try window.show() == .submitted)
        #expect(try window.pixels() == original)
        #expect(composer.work.pipelines == made)
        #expect(window.compiled == waited)
        try window.expectNoValidationErrors()
    }

    /// The queue has nothing of the paintings that Graphite refuses. A window
    /// that then stays idle does not take them for work the GPU never finishes.
    @Test func gpuDRM_nothingWaitsForPaintingsTheQueueNeverTook() throws {
        let window = try Window()
        defer { window.close() }
        try window.settle()
        #expect(window.core.stallCheckDelay == nil)

        try window.repaint(1)
        unsafe window.core.gpu.graphiteContext.failInsertion(.invalidRecording, 0)
        #expect(try window.ask() != .submitted)
        _ = window.core.pollCompletedSubmissionSerial()
        #expect(window.core.stallCheckDelay == nil)

        try window.settle()
        try window.expectNoValidationErrors()
    }

    /// What a window's renderer can lose on the way to its next frame.
    enum Loss: CaseIterable { case submission, context, device }

    /// Whatever a frame loses, it shows nothing. A later one shows the scene as
    /// it is by then, from the renderer or the device that took over, as if
    /// drawn for the first time. Nothing keeps what was lost.
    @Test(arguments: Loss.allCases)
    func gpuDRM_aWindowIsDrawnAgainAfter(_ loss: Loss) throws {
        let window = try Window()
        defer { window.close() }
        try window.lend(Self.color(0.2, 0.6, 0.4), named: "lent")
        try window.settle()
        let driver = ObjectIdentifier(try requireValue(window.core.frameDriver, "no renderer"))
        weak let composer = window.core.composer as? VulkanFrameComposer
        #expect(composer != nil)

        // Graphite draws the painting with a curve, before the frame.
        try window.repaint(1)
        let context = unsafe window.core.gpu.graphiteContext
        switch loss {
        case .submission: unsafe context.failInsertion(.invalidRecording, 0)
        case .context: unsafe context.failInsertion(.addCommandsFailed, 0)
        case .device: unsafe context.loseDevice()
        }
        #expect(try window.show() != .submitted)
        #expect(window.core.isDeviceLost == (loss == .device))
        if loss == .device {
            try window.expectNoValidationErrors()
            try window.replaceDevice()
            // Its clients lend their buffers to the device that shows them.
            try window.lend(Self.color(0.2, 0.6, 0.4), named: "lent again")
        }
        try window.settle()
        let after = ObjectIdentifier(try requireValue(window.core.frameDriver, "no renderer"))
        #expect((after == driver) == (loss == .submission))
        #expect((composer != nil) == (loss == .submission))

        let fresh = try Window()
        defer { fresh.close() }
        try fresh.repaint(1)
        try fresh.lend(Self.color(0.2, 0.6, 0.4), named: "lent")
        try fresh.settle()
        let shown = try window.pixels()
        #expect(try shown == fresh.pixels())
        #expect(Self.pixel(shown, 16, 30) == [255, 255, 255, 255])
        try window.expectNoValidationErrors()
        try fresh.expectNoValidationErrors()
    }
}
