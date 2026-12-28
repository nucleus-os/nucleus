import CompositorDisplayPlanning
internal import DmaBufLayout
import Drm
import FrameExecution
import FramePlanning
import Glibc
import NucleusGraphics
internal import NucleusRendering
internal import NucleusSynchronization
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

// Windows stay on screen when the renderer fails.
// An output here shows three windows side by side: an idle one whose client
// sent SHM pixels once, an idle one whose client still holds the DMA-BUF it
// attached, and one whose client sends new SHM pixels every frame. A copy
// waits for the next frame. The renderer's Graphite context then fails that
// frame's insertion, as a context whose command buffers are lost does, and the
// test plays the display through the frames that follow.
@MainActor
@Suite(.serialized) struct RendererRecoveryTests {
    private static let outputID: UInt64 = 1
    /// The output's binding.
    private static let generation: UInt64 = 7
    /// Each window's side. The output holds the three in a row.
    private static let side: UInt32 = 32
    private static let idleSHM: UInt64 = 11
    private static let heldDmabuf: UInt64 = 12
    private static let animated: UInt64 = 13
    private static let surfaces = [idleSHM, heldDmabuf, animated]
    /// The layer of `paintCurve`.
    private static let curve: UInt64 = 9

    private static let red: [UInt8] = [0, 0, 255, 255]
    private static let blue = nucleus.skia.Color(r: 0, g: 0, b: 1, a: 1)
    /// `blue` as a copy's BGRA pixel.
    private static let blueBGRA: [UInt8] = [255, 0, 0, 255]
    /// The animated window's `frame`th image, a green that changes a little
    /// each time.
    private static func green(_ frame: Int) -> [UInt8] { [0, UInt8(96 + 8 * frame), 0, 255] }

    private struct Lane {
        let renderer: CompositorRenderer
        let frames: ScanoutRenderer
        let scene: ScenePublisher<VulkanRenderGPU>
        let gbm: GbmDeviceLifetime
        /// The layouts the buffers here are allocated in.
        let modifiers: [UInt64]
        /// For a display on another device, the linear buffer of each slot
        /// it reads the frames copied into.
        var destinations: [ExportedDmaBufImage] = []
        /// The output's slots, whose copies fill `destinations`.
        var drawings: [SlotDrawing] = []
        var core: RenderCore<VulkanRenderGPU> { renderer.core }

        /// `DMA_BUF_IOCTL_SYNC`, which brackets CPU access to a DMA-BUF,
        /// and its `DMA_BUF_SYNC_READ` and `DMA_BUF_SYNC_END` flags.
        static let dmaBufIoctlSync: UInt = 0x4008_6200
        static let dmaBufSyncRead: UInt64 = 1
        static let dmaBufSyncEnd: UInt64 = 4

        /// The BGRA pixel at the center of each window in each slot the
        /// display device reads, once every copy submitted into them ended.
        /// A copy is submitted once its frame's render is accepted, which can
        /// be after the frame's draw returned.
        @MainActor
        func shown() throws -> [[[UInt8]]] {
            for drawing in drawings { _ = drawing.copy?.waitForLastCopy() }
            return try destinations.map { destination in
                let plane = try requireValue(destination.planes.first, "no plane")
                let length = Int(plane.offset + plane.rowPitch * UInt64(destination.height))
                let mapped = try unsafe requireValue(
                    mmap(nil, length, PROT_READ, MAP_SHARED, destination.fileDescriptor, 0),
                    "could not map a slot")
                try #require(unsafe mapped != MAP_FAILED)
                defer { _ = unsafe munmap(mapped, length) }
                // The CPU reads what the GPU wrote only between the start and
                // the end of its access.
                func access(_ flags: UInt64) -> Bool {
                    var sync = flags | Self.dmaBufSyncRead
                    return unsafe ioctl(destination.fileDescriptor, Self.dmaBufIoctlSync, &sync)
                        == 0
                }
                try #require(access(0), "could not start reading a slot")
                defer { _ = access(Self.dmaBufSyncEnd) }
                let bytes = unsafe mapped.assumingMemoryBound(to: UInt8.self)
                let side = Int(RendererRecoveryTests.side)
                let center = side / 2
                return (0..<RendererRecoveryTests.surfaces.count).map { index in
                    let row = Int(plane.offset) + center * Int(plane.rowPitch)
                    let offset = row + (index * side + center) * 4
                    return (0..<4).map { unsafe bytes[offset + $0] }
                }
            }
        }

