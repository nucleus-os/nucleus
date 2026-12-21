import CompositorDisplayPlanning
internal import DmaBufLayout
import Drm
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

// Display composition Phase 3 keeps windows on screen when the renderer fails.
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
        var core: RenderCore<VulkanRenderGPU> { renderer.core }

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

    /// The outcomes of each copy, by the name the request gave it.
    @MainActor private final class Copies {
        var outcomes: [UInt64: [FrameCopyOutcome]] = [:]
    }

    /// One output whose display takes every frame it is offered.
    private func makeLane() throws -> Lane {
        let resourceHost = SwiftResourceHost()
        let renderNode = try requireProvisionedDrmRenderNode()
        let renderer = try requireValue(
            CompositorRenderer.create(
                renderNode: renderNode, enableValidation: true,
                resourceHost: resourceHost, asyncRenderWakeSink: RendererTestWakeSink()),
            "no renderer")
        let gbm = try requireValue(GbmDeviceLifetime(drm: renderer.device), "no GBM device")
        let sampled = renderer.identity.sampledFormats.filter { $0.format == DrmFourcc.argb8888 }
            .map(\.modifier)
        let modifiers = renderer.core.gpu.renderTargetDmaBufFormats
            .filter { $0.format == DrmFourcc.argb8888 && sampled.contains($0.modifier) }
            .map(\.modifier)
        let lane = Lane(
            renderer: renderer,
            frames: ScanoutRenderer(
                renderer: renderer, allocation: .native(gbm),
                gemHandles: GemHandleTable(device: renderer.device), clientStorage: .supported),
            scene: ScenePublisher(
                store: RetainedTreeStore(resourceHost: resourceHost), core: renderer.core,
                wake: RendererTestWakeSink()),
            gbm: gbm, modifiers: modifiers)
        renderer.presenter = lane.frames
        let width = 3 * Self.side
        let slots = try (0..<2).map { _ in
            SlotDrawing(
                ScanoutSlot(
                    buffer: try lane.makeBuffer(width: width, height: Self.side), framebuffer: nil))
        }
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
        try lane.scene.store.ingest(placed).get()
        return lane
    }

    /// Mark `surface`'s whole window changed, as its client's commit does.
    private func damage(_ surface: UInt64, in lane: Lane) throws {
        let index = try requireValue(Self.surfaces.firstIndex(of: surface), "no such window")
        var update = LayerPropertyUpdate(nodeId: UInt64(index + 1))
        update.content = .external(ClientSurfaceID(raw: UInt32(surface)))
        update.contentDamage = RenderRect(x: 0, y: 0, w: Float(Self.side), h: Float(Self.side))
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
        try requireTrue(
            lane.renderer.registerSurfaceDmabuf(
                ImportedClientBuffer(
                    identity: buffer, client: 1, clientSurfaceID: Self.heldDmabuf,
                    fd: buffer.keptDmaBufFd, width: Self.side, height: Self.side,
                    drmFormat: buffer.drmFormat, modifier: buffer.modifier,
                    planes: buffer.planes.map {
                        DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                    },
                    content: 1),
                attachment: ClientAttachment(retired: retired),
                acquireFence: painted.fence?.fileDescriptor),
            "the client's buffer did not import")
        lane.renderer.waitForGpuIdle()
        withExtendedLifetime(painted) {}
        try damage(Self.heldDmabuf, in: lane)
    }

    /// Draw the scene as it is now and settle the frame as a display that
    /// takes it. Returns what the frame came to.
    private func frame(in lane: Lane) throws -> ScanoutDrawing {
        let publication = try requireValue(lane.scene.publish(), "no room for the scene")
        let drawing = lane.frames.draw(
            ScanoutFrameRequest(
                outputID: Self.outputID, generation: Self.generation, requestID: 1,
                cursor: CursorComposition(image: nil), wantsPresent: true, candidate: nil),
            of: publication, colorAdjustment: .init())
        if let offer = drawing.offer { lane.frames.settle(offer, accepted: true) }
        lane.renderer.waitForGpuIdle()
        lane.renderer.pollGpuWork()
        return drawing
    }

    /// Copy the output's next frame as `id`.
    private func copy(_ id: UInt64, in lane: Lane, into copies: Copies) throws {
        try requireTrue(
            lane.core.requestFrameCopy(
                id,
                FrameCopyRequest(
                    outputID: Self.outputID, width: Int32(3 * Self.side),
                    height: Int32(Self.side), destination: .pixels),
                completion: { outcome in
                    MainActor.assumeIsolated { copies.outcomes[id, default: []].append(outcome) }
                }),
            "the copy was refused")
    }

    /// Wait for copy `id` to end, and return how it ended.
    private func outcome(of id: UInt64, in copies: Copies, lane: Lane) throws -> FrameCopyOutcome {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while copies.outcomes[id] == nil, ContinuousClock.now < deadline {
            lane.core.pollCaptureWork()
            sched_yield()
        }
        let outcomes = try requireValue(copies.outcomes[id], "copy \(id) never ended")
        #expect(outcomes.count == 1, "copy \(id) ended \(outcomes.count) times")
        return outcomes[0]
    }

    /// The BGRA pixel at the center of each window in a copied frame, or nil
    /// when the copy failed.
    private static func windows(of outcome: FrameCopyOutcome) -> [[UInt8]]? {
        guard case .copied(let pixels?) = outcome, let bytes = pixels.bytes() else { return nil }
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
    @Test func gpuDRM_windowsKeepTheirContentWhenTheContextIsReplaced() throws {
        let lane = try makeLane()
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

    /// A device lost at a submission stops the renderer once: the frame is
    /// not offered, its copy fails, the core reports the loss once and admits
    /// nothing afterward. The held buffer stays with the lost device until
    /// the renderer is torn down, and its attachment then ends once.
    @Test func gpuDRM_aLostDeviceStopsTheRendererOnce() throws {
        let retirements = Lock(0)
        let held: ScanoutBuffer
        do {
            let lane = try makeLane()
            let copies = Copies()
            var losses = 0
            let report = lane.core.onDeviceLost
            lane.core.onDeviceLost = {
                losses += 1
                report?()
            }
            held = try lane.makeBuffer(width: Self.side, height: Self.side)
            try attachHeld(held, in: lane) { retirements.withLock { $0 += 1 } }
            try upload(Self.red, to: Self.idleSHM, content: 1, in: lane)
            try upload(Self.green(0), to: Self.animated, content: 1, in: lane)
            try copy(1, in: lane, into: copies)
            #expect(try frame(in: lane).offer != nil)
            #expect(Self.windows(of: try outcome(of: 1, in: copies, lane: lane)) != nil)

            try upload(Self.green(1), to: Self.animated, content: 2, in: lane)
            try copy(2, in: lane, into: copies)
            unsafe lane.core.gpu.graphiteContext.loseDevice()
            let lost = try frame(in: lane)
            #expect(lost.offer == nil, "a frame on the lost device was offered")
            guard case .failed = try outcome(of: 2, in: copies, lane: lane) else {
                Issue.record("the lost frame's copy did not fail")
                return
            }
            #expect(lane.core.isDeviceLost)
            #expect(losses == 1)

            // Nothing is admitted afterward, and the loss is not reported again.
            try upload(Self.green(2), to: Self.animated, content: 3, in: lane)
            #expect(try frame(in: lane).outcome == .failed(.unavailable))
            #expect(
                !lane.core.requestFrameCopy(
                    3,
                    FrameCopyRequest(
                        outputID: Self.outputID, width: Int32(3 * Self.side),
                        height: Int32(Self.side), destination: .pixels),
                    completion: { _ in Issue.record("a refused copy ended") }))
            #expect(losses == 1)
            #expect(retirements.withLock { $0 } == 0, "a buffer the lost device held was released")
            let validation = try #require(lane.core.gpu.device.instance.validation)
            #expect(validation.errorCount == 0)
        }
        #expect(retirements.withLock { $0 } == 1, "the held attachment ended once at teardown")
        withExtendedLifetime(held) {}
    }
}
