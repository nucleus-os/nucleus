import CompositorDisplayPlanning
internal import DmaBufLayout
import Drm
import FramePlanning
import NucleusGraphics
internal import NucleusRendering
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

// The drawing half of DRM presentation against a display the test plays: it
// takes each offer, answers it, and keeps what it accepted as a plane does.
// No framebuffer is made, so this needs no display device, and it reaches the
// client buffers that a virtual display never scans out.
@MainActor
@Suite(.serialized) struct ScanoutRendererTests {
    private static let outputID: UInt64 = 1
    /// The output's binding.
    private static let generation: UInt64 = 7
    private static let surfaceID: UInt64 = 42
    private static let side: UInt32 = 64

    private struct Lane {
        let renderer: CompositorRenderer
        let frames: ScanoutRenderer
        let scene: ScenePublisher<VulkanRenderGPU>
        let gbm: GbmDeviceLifetime
        /// The layouts the buffers here are allocated in.
        let modifiers: [UInt64]

        @MainActor
        func makeBuffer() throws -> ScanoutBuffer {
            try requireValue(
                ScanoutBuffer.allocate(
                    gbm: gbm, drmFormat: DrmFourcc.argb8888, width: side, height: side,
                    modifiers: modifiers, usage: .renderableOnly,
                    device: renderer.core.gpu.device, keepDmaBufFdForKms: true),
                "could not allocate a buffer")
        }

        /// Draw the scene as it is now.
        @MainActor
        func draw(
            _ candidate: ScanoutCandidate?, cursor: OutputCursor? = nil
        ) throws -> ScanoutDrawing {
            frames.draw(
                Self.request(candidate, cursor: cursor),
                of: try requireValue(scene.publish(), "no room for the scene"),
                colorAdjustment: .init())
        }

        /// Draw it again after the display refused the client's buffer.
        @MainActor
        func compose(_ candidate: ScanoutCandidate?) throws -> ScanoutDrawing {
            frames.compose(
                Self.request(candidate),
                of: try requireValue(scene.publish(), "no room for the scene"))
        }

        @MainActor
        private static func request(
            _ candidate: ScanoutCandidate?, cursor: OutputCursor? = nil
        ) -> ScanoutFrameRequest {
            ScanoutFrameRequest(
                outputID: outputID, generation: generation, requestID: 1,
                cursor: CursorComposition(image: cursor), wantsPresent: true,
                candidate: candidate)
        }

        /// Copy the output's next frame as `id`.
        @MainActor
        func copy(
            _ id: UInt64, completion: @escaping @MainActor (FrameCopyOutcome) -> Void
        ) throws {
            try requireTrue(
                renderer.core.requestFrameCopy(
                    id,
                    FrameCopyRequest(
                        outputID: outputID, width: Int32(side), height: Int32(side),
                        destination: .pixels),
                    completion: { outcome in MainActor.assumeIsolated { completion(outcome) } }),
                "the copy was refused")
        }
    }