        @MainActor
        func makeBuffer(width: UInt32, height: UInt32) throws -> ScanoutBuffer {
            try requireValue(
                ScanoutBuffer.allocate(
                    gbm: gbm, drmFormat: DrmFourcc.argb8888, width: width, height: height,
                    modifiers: modifiers, usage: .renderableOnly,
                    device: renderer.core.gpu.device, keepDmaBufFdForKms: true),
                "could not allocate a buffer")
        }
    }

    /// How a copy ended, keeping only the pixels at its windows' centers:
    /// the rows of a copy keep the device that read them back.
    private enum CopyEnd {
        /// The BGRA pixel at the center of each window; nil when the rows
        /// could not be read.
        case copied(windows: [[UInt8]]?)
        case failed
    }

    /// The outcomes of each copy, by the name the request gave it.
    @MainActor private final class Copies {
        var outcomes: [UInt64: [CopyEnd]] = [:]
    }

    /// One output whose display takes every frame it is offered. A `copied`
    /// output belongs to a display on another device, as a virtual display
    /// does: each frame is copied into linear memory that display reads.
    private func makeLane(_ composing: Composing, copied: Bool = false) throws -> Lane {
        let resourceHost = SwiftResourceHost()
        let renderNode = try requireProvisionedDrmRenderNode()
        let renderer = try requireValue(
            CompositorRenderer.create(
                renderNode: renderNode, enableValidation: true,
                resourceHost: resourceHost, asyncRenderWakeSink: RendererTestWakeSink(),
                makeComposer: composing.maker),
            "no renderer")
        let gbm = try requireValue(GbmDeviceLifetime(drm: renderer.device), "no GBM device")
        let sampled = renderer.identity.sampledFormats.filter { $0.format == DrmFourcc.argb8888 }
            .map(\.modifier)
        let modifiers = renderer.core.gpu.renderTargetDmaBufFormats
            .filter { $0.format == DrmFourcc.argb8888 && sampled.contains($0.modifier) }
            .map(\.modifier)
        let frames = ScanoutRenderer(renderer: renderer)
        frames.join(
            ScanoutDevice(
                allocation: copied ? .copied(render: gbm) : .native(gbm),
                gemHandles: GemHandleTable(device: renderer.device), clientStorage: .supported),
            at: 0)
        var lane = Lane(
            renderer: renderer,
            frames: frames,
            scene: ScenePublisher(
                store: RetainedTreeStore(resourceHost: resourceHost), core: renderer.core,
                wake: RendererTestWakeSink()),
            gbm: gbm, modifiers: modifiers)
        renderer.presenter = lane.frames
        let width = 3 * Self.side
        let slots = try (0..<2).map { _ in
            let buffer = try lane.makeBuffer(width: width, height: Self.side)
            guard copied else { return SlotDrawing(ScanoutSlot(buffer: buffer, framebuffer: nil)) }
            let destination = try requireValue(
                ExportedDmaBufImage.allocate(
                    device: renderer.core.gpu.device, width: width, height: Self.side,
                    drmFormat: DrmFourcc.argb8888, modifiers: [drmFormatModLinear]),
                "could not allocate a linear buffer for the display")
            lane.destinations.append(destination.exported)
            return SlotDrawing(
                ScanoutSlot(buffer: buffer, framebuffer: nil, destination: destination.exported),
                copy: try requireValue(
                    DmaBufImageCopy(device: renderer.core.gpu.device), "no copy"),
                into: destination.image)
        }
        lane.drawings = slots
        lane.frames.attach(
            ScanoutSwapchain(
                outputID: Self.outputID, generation: Self.generation,
                planes: DisplayPlaneFacts(
                    formats: FormatSet(modifiers.map { (drmFormatXRGB8888, $0) }),
                    colorPipelines: nil, linkBitsPerComponent: 8),
                slots: slots, format: vulkanFormatForDrm(DrmFourcc.argb8888),
                queueFamily: renderer.core.gpu.device.graphicsQueueFamily,
                width: Int32(width), height: Int32(Self.side)),
            OutputAttachment(
                mode: .listed(
                    ConnectorMode(pixelWidth: width, pixelHeight: Self.side, refreshMhz: 60_000)),
                logicalX: 0, logicalY: 0, logicalWidth: Double(width),
                logicalHeight: Double(Self.side), fractionalScale: 1, adaptiveSync: nil,
                color: .sRGBDefault))
        var placed = Transaction(contextId: compositorContextId)
        for (index, surface) in Self.surfaces.enumerated() {
            let node = UInt64(index + 1)
            var layer = LayerCreated(
                nodeId: node, kind: .container,
                position: Point2D(x: Float(index) * Float(Self.side), y: 0),
                anchorPoint: Point2D(x: 0, y: 0),
                bounds: Bounds(w: Float(Self.side), h: Float(Self.side)))
            layer.initialContent = .external(ClientSurfaceID(raw: UInt32(surface)))
            placed.created.append(layer)
            placed.inserted.append(LayerInserted(nodeId: node, parentId: 0, index: UInt32(index)))
        }
        placed.created.append(
            LayerCreated(
                nodeId: Self.curve, kind: .container, position: Point2D(x: 0, y: 0),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 8, h: 8)))
        placed.inserted.append(
            LayerInserted(
                nodeId: Self.curve, parentId: 0, index: UInt32(Self.surfaces.count)))
        try lane.scene.store.ingest(placed).get()
        return lane
    }

    /// Show another curve in the first window's corner. Graphite paints it for
    /// the next frame, whatever composes that.
    private func paintCurve(_ step: Int, in lane: Lane) throws {
        var payload: [UInt8] = []
        let curve = try requireValue(
            PaintPayload.append(
                to: &payload, verbs: [.move, .cubic], points: [0, 7, 2, 0, 5, 8, 7, Float(step)]),
            "no curve")
        var update = LayerPropertyUpdate(nodeId: Self.curve)
        update.content = .paint(
            lane.scene.store.resourceHost.paintContents.register(
                [
                    PaintCommand(
                        kind: .path, x: 0, y: 0, w: 8, h: 8, strokeWidth: 1,
                        color: Color(1, 1, 1, 1), payloadOffset: curve.offset,
                        payloadLength: curve.length, stroke: true)
                ], payload: payload, width: 8, height: 8))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates = [update]
        try lane.scene.store.ingest(transaction).get()
    }

    /// Mark `surface`'s whole window changed, as its client's commit does.
    private func damage(_ surface: UInt64, in lane: Lane) throws {
        let index = try requireValue(Self.surfaces.firstIndex(of: surface), "no such window")
        var update = LayerPropertyUpdate(nodeId: UInt64(index + 1))
        update.content = .external(ClientSurfaceID(raw: UInt32(surface)))
        update.contentDamage = [RenderRect(x: 0, y: 0, w: Float(Self.side), h: Float(Self.side))]
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates = [update]
        try lane.scene.store.ingest(transaction).get()
    }

    /// Send `surface` SHM pixels of one `color`, as its client's commit does.
    private func upload(
        _ color: [UInt8], to surface: UInt64, content: UInt64, in lane: Lane
    ) throws {
        let side = Int(Self.side)
        let staging = try requireValue(
            lane.renderer.makeClientStaging(byteCount: side * side * 4),
            "the renderer stages no images")
        let mapped = unsafe mmap(
            nil, staging.byteCount, PROT_READ | PROT_WRITE, MAP_SHARED, staging.descriptor, 0)
        try requireTrue(unsafe mapped != MAP_FAILED, "could not map the staging")
        let bytes = unsafe UnsafeMutableRawBufferPointer(start: mapped, count: staging.byteCount)
        for index in 0..<staging.byteCount { unsafe bytes[index] = color[index % 4] }
        unsafe munmap(mapped, staging.byteCount)
        let upload = try requireValue(
            ClientUpload(
                staging: staging, width: side, height: side, stride: side * 4,
                format: .premultipliedBGRA, rows: nil, lease: nil, receipt: ClientUploadReceipt()),
            "could not describe the upload")
        lane.renderer.registerClientUpload(
            clientSurfaceID: surface, upload: upload, content: content)
        try damage(surface, in: lane)
    }

    /// Paint `buffer` blue as its client does and attach it to the held
    /// window. `retired` runs once nothing reads the attachment.
    private func attachHeld(
        _ buffer: ScanoutBuffer, in lane: Lane, retired: @escaping @Sendable () -> Void
    ) throws {
        let painted = try ExternalImageDmaBufTests().paint(
            buffer, width: Int32(Self.side), height: Int32(Self.side), color: Self.blue,
            core: lane.core)
        let refusals = ReleaseLog()
        lane.renderer.registerSurfaceDmabuf(
            ImportedClientBuffer(
                identity: buffer, client: 1, clientSurfaceID: Self.heldDmabuf,
                fd: buffer.keptDmaBufFd, width: Self.side, height: Self.side,
                drmFormat: buffer.drmFormat, modifier: buffer.modifier,
                planes: buffer.planes.map {
                    DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                },
                content: 1),
            attachment: ClientAttachment(refused: refusals.handler("refused"), retired: retired),
            acquireFence: painted.fence?.fileDescriptor)
        try requireTrue(refusals.released.isEmpty, "the client's buffer did not import")
        lane.renderer.waitForGpuIdle()
        withExtendedLifetime(painted) {}
        try damage(Self.heldDmabuf, in: lane)
    }

    /// Draw the scene as it is now and settle the frame as a display that
    /// takes it, once `beforeAnswer` ran. Returns what the frame came to.
    private func frame(
        in lane: Lane, beforeAnswer: () -> Void = {}
    ) throws -> ScanoutDrawing {
        let publication = try requireValue(lane.scene.publish(), "no room for the scene")
        let drawing = lane.frames.draw(
            ScanoutFrameRequest(
                outputID: Self.outputID, generation: Self.generation, requestID: 1, targetNs: 0,
                cursor: CursorComposition(image: nil), wantsPresent: true, candidate: nil),
            of: publication, colorAdjustment: .init())
        beforeAnswer()
        if let offer = drawing.offer { lane.frames.settle(offer, accepted: true) }
        lane.renderer.waitForGpuIdle()
        lane.renderer.pollGpuWork()
        return drawing
    }

    /// Copy the output's next frame as `id`: into `buffer`, which its client
    /// reads on a queue of its own, or into pixels.
    private func copy(
        _ id: UInt64, in lane: Lane, into copies: Copies, buffer: ScanoutBuffer? = nil
    ) throws {
        let destination = try buffer.map { try target($0, in: lane) }
        try requireTrue(
            lane.core.requestFrameCopy(
                id,
                FrameCopyRequest(
                    outputID: Self.outputID, width: Int32(3 * Self.side),
                    height: Int32(Self.side), destination: destination ?? .pixels),
                completion: receive(id, into: copies)),
            "the copy was refused")
    }

    /// Records how copy `id` ends.
    private func receive(_ id: UInt64, into copies: Copies) -> (FrameCopyOutcome) -> Void {
        { outcome in
            let end: CopyEnd =
                switch outcome {
                case .copied(let pixels): .copied(windows: Self.windows(in: pixels))
                case .failed: .failed
                }
            MainActor.assumeIsolated { copies.outcomes[id, default: []].append(end) }
        }
    }

    /// `buffer` as the destination of a client's copy.
    private func target(
        _ buffer: ScanoutBuffer, in lane: Lane
    ) throws -> FrameCopyDestination<VulkanFrameTarget> {
        try requireValue(
            lane.core.frameCopyTarget(
                fd: buffer.keptDmaBufFd, width: buffer.width, height: buffer.height,
                drmFormat: buffer.drmFormat, modifier: buffer.modifier,
                planes: buffer.planes.map {
                    DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                }, buffer: buffer, client: 1),
            "the client's buffer is no capture target")
    }

    /// Wait for copy `id` to end, and return how it ended.
    private func outcome(of id: UInt64, in copies: Copies, lane: Lane) throws -> CopyEnd {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while copies.outcomes[id] == nil, ContinuousClock.now < deadline {
            lane.core.pollWork()
            sched_yield()
        }
        let outcomes = try requireValue(copies.outcomes[id], "copy \(id) never ended")
        #expect(outcomes.count == 1, "copy \(id) ended \(outcomes.count) times")
        return outcomes[0]
    }

    /// The BGRA pixel at the center of each window in a copied frame, or nil
    /// when the copy failed.
    private static func windows(of end: CopyEnd) -> [[UInt8]]? {
        guard case .copied(let windows) = end else { return nil }
        return windows
    }

    /// The BGRA pixel at the center of each window in `pixels`.
    private static func windows(in pixels: FrameCopyPixels?) -> [[UInt8]]? {
        guard let bytes = pixels?.bytes() else { return nil }
        let width = Int(3 * side)
        let center = Int(side) / 2
        return (0..<surfaces.count).map { index in
            let offset = (center * width + index * Int(side) + center) * 4
            return Array(bytes[offset..<offset + 4])
        }
    }

    /// A failed Graphite context is replaced on a healthy device, three times
    /// over. Each frame it failed is not offered and its copy fails. Every
    /// frame afterward shows both idle windows as their clients last sent
    /// them, from the texture and the import the device kept, and the
    /// animated window's newest image. The device's client imports stay the
    /// same from one replacement to the next, and each copy and attachment
    /// ends once.
    @Test(arguments: Composing.allCases)
    func gpuDRM_windowsKeepTheirContentWhenTheContextIsReplaced(_ composing: Composing) throws {
        let lane = try makeLane(composing)
        let copies = Copies()
        let retirements = Lock(0)
        let held = try lane.makeBuffer(width: Self.side, height: Self.side)
        try attachHeld(held, in: lane) { retirements.withLock { $0 += 1 } }
        try upload(Self.red, to: Self.idleSHM, content: 1, in: lane)
        try upload(Self.green(0), to: Self.animated, content: 1, in: lane)
        try copy(1, in: lane, into: copies)
        #expect(try frame(in: lane).offer != nil)
        let first = try outcome(of: 1, in: copies, lane: lane)
        #expect(Self.windows(of: first) == [Self.red, Self.blueBGRA, Self.green(0)])
        let imports = lane.core.gpu.clientImports.imports
        let residency = lane.core.gpu.clientImportResidency
        #expect(residency.held == 1)

        // The animated window commits every frame and the others send
        // nothing. Each cycle's first frame fails.
        var image = 0
        for cycle in 0..<3 {
            let before = ObjectIdentifier(try requireValue(lane.core.frameDriver, "no renderer"))
            for round in 0..<3 {
                image += 1
                let id = UInt64(1 + image)
                try upload(Self.green(image), to: Self.animated, content: id, in: lane)
                try copy(id, in: lane, into: copies)
                if round == 0 {
                    try paintCurve(cycle, in: lane)
                    unsafe lane.core.gpu.graphiteContext.failNextInsertion(.addCommandsFailed)
                }
                let drawn = try frame(in: lane)
                let copied = try outcome(of: id, in: copies, lane: lane)
                guard round > 0 else {
                    #expect(drawn.offer == nil, "cycle \(cycle): the failed frame was offered")
                    guard case .failed = copied else {
                        Issue.record("cycle \(cycle): the failed frame's copy did not fail")
                        return
                    }
                    let after = ObjectIdentifier(
                        try requireValue(lane.core.frameDriver, "no renderer"))
                    #expect(after != before, "cycle \(cycle): the core kept its failed renderer")
                    continue
                }
                #expect(drawn.offer != nil)
                #expect(
                    Self.windows(of: copied) == [Self.red, Self.blueBGRA, Self.green(image)],
                    "cycle \(cycle): frame \(round) after the failure")
            }
            #expect(retirements.withLock { $0 } == 0, "the held attachment ended while shown")
            #expect(lane.core.gpu.clientImportResidency == residency, "cycle \(cycle)")
        }
        #expect(
            lane.core.gpu.clientImports.imports == imports, "the held buffer was imported again")

        // The client lets go of the held buffer: its attachment ends once.
        lane.renderer.releaseSurfaceTexture(clientSurfaceID: Self.heldDmabuf)
        try damage(Self.heldDmabuf, in: lane)
        _ = try frame(in: lane)
        #expect(retirements.withLock { $0 } == 1, "the held attachment ended once")
        #expect(lane.core.gpu.clientImportResidency.held == 0)
        let validation = try #require(lane.core.gpu.device.instance.validation)
        #expect(validation.errorCount == 0)
        withExtendedLifetime(held) {}
    }

    /// What goes wrong while a frame's copies are given to their clients.
    enum HandOverFailure: CaseIterable {
        /// The queue refuses the second one, and nothing else.
        case submission
        /// The second one costs the core its renderer.
        case context
        /// The device is lost before the first.
        case device
    }

    /// A shown frame gives its copies to the clients that read them. One that
    /// cannot be given fails, and so does every one that then has no renderer
    /// to give it, while one its client already has stays copied. The frame
    /// is on its display by then, so none of this takes it back, and the next
    /// frame shows and copies every window whatever was replaced.
    @Test(arguments: HandOverFailure.allCases)
    func gpuDRM_aCopyItsClientIsNotGivenFails(failure: HandOverFailure) throws {
        // A composer gives every copy in the frame's own submission.
        let lane = try makeLane(.graphite)
        let copies = Copies()
        let held = try lane.makeBuffer(width: Self.side, height: Self.side)
        try attachHeld(held, in: lane) {}
        try upload(Self.red, to: Self.idleSHM, content: 1, in: lane)
        try upload(Self.green(0), to: Self.animated, content: 1, in: lane)
        #expect(try frame(in: lane).offer != nil)
        let captured = try (0..<2).map { _ in
            try lane.makeBuffer(width: 3 * Self.side, height: Self.side)
        }
        let renderer = ObjectIdentifier(try requireValue(lane.core.frameDriver, "no renderer"))
        let validation = try #require(lane.core.gpu.device.instance.validation)

        try upload(Self.green(1), to: Self.animated, content: 2, in: lane)
        // The first is being read back by the time anything fails.
        try copy(1, in: lane, into: copies)
        try copy(2, in: lane, into: copies, buffer: captured[0])
        try copy(3, in: lane, into: copies, buffer: captured[1])
        try copy(4, in: lane, into: copies)
        let shown = lane.core.admission.shownFrame(outputID: Self.outputID)
        let drawn = try frame(in: lane) {
            let context = unsafe lane.core.gpu.graphiteContext
            switch failure {
            case .submission: unsafe context.failInsertion(.invalidRecording, 1)
            case .context: unsafe context.failInsertion(.addCommandsFailed, 1)
            case .device: unsafe context.loseDevice()
            }
        }
        #expect(drawn.offer != nil)
        #expect(lane.core.admission.shownFrame(outputID: Self.outputID) == shown + 1)
        let ends = try (UInt64(1)...4).map { id in
            guard case .copied = try outcome(of: id, in: copies, lane: lane) else { return false }
            return true
        }
        switch failure {
        case .submission: #expect(ends == [true, true, false, true])
        case .context: #expect(ends == [true, true, false, false])
        case .device: #expect(ends == [false, false, false, false])
        }
        let after = ObjectIdentifier(try requireValue(lane.core.frameDriver, "no renderer"))
        #expect((after == renderer) == (failure == .submission))
        #expect(!lane.core.isDeviceLost)

        try upload(Self.green(2), to: Self.animated, content: 3, in: lane)
        try copy(5, in: lane, into: copies, buffer: captured[1])
        try copy(6, in: lane, into: copies)
        #expect(try frame(in: lane).offer != nil)
        guard case .copied = try outcome(of: 5, in: copies, lane: lane) else {
            Issue.record("a client's buffer took no copy after the failure")
            return
        }
        #expect(
            Self.windows(of: try outcome(of: 6, in: copies, lane: lane))
                == [Self.red, Self.blueBGRA, Self.green(2)])
        #expect(validation.errorCount == 0)
        #expect(lane.core.gpu.device.instance.validation?.errorCount == 0)
        withExtendedLifetime((held, captured)) {}
    }

    /// A window copied on its own that its client cannot be given is refused,
    /// as one that could not be drawn is: nobody hears of it again.
    @Test(arguments: [false, true])
    func gpuDRM_aWindowCopyItsClientIsNotGivenIsRefused(replaces: Bool) throws {
        let lane = try makeLane(.graphite)
        let copies = Copies()
        try upload(Self.red, to: Self.idleSHM, content: 1, in: lane)
        #expect(try frame(in: lane).offer != nil)
        let captured = try lane.makeBuffer(width: Self.side, height: Self.side)
        func copyWindow(_ id: UInt64) throws -> Bool {
            let publication = try requireValue(lane.scene.publish(), "no room for the scene")
            return lane.core.copyLayers(
                id,
                LayerCopyRequest(
                    contextID: compositorContextId.raw, rootLayerID: 1, outputID: Self.outputID,
                    logicalX: 0, logicalY: 0, scale: 1, width: Int32(Self.side),
                    height: Int32(Self.side), destination: try target(captured, in: lane)),
                adopted: publication, completion: receive(id, into: copies))
        }
        // The first insertion draws the window.
        unsafe lane.core.gpu.graphiteContext.failInsertion(
            replaces ? .addCommandsFailed : .invalidRecording, 1)
        #expect(try !copyWindow(1))
        // Whatever took the renderer's place draws the window's next copy.
        #expect(try frame(in: lane).offer != nil)
        #expect(try copyWindow(2))
        guard case .copied = try outcome(of: 2, in: copies, lane: lane) else {
            Issue.record("the window was not copied after the failure")
            return
        }
        #expect(copies.outcomes[1] == nil)
        #expect(lane.core.gpu.device.instance.validation?.errorCount == 0)
        withExtendedLifetime(captured) {}
    }

    /// A device lost at a submission is replaced, three times over. Each
    /// frame it lost is not offered and its copy fails. Every frame afterward
    /// shows both idle windows as their clients last sent them, from the
    /// buffer the client still holds and the image its last upload staged on
    /// the lost device, and the animated window's newest image. No client
    /// commits again, each replacement imports the held buffer once, its
    /// attachment ends only when its client lets go, and validation reports
    /// nothing on any device. A display on another device reads each of
    /// those frames from the same buffers it read before the loss. No lost
    /// device outlives its replacement's frames, but the one that painted
    /// the fixture's held buffer.
    @Test(arguments: Composing.allCases, [false, true])
    func gpuDRM_windowsKeepTheirContentWhenTheDeviceIsReplaced(
        _ composing: Composing, copied: Bool
    ) throws {
        let retirements = Lock(0)
        let held: ScanoutBuffer
        var validationErrors: [() -> Int] = []
        do {
            let lane = try makeLane(composing, copied: copied)
            /// Whether a slot the display device reads shows `windows`.
            func displayed(_ windows: [[UInt8]]) throws -> Bool {
                try !copied || lane.shown().contains(windows)
            }
            let copies = Copies()
            var stops = 0
            lane.renderer.onDeviceLost = { stops += 1 }
            held = try lane.makeBuffer(width: Self.side, height: Self.side)
            try attachHeld(held, in: lane) { retirements.withLock { $0 += 1 } }
            try upload(Self.red, to: Self.idleSHM, content: 1, in: lane)
            try upload(Self.green(0), to: Self.animated, content: 1, in: lane)
            try copy(1, in: lane, into: copies)
            #expect(try frame(in: lane).offer != nil)
            let first = try outcome(of: 1, in: copies, lane: lane)
            #expect(Self.windows(of: first) == [Self.red, Self.blueBGRA, Self.green(0)])
            #expect(try displayed([Self.red, Self.blueBGRA, Self.green(0)]))
            let residency = lane.core.gpu.clientImportResidency
            #expect(residency.held == 1)

            // The animated window commits every frame and the others send
            // nothing. Before any loss, each frame reaches the display.
            var image = 0
            for _ in 0..<3 {
                image += 1
                try upload(
                    Self.green(image), to: Self.animated, content: UInt64(1 + image), in: lane)
                #expect(try frame(in: lane).offer != nil)
                let shown = try lane.shown()
                #expect(
                    !copied || shown.contains([Self.red, Self.blueBGRA, Self.green(image)]),
                    "before any loss, image \(image): the slots showed \(shown)")
            }
            // Each cycle's first frame loses the device.
            for cycle in 0..<3 {
                let lost = ObjectIdentifier(lane.core.gpu)
                weak let lostGPU = lane.core.gpu
                weak let lostDevice = lane.core.gpu.device
                let validation = try #require(lane.core.gpu.device.instance.validation)
                validationErrors.append { validation.errorCount }
                var history = [try lane.shown()]
                for round in 0..<3 {
                    image += 1
                    let id = UInt64(1 + image)
                    try upload(Self.green(image), to: Self.animated, content: id, in: lane)
                    try copy(id, in: lane, into: copies)
                    if round == 0 { unsafe lane.core.gpu.graphiteContext.loseDevice() }
                    let drawn = try frame(in: lane)
                    let frameCopy = try outcome(of: id, in: copies, lane: lane)
                    guard round > 0 else {
                        #expect(drawn.offer == nil, "cycle \(cycle): the lost frame was offered")
                        guard case .failed = frameCopy else {
                            Issue.record("cycle \(cycle): the lost frame's copy did not fail")
                            return
                        }
                        #expect(!lane.core.isDeviceLost, "cycle \(cycle): no device replaced it")
                        #expect(
                            ObjectIdentifier(lane.core.gpu) != lost,
                            "cycle \(cycle): the core kept the lost device")
                        history.append(try lane.shown())
                        continue
                    }
                    #expect(drawn.offer != nil)
                    let expected = [Self.red, Self.blueBGRA, Self.green(image)]
                    #expect(
                        Self.windows(of: frameCopy) == expected,
                        "cycle \(cycle): frame \(round) after the loss")
                    let shown = try lane.shown()
                    history.append(shown)
                    #expect(
                        !copied || shown.contains(expected),
                        """
                        cycle \(cycle): the display did not get frame \(round) after the loss: \
                        its slots showed \(history)
                        """)
                }
                // Nothing keeps a lost device once its replacement drew: the
                // memory the windows were staged in and the display reads
                // stays, imported anew. The first device also painted the
                // held buffer, standing in for its client's own device, so
                // the fixture keeps that one.
                #expect(lostGPU == nil, "cycle \(cycle): the lost render GPU was kept")
                #expect(
                    cycle == 0 || lostDevice == nil,
                    "cycle \(cycle): the lost device was kept")
                #expect(retirements.withLock { $0 } == 0, "the held attachment ended while shown")
                #expect(lane.core.gpu.clientImportResidency == residency, "cycle \(cycle)")
                #expect(
                    lane.core.gpu.clientImports.imports == 1,
                    "cycle \(cycle): the replacement imported the held buffer more than once")
            }
            #expect(stops == 0, "a replaced device was reported lost")

            // The client lets go of the held buffer: its attachment ends once.
            lane.renderer.releaseSurfaceTexture(clientSurfaceID: Self.heldDmabuf)
            try damage(Self.heldDmabuf, in: lane)
            _ = try frame(in: lane)
            #expect(retirements.withLock { $0 } == 1, "the held attachment ended once")
            #expect(lane.core.gpu.clientImportResidency.held == 0)
            let validation = try #require(lane.core.gpu.device.instance.validation)
            validationErrors.append { validation.errorCount }
        }
        withExtendedLifetime(held) {}
        #expect(retirements.withLock { $0 } == 1)
        #expect(validationErrors.map { $0() } == [0, 0, 0, 0])
    }

    /// A device lost more often than the renderer replaces it within a
    /// minute stays lost: the frame is not offered, its copy fails, the
    /// renderer reports the loss once and admits nothing afterward. The held
    /// buffer stays with the lost device until the renderer is torn down,
    /// and its attachment then ends once.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aDeviceLostTooOftenStopsTheRenderer(_ composing: Composing) throws {
        let retirements = Lock(0)
        let held: ScanoutBuffer
        do {
            let lane = try makeLane(composing)
            let copies = Copies()
            var stops = 0
            lane.renderer.onDeviceLost = { stops += 1 }
            held = try lane.makeBuffer(width: Self.side, height: Self.side)
            try attachHeld(held, in: lane) { retirements.withLock { $0 += 1 } }
            try upload(Self.red, to: Self.idleSHM, content: 1, in: lane)
            try upload(Self.green(0), to: Self.animated, content: 1, in: lane)
            try copy(1, in: lane, into: copies)
            #expect(try frame(in: lane).offer != nil)
            #expect(Self.windows(of: try outcome(of: 1, in: copies, lane: lane)) != nil)

            let losses = CompositorRenderer.maximumReplacements + 1
            for loss in 1...losses {
                let id = UInt64(1 + loss)
                try upload(Self.green(loss), to: Self.animated, content: id, in: lane)
                try copy(id, in: lane, into: copies)
                unsafe lane.core.gpu.graphiteContext.loseDevice()
                #expect(try frame(in: lane).offer == nil, "loss \(loss): a frame was offered")
                guard case .failed = try outcome(of: id, in: copies, lane: lane) else {
                    Issue.record("loss \(loss): the lost frame's copy did not fail")
                    return
                }
                #expect(lane.core.isDeviceLost == (loss == losses), "loss \(loss)")
            }
            #expect(stops == 1)

            // Nothing is admitted afterward, and the loss is not reported again.
            try upload(Self.green(0), to: Self.animated, content: 99, in: lane)
            #expect(try frame(in: lane).outcome == .failed(.unavailable))
            #expect(
                !lane.core.requestFrameCopy(
                    99,
                    FrameCopyRequest(
                        outputID: Self.outputID, width: Int32(3 * Self.side),
                        height: Int32(Self.side), destination: .pixels),
                    completion: { _ in Issue.record("a refused copy ended") }))
            #expect(stops == 1)
            #expect(retirements.withLock { $0 } == 0, "a buffer the lost device held was released")
            let validation = try #require(lane.core.gpu.device.instance.validation)
            #expect(validation.errorCount == 0)
        }
        #expect(retirements.withLock { $0 } == 1, "the held attachment ended once at teardown")
        withExtendedLifetime(held) {}
    }
}
