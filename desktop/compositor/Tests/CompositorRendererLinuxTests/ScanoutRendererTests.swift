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
            _ candidate: ScanoutCandidate?, cursor: OutputCursor? = nil, composing: Bool = false
        ) throws -> ScanoutDrawing {
            frames.draw(
                ScanoutFrameRequest(
                    outputID: outputID, cursor: CursorComposition(image: cursor),
                    wantsPresent: true, candidate: candidate),
                adopted: try requireValue(scene.publish(), "no room for the scene"),
                composing: composing)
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
        let sampled = renderer.dmabufSupportedFormats().filter { $0.format == DrmFourcc.argb8888 }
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
            ScanoutSlot(buffer: try lane.makeBuffer(), framebuffer: nil)
        }
        lane.frames.attach(
            ScanoutSwapchain(
                outputID: Self.outputID, generation: 7,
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
    /// candidate it makes. `retired` runs once nothing reads it.
    private func showClient(
        in lane: Lane, retired: @escaping @MainActor () -> Void
    ) throws -> ScanoutCandidate {
        let side = Self.side
        let buffer = try lane.makeBuffer()
        let painted = try ExternalImageDmaBufTests().paint(
            buffer, width: Int32(side), height: Int32(side),
            color: nucleus.skia.Color(r: 0, g: 1, b: 0, a: 1), core: lane.renderer.core)
        try requireTrue(
            lane.renderer.registerSurfaceDmabuf(
                ImportedClientBuffer(
                    identity: buffer, clientSurfaceID: Self.surfaceID, fd: buffer.keptDmaBufFd,
                    width: side, height: side, drmFormat: buffer.drmFormat,
                    modifier: buffer.modifier,
                    planes: buffer.planes.map {
                        DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                    },
                    content: 5),
                attachment: ClientAttachment(retired: retired), acquireFence: painted.syncFd),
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

    private static func flip(_ offer: ScanoutOffer) -> ScanoutFlip {
        ScanoutFlip(
            outputID: offer.outputID, outputGeneration: 7, submissionID: 1,
            frameSerial: offer.composedSerial, time: .init(timestampNs: 1, sequence: 1),
            variableRefresh: false)
    }

    /// A display that refuses a client's buffer gets the same frame composed,
    /// and one that takes it keeps the buffer until it lets go.
    @Test func gpuDRM_aRefusedClientBufferIsComposedInstead() throws {
        let lane = try makeLane()
        let frames = lane.frames
        var retirements = 0
        let candidate = try showClient(in: lane) { retirements += 1 }

        do {
            let direct = try lane.draw(candidate)
            #expect(direct.outcome == .offered)
            #expect(direct.scanoutReason == "direct")
            let refused = try requireValue(direct.offer, "no client buffer offered")
            #expect(refused.isClientBuffer && refused.composedSerial == nil)
            // The output draws nothing else until its display answers.
            #expect(try lane.draw(candidate).outcome == .blocked)
            #expect(frames.settle(refused, accepted: false).contributions.isEmpty)
        }

        let drawing = try lane.draw(candidate, composing: true)
        let composed = try requireValue(drawing.offer, "no composed frame")
        guard case .composed(_, let fence) = composed.image else {
            throw VulkanLaneTestFailure.requirement("the refused buffer was offered again")
        }
        #expect(fence >= 0)
        let shown = frames.settle(composed, accepted: true)
        #expect(shown.telemetry?.frameSerial == composed.composedSerial)
        #expect(shown.contributions.map(\.content) == [5])
        #expect(shown.contributions.map(\.path) == [.sampled])
        lane.renderer.waitForGpuIdle()
        #expect(frames.noteFlipped(Self.flip(composed)).renderCompleteNs != nil)

        // The next frame may go to the plane again.
        var onScreen = try lane.draw(candidate).offer
        let accepted = frames.settle(
            try requireValue(onScreen, "no client buffer offered"), accepted: true)
        #expect(accepted.telemetry == nil)
        #expect(accepted.contributions.map(\.path) == [.direct])
        #expect(accepted.contributions.map(\.content) == [5])

        // The client goes away while its buffer is on the screen, where it
        // stays until the frame that replaces it flips.
        lane.renderer.releaseSurfaceTexture(clientSurfaceID: Self.surfaceID)
        let replacement = try lane.draw(nil)
        frames.settle(
            try requireValue(replacement.offer, "no frame without the client"), accepted: true)
        lane.renderer.waitForGpuIdle()
        lane.renderer.pollGpuWork()
        #expect(retirements == 0)
        withExtendedLifetime(onScreen) {}
        onScreen = nil
        #expect(retirements == 1)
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