    /// One output with two buffers, whose primary plane scans out opaque
    /// buffers in every layout the renderer draws into.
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
        let slots = try (0..<2).map { _ in
            SlotDrawing(ScanoutSlot(buffer: try lane.makeBuffer(), framebuffer: nil))
        }
        lane.frames.attach(
            ScanoutSwapchain(
                outputID: Self.outputID, generation: Self.generation,
                planes: DisplayPlaneFacts(
                    formats: FormatSet(modifiers.map { (drmFormatXRGB8888, $0) }),
                    colorPipelines: nil, linkBitsPerComponent: 8),
                slots: slots, format: vulkanFormatForDrm(DrmFourcc.argb8888),
                queueFamily: renderer.core.gpu.device.graphicsQueueFamily,
                width: Int32(Self.side), height: Int32(Self.side)),
            OutputAttachment(
                mode: .listed(
                    ConnectorMode(
                        pixelWidth: Self.side, pixelHeight: Self.side, refreshMhz: 60_000)),
                logicalX: 0, logicalY: 0, logicalWidth: Double(Self.side),
                logicalHeight: Double(Self.side), fractionalScale: 1, adaptiveSync: nil,
                color: .sRGBDefault))
        return lane
    }

    /// Show a client's green buffer over the whole output, and return the
    /// candidate it makes. `retired` runs once nothing reads it. Without
    /// `fenced`, the client synchronizes implicitly.
    private func showClient(
        in lane: Lane, fenced: Bool = true, retired: @escaping @Sendable () -> Void
    ) throws -> ScanoutCandidate {
        let side = Self.side
        let buffer = try lane.makeBuffer()
        let painted = try ExternalImageDmaBufTests().paint(
            buffer, width: Int32(side), height: Int32(side),
            color: nucleus.skia.Color(r: 0, g: 1, b: 0, a: 1), core: lane.renderer.core)
        if !fenced { lane.renderer.waitForGpuIdle() }
        try requireTrue(
            lane.renderer.registerSurfaceDmabuf(
                ImportedClientBuffer(
                    identity: buffer, client: 1, clientSurfaceID: Self.surfaceID,
                    fd: buffer.keptDmaBufFd,
                    width: side, height: side, drmFormat: buffer.drmFormat,
                    modifier: buffer.modifier,
                    planes: buffer.planes.map {
                        DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                    },
                    content: 5),
                attachment: ClientAttachment(retired: retired),
                acquireFence: fenced ? painted.fence?.fileDescriptor : nil),
            "the client's buffer did not import")
        lane.renderer.waitForGpuIdle()
        withExtendedLifetime(painted) {}

        var layer = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: Float(side), h: Float(side)))
        layer.initialContent = .external(ClientSurfaceID(raw: UInt32(Self.surfaceID)))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [layer]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        try lane.scene.store.ingest(transaction).get()

        return ScanoutCandidate(
            inputs: OutputScanoutFacts(),
            candidate: FullscreenCandidate(
                outputLogicalX: 0, outputLogicalY: 0, outputLogicalWidth: Double(side),
                outputLogicalHeight: Double(side), outputWidth: side, outputHeight: side,
                layoutX: 0, layoutY: 0, layoutWidth: side, layoutHeight: side,
                animatedX: 0, animatedY: 0),
            surface: ScanoutSurfaceInfo(
                declaredOpaque: true, currentWidth: side, currentHeight: side,
                dmabuf: ScanoutDmabufInfo(
                    format: buffer.drmFormat, modifier: buffer.modifier, width: side,
                    height: side)),
            rootClientSurfaceID: Self.surfaceID)
    }

    private static func flip(
        _ offer: ScanoutOffer, generation: UInt64 = generation
    ) -> ScanoutFlip {
        ScanoutFlip(
            outputID: offer.outputID, outputGeneration: generation, submissionID: 1,
            frameSerial: offer.composedSerial, time: .init(timestampNs: 1, sequence: 1),
            variableRefresh: false, acceptedNs: 1, renderCompleteNs: nil)
    }

    /// The device imports a buffer once while it lives: its probe's import
    /// serves its first attachment, a later attachment takes the import back
    /// once the earlier one retires, every attachment shares one framebuffer,
    /// and the client's release closes them.
    @Test func gpuDRM_aBufferImportsOnceWhileItLives() throws {
        let lane = try makeLane()
        let renderer = lane.renderer
        let probed = try lane.makeBuffer()
        let unprobed = try lane.makeBuffer()
        func planes(_ buffer: ScanoutBuffer) -> [DmaBufPlane] {
            buffer.planes.map {
                DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
            }
        }
        func attach(_ buffer: ScanoutBuffer) throws {
            // Drawn with a fence, so a display may also scan it out.
            let painted = try ExternalImageDmaBufTests().paint(
                buffer, width: Int32(Self.side), height: Int32(Self.side),
                color: nucleus.skia.Color(r: 0, g: 1, b: 0, a: 1), core: renderer.core)
            try requireTrue(
                renderer.registerSurfaceDmabuf(
                    ImportedClientBuffer(
                        identity: buffer, client: 1, clientSurfaceID: Self.surfaceID,
                        fd: buffer.keptDmaBufFd, width: Self.side, height: Self.side,
                        drmFormat: buffer.drmFormat, modifier: buffer.modifier,
                        planes: planes(buffer), content: 1),
                    attachment: ClientAttachment(retired: {}),
                    acquireFence: painted.fence?.fileDescriptor),
                "the buffer did not import")
            renderer.waitForGpuIdle()
            withExtendedLifetime(painted) {}
        }
        func retire() {
            renderer.waitForGpuIdle()
            renderer.pollGpuWork()
        }
        let start = renderer.clientImports
        try requireTrue(
            renderer.canImportSurfaceDmabuf(
                fd: probed.keptDmaBufFd, width: Self.side, height: Self.side,
                drmFormat: probed.drmFormat, modifier: probed.modifier, planes: planes(probed),
                identity: probed, client: 1),
            "the probe failed")
        try attach(probed)
        let framebuffer = try #require(lane.frames.keptFramebuffer(probed))
        try attach(unprobed)
        retire()
        try attach(probed)
        retire()
        #expect(
            lane.frames.keptFramebuffer(probed) === framebuffer,
            "every attachment scans out through the buffer's one framebuffer")

        let counts = renderer.clientImports
        #expect(counts.probes - start.probes == 1)
        #expect(counts.imports - start.imports == 1, "only the unprobed buffer imports")
        #expect(counts.reuses - start.reuses == 2)
        #expect(counts.wraps - start.wraps == 3)
        #expect(counts.evictions == start.evictions)
        #expect(renderer.core.gpu.clientImportResidency.idle == 1)
        renderer.releaseClientImports(of: unprobed)
        let residency = renderer.core.gpu.clientImportResidency
        #expect(residency.idle == 0 && residency.held == 1)
        #expect(lane.frames.keptFramebuffer(unprobed) == nil)
        #expect(lane.frames.keptFramebuffer(probed) === framebuffer)
        let validation = try #require(renderer.core.gpu.device.instance.validation)
        #expect(validation.errorCount == 0)
        withExtendedLifetime((probed, unprobed)) {}
    }

    /// A buffer its client synchronizes implicitly gives a display no fence
    /// to wait for, so the renderer composes it, reading it after the GPU
    /// work its client queued.
    @Test func gpuDRM_anImplicitlySynchronizedBufferIsComposed() throws {
        let lane = try makeLane()
        let candidate = try showClient(in: lane, fenced: false, retired: {})
        let drawing = try lane.draw(candidate)
        #expect(drawing.scanoutReason == "framebuffer-unavailable")
        let composed = try requireValue(drawing.offer, "no composed frame")
        #expect(!composed.isClientBuffer)
        #expect(composed.contributions.map(\.path) == [.sampled])
        lane.frames.settle(composed, accepted: true)
    }

    /// A display that refuses a client's buffer gets the same frame composed,
    /// and one that takes it keeps the buffer until it lets go.
    @Test func gpuDRM_aRefusedClientBufferIsComposedInstead() throws {
        let lane = try makeLane()
        let frames = lane.frames
        let log = ReleaseLog()
        let candidate = try showClient(in: lane, retired: log.handler("client"))

        do {
            let direct = try lane.draw(candidate)
            #expect(direct.outcome == .offered)
            #expect(direct.scanoutReason == "direct")
            #expect(direct.telemetry == nil)
            let refused = try requireValue(direct.offer, "no client buffer offered")
            #expect(refused.isClientBuffer && refused.composedSerial == nil)
            // The output draws nothing else until its display answers.
            #expect(try lane.draw(candidate).outcome == .blocked)
            frames.settle(refused, accepted: false)
        }

        let drawing = try lane.compose(candidate)
        let composed = try requireValue(drawing.offer, "no composed frame")
        #expect(!composed.isClientBuffer, "the refused buffer was offered again")
        #expect(drawing.telemetry?.frameSerial == composed.composedSerial)
        #expect(composed.contributions.map(\.content) == [5])
        #expect(composed.contributions.map(\.path) == [.sampled])
        frames.settle(composed, accepted: true)
        // A flip of other buffers says nothing about this frame, and its own
        // does so once.
        #expect(frames.noteFlipped(Self.flip(composed, generation: 6)) == nil)
        #expect(frames.noteFlipped(Self.flip(composed)) != nil)
        #expect(frames.noteFlipped(Self.flip(composed)) == nil)

        // The next frame may go to the plane again.
        var onScreen = try lane.draw(candidate).offer
        frames.settle(
            try requireValue(onScreen, "no client buffer offered"), accepted: true)
        #expect(onScreen?.contributions.map(\.path) == [.direct])
        #expect(onScreen?.contributions.map(\.content) == [5])

        // The client goes away while its buffer is on the screen, where it
        // stays until the frame that replaces it flips.
        lane.renderer.releaseSurfaceTexture(clientSurfaceID: Self.surfaceID)
        let replacement = try lane.draw(nil)
        frames.settle(
            try requireValue(replacement.offer, "no frame without the client"), accepted: true)
        lane.renderer.waitForGpuIdle()
        lane.renderer.pollGpuWork()
        #expect(log.released.isEmpty)
        withExtendedLifetime(onScreen) {}
        onScreen = nil
        #expect(log.released == ["client"])
    }

    /// A copy waits through a client's buffer that the display refuses and is
    /// taken by the frame composed instead, or by the buffer it accepts.
    @Test func gpuDRM_aCopyHoldsTheFrameItsDisplayTook() throws {
        let lane = try makeLane()
        let candidate = try showClient(in: lane) {}
        var finished: [UInt64] = []
        func copy(_ id: UInt64) throws {
            try lane.copy(id) { outcome in
                guard case .copied(let pixels?) = outcome, let bytes = pixels.bytes() else {
                    Issue.record("copy \(id) failed")
                    return
                }
                #expect(Array(bytes.prefix(3)) == [0, 255, 0])
                finished.append(id)
            }
        }
        func wait(for ids: [UInt64]) {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while finished != ids, ContinuousClock.now < deadline {
                lane.renderer.core.pollCaptureWork()
                sched_yield()
            }
            #expect(finished == ids)
        }

        try copy(1)
        let direct = try lane.draw(candidate)
        #expect(direct.copies?.ids == [1])
        lane.frames.settle(
            try requireValue(direct.offer, "no client buffer offered"), accepted: false)
        lane.renderer.waitForGpuIdle()
        lane.renderer.core.pollCaptureWork()
        #expect(finished.isEmpty)

        let composed = try lane.compose(candidate)
        #expect(composed.copies?.ids == [1])
        #expect(composed.copies?.frame == 1)
        lane.frames.settle(try requireValue(composed.offer, "no composed frame"), accepted: true)
        wait(for: [1])

        try copy(2)
        let shown = try lane.draw(candidate)
        #expect(shown.copies?.ids == [2])
        #expect(shown.copies?.frame == 2)
        // What a client's buffer changed is not known.
        #expect(shown.copies?.damage == nil)
        lane.frames.settle(
            try requireValue(shown.offer, "no client buffer offered"), accepted: true)
        wait(for: [1, 2])
    }

    /// A pointer no plane shows must be in the frame, so the client's buffer
    /// cannot go to the screen by itself.
    @Test func gpuDRM_aComposedCursorKeepsTheClientOffThePlane() throws {
        let lane = try makeLane()
        let candidate = try showClient(in: lane) {}
        let cursor = OutputCursor(
            pixels: Array(repeating: 255, count: 8 * 8 * 4), width: 8, height: 8, x: 4, y: 4,
            generation: 1)
        let pointed = try lane.draw(candidate, cursor: cursor)
        #expect(pointed.scanoutReason == "software-cursor")
        let composed = try requireValue(pointed.offer, "no frame with the pointer")
        #expect(!composed.isClientBuffer)
        lane.frames.settle(composed, accepted: true)

        // Without it, the buffer goes by itself.
        #expect(try lane.draw(candidate).offer?.isClientBuffer == true)
    }
}
