import CompositorDisplayPlanning
internal import DmaBufLayout
import Drm
import FrameExecution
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
        /// The scene `draw` published last, which a refused frame composes.
        let drawn = Drawn()

        final class Drawn {
            var publication: ScenePublication?
        }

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
            _ candidate: ScanoutCandidate?, cursor: OutputCursor? = nil,
            wantsPresent: Bool = true
        ) throws -> ScanoutDrawing {
            let publication = try requireValue(scene.publish(), "no room for the scene")
            drawn.publication = publication
            return frames.draw(
                Self.request(candidate, cursor: cursor, wantsPresent: wantsPresent),
                of: publication,
                colorAdjustment: .init())
        }

        /// Put client surface `surface` on the output as layer `node`, at
        /// `index` among the layers there, and draw a frame of it, which the
        /// display takes. The renderer imports what is attached to a surface
        /// once a frame draws it, as a session's does once a window maps.
        @MainActor
        func show(_ surface: UInt64, as node: UInt64, at index: UInt32) throws {
            var layer = LayerCreated(
                nodeId: node, kind: .container, position: Point2D(x: 0, y: 0),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: Float(side), h: Float(side)))
            layer.initialContent = .external(ClientSurfaceID(raw: UInt32(surface)))
            var transaction = Transaction(contextId: compositorContextId)
            transaction.created = [layer]
            transaction.inserted = [LayerInserted(nodeId: node, parentId: 0, index: index)]
            try scene.store.ingest(transaction).get()
            let drawn = try draw(nil)
            let offer = try requireValue(drawn.offer, "no frame of the surface")
            frames.settle(offer, accepted: true)
        }

        /// Mark `damage` of the client's surface changed, or all of it, as its
        /// commit does. An `isOpaque` one declares the whole surface so.
        @MainActor
        func commit(_ damage: [RenderRect]? = nil, isOpaque: Bool = false) throws {
            var update = LayerPropertyUpdate(nodeId: 1)
            update.content = .external(ClientSurfaceID(raw: UInt32(surfaceID)))
            update.contentDamage =
                damage ?? [RenderRect(x: 0, y: 0, w: Float(side), h: Float(side))]
            if isOpaque {
                update.contentSample = ContentSample(
                    srcSize: (Float(side), Float(side)),
                    logicalSize: Bounds(w: Float(side), h: Float(side)), opaqueFullSurface: true)
            }
            var transaction = Transaction(contextId: compositorContextId)
            transaction.propertyUpdates = [update]
            try scene.store.ingest(transaction).get()
        }

        /// Compose the scene `draw` drew, as the frame pass does after the
        /// display refused the client's buffer.
        @MainActor
        func compose(_ candidate: ScanoutCandidate?) throws -> ScanoutDrawing {
            frames.composed(
                Self.request(candidate),
                of: try requireValue(drawn.publication, "nothing was drawn to compose"))
        }

        @MainActor
        static func request(
            _ candidate: ScanoutCandidate?, cursor: OutputCursor? = nil,
            on output: UInt64 = outputID, wantsPresent: Bool = true
        ) -> ScanoutFrameRequest {
            ScanoutFrameRequest(
                outputID: output, generation: generation, requestID: 1, targetNs: 0,
                cursor: CursorComposition(image: cursor), wantsPresent: wantsPresent,
                candidate: candidate)
        }

        /// Copy the output's next frame as `id` into `destination`.
        @MainActor
        func copy(
            _ id: UInt64, of output: UInt64 = outputID,
            into destination: FrameCopyDestination<VulkanFrameTarget> = .pixels,
            completion: @escaping @MainActor (FrameCopyOutcome) -> Void
        ) throws {
            try requireTrue(
                renderer.core.requestFrameCopy(
                    id,
                    FrameCopyRequest(
                        outputID: output, width: Int32(side), height: Int32(side),
                        destination: destination),
                    completion: { outcome in MainActor.assumeIsolated { completion(outcome) } }),
                "the copy was refused")
        }
    }

    /// One output with two buffers, whose primary plane scans out opaque
    /// buffers in every layout the renderer draws into. The client's surface
    /// covers it, and a frame has drawn the surface before anything was
    /// attached to it.
    private func makeLane(_ composing: Composing, hasOverlay: Bool = false) throws -> Lane {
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
                allocation: .native(gbm), gemHandles: GemHandleTable(device: renderer.device),
                clientStorage: .supported),
            at: 0)
        let lane = Lane(
            renderer: renderer,
            frames: frames,
            scene: ScenePublisher(
                store: RetainedTreeStore(resourceHost: resourceHost), core: renderer.core,
                wake: RendererTestWakeSink()),
            gbm: gbm, modifiers: modifiers)
        renderer.presenter = lane.frames
        try attachOutput(Self.outputID, to: lane, hasOverlay: hasOverlay)
        try lane.show(Self.surfaceID, as: 1, at: 0)
        return lane
    }

    /// Give `lane` the output `id`, which shows the whole scene.
    private func attachOutput(
        _ id: UInt64, to lane: Lane, hasOverlay: Bool = false
    ) throws {
        let slots = try (0..<2).map { _ in
            SlotDrawing(ScanoutSlot(buffer: try lane.makeBuffer(), framebuffer: nil))
        }
        lane.frames.attach(
            ScanoutSwapchain(
                outputID: id, generation: Self.generation,
                planes: DisplayPlaneFacts(
                    formats: FormatSet(lane.modifiers.map { (drmFormatXRGB8888, $0) }),
                    colorPipelines: nil, linkBitsPerComponent: 8,
                    overlay: hasOverlay
                        ? .init(
                            formats: FormatSet(lane.modifiers.map { (DrmFourcc.argb8888, $0) }),
                            colorPipelines: nil) : nil),
                slots: slots, format: vulkanFormatForDrm(DrmFourcc.argb8888),
                queueFamily: lane.renderer.core.gpu.device.graphicsQueueFamily,
                width: Int32(Self.side), height: Int32(Self.side)),
            OutputAttachment(
                mode: .listed(
                    ConnectorMode(
                        pixelWidth: Self.side, pixelHeight: Self.side, refreshMhz: 60_000)),
                logicalX: 0, logicalY: 0, logicalWidth: Double(Self.side),
                logicalHeight: Double(Self.side), fractionalScale: 1, adaptiveSync: nil,
                color: .sRGBDefault))
    }

    /// Show a client's green buffer over the whole output, and return the
    /// candidate it makes. `retired` runs once nothing reads it. Without
    /// `fenced`, the client synchronizes implicitly.
    private func showClient(
        in lane: Lane, fenced: Bool = true, retired: @escaping @Sendable () -> Void
    ) throws -> ScanoutCandidate {
        let buffer = try lane.makeBuffer()
        try attach(buffer, in: lane, fenced: fenced, retired: retired)
        try lane.commit()
        return Self.candidate(laidOutAs: buffer)
    }

    /// Paint `buffer` `color` as its client does, and attach it to `surface`
    /// as its content `content`. The buffer object is `buffer` itself unless
    /// `object` names another over the same storage. Without `fenced`, the
    /// client synchronizes implicitly.
    private func attach(
        _ buffer: ScanoutBuffer, in lane: Lane, as object: AnyObject? = nil,
        to surface: UInt64 = ScanoutRendererTests.surfaceID,
        color: nucleus.skia.Color = nucleus.skia.Color(r: 0, g: 1, b: 0, a: 1),
        content: UInt64 = 5, fenced: Bool = true,
        retired: @escaping @Sendable () -> Void = {}
    ) throws {
        let side = Self.side
        let painted = try ExternalImageDmaBufTests().paint(
            buffer, width: Int32(side), height: Int32(side), color: color,
            core: lane.renderer.core)
        if !fenced { lane.renderer.waitForGpuIdle() }
        try register(
            buffer, in: lane, as: object, to: surface, content: content,
            fence: fenced ? painted.fence : nil, retired: retired)
        withExtendedLifetime(painted) {}
    }

    /// Attach `buffer` to `surface` as it is, once `fence` signals.
    private func register(
        _ buffer: ScanoutBuffer, in lane: Lane, as object: AnyObject? = nil, to surface: UInt64,
        content: UInt64, fence: SyncFile?, retired: @escaping @Sendable () -> Void = {}
    ) throws {
        let side = Self.side
        let refusals = ReleaseLog()
        lane.renderer.registerSurfaceDmabuf(
            ImportedClientBuffer(
                identity: object ?? buffer, client: 1, clientSurfaceID: surface,
                fd: buffer.keptDmaBufFd,
                width: side, height: side, drmFormat: buffer.drmFormat,
                modifier: buffer.modifier, planes: Self.planes(of: buffer),
                content: content),
            attachment: ClientAttachment(refused: refusals.handler("refused"), retired: retired),
            acquireFence: fence?.fileDescriptor)
        try requireTrue(refusals.released.isEmpty, "the client's buffer did not import")
        lane.renderer.waitForGpuIdle()
    }

    private static func planes(of buffer: ScanoutBuffer) -> [DmaBufPlane] {
        buffer.planes.map { DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride)) }
    }

    /// `color` as a copied pixel's bytes.
    private static func bgra(_ color: nucleus.skia.Color) -> [UInt8] {
        [color.b, color.g, color.r, color.a].map { UInt8(($0 * 255).rounded()) }
    }

    /// A client's buffer object, apart from the storage it names.
    private final class BufferObject {}

    /// Commit the surface's content and compose a frame of it that the
    /// display accepts. Returns the frame's first pixel, as copy `id` read it.
    private func composedPixel(
        in lane: Lane, _ candidate: ScanoutCandidate, copy id: UInt64
    ) throws -> [UInt8] {
        try lane.commit()
        var pixel: [UInt8]?
        try lane.copy(id) { outcome in
            guard case .copied(let pixels?) = outcome, let bytes = pixels.bytes() else {
                pixel = []
                return
            }
            pixel = Array(bytes.prefix(4))
        }
        let drawn = try lane.draw(candidate)
        var shown = try requireValue(drawn.offer, "nothing was offered")
        if shown.isClientBuffer {
            lane.frames.settle(shown, accepted: false)
            let composed = try lane.compose(candidate)
            shown = try requireValue(composed.offer, "nothing was composed")
        }
        lane.frames.settle(shown, accepted: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while pixel == nil, ContinuousClock.now < deadline {
            lane.renderer.core.pollWork()
            sched_yield()
        }
        lane.renderer.waitForGpuIdle()
        lane.renderer.pollGpuWork()
        return try requireValue(pixel, "copy \(id) never finished")
    }

    /// The candidate the client's surface makes, over the whole output,
    /// showing buffers laid out as `buffer` is.
    private static func candidate(laidOutAs buffer: ScanoutBuffer) -> ScanoutCandidate {
        ScanoutCandidate(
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
            frameSerial: offer.composedSerial,
            time: .init(timestampNs: 1, sequence: 1, refreshCount: nil),
            variableRefresh: false, acceptedNs: 1, renderCompleteNs: nil, cursor: nil)
    }

    /// A client commits while a frame that shows it is prepared away from the
    /// renderer. The frame shows the commit it was asked for, whole, and the
    /// next one the later. Where something else read the later commit
    /// meanwhile, the frame is drawn again and shows that.
    @Test(arguments: Composing.allCases, [false, true])
    func gpuDRM_aFrameShowsTheCommitItWasAskedFor(
        _ composing: Composing, isReadMeanwhile: Bool
    ) throws {
        let lane = try makeLane(composing)
        let green = nucleus.skia.Color(r: 0, g: 1, b: 0, a: 1)
        let blue = nucleus.skia.Color(r: 0, g: 0, b: 1, a: 1)
        let buffers = try (0..<2).map { _ in try lane.makeBuffer() }
        try attach(buffers[0], in: lane, color: green, content: 5)
        try lane.commit()
        var pixels: [UInt64: [UInt8]] = [:]
        func copy(_ id: UInt64) throws {
            try lane.copy(id) { outcome in
                guard case .copied(let copied?) = outcome else { return }
                pixels[id] = copied.bytes().map { Array($0.prefix(4)) }
            }
        }
        func finish(_ id: UInt64) {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while pixels[id] == nil, ContinuousClock.now < deadline {
                lane.renderer.core.pollWork()
                sched_yield()
            }
        }
        try copy(1)
        let asked = try requireValue(lane.scene.publish(), "no room for the scene")
        let request = Lane.request(nil)
        guard
            case .preparing(let frame) = lane.frames.start(
                request, of: asked, colorAdjustment: .init())
        else { throw VulkanLaneTestFailure.requirement("no frame to prepare") }
        // The output takes no other frame meanwhile.
        guard
            case .drawn(let second) = lane.frames.start(
                request, of: asked, colorAdjustment: .init())
        else { throw VulkanLaneTestFailure.requirement("two frames at once") }
        #expect(second.outcome == .blocked)

        let draft = frame.claim.draft()
        try attach(buffers[1], in: lane, color: blue, content: 6)
        try lane.commit()
        let later = try requireValue(lane.scene.publish(), "no room for the scene")
        lane.frames.adopt(later)
        if isReadMeanwhile {
            try requireTrue(
                lane.renderer.beginReadSurfaceTextureBGRA(
                    7, clientSurfaceID: UInt32(Self.surfaceID)
                ) { _ in },
                "the surface was not read")
        }
        let drawing = lane.frames.complete(request, of: asked, frame, draft: draft)
        let offer = try requireValue(drawing.offer, "no frame was offered")
        #expect(offer.frame.revision == (isReadMeanwhile ? later : asked).scene.revision)
        #expect(offer.contributions.map(\.content) == [isReadMeanwhile ? 6 : 5])
        lane.frames.settle(offer, accepted: true)
        finish(1)
        #expect(pixels[1] == Self.bgra(isReadMeanwhile ? blue : green))

        try copy(2)
        let next = lane.frames.draw(request, of: later, colorAdjustment: .init())
        lane.frames.settle(try requireValue(next.offer, "no next frame"), accepted: true)
        finish(2)
        #expect(pixels[2] == Self.bgra(blue))
        #expect(lane.renderer.core.everyOutputShows(later.scene.revision))
        lane.renderer.waitForGpuIdle()
    }

    // MARK: Two outputs

    private static let slow: UInt64 = 1
    private static let fast: UInt64 = 2

    /// A lane whose two outputs show the client's green buffer.
    private func makeTwoOutputs(_ composing: Composing) throws -> Lane {
        let lane = try makeLane(composing)
        try attachOutput(Self.fast, to: lane)
        try attach(try lane.makeBuffer(), in: lane, content: 5)
        try lane.commit()
        for output in [Self.slow, Self.fast] {
            _ = try show(try start(output, in: lane), in: lane)
        }
        return lane
    }

    /// A frame of the scene as it is now, while it is prepared.
    private struct Started {
        let request: ScanoutFrameRequest
        let publication: ScenePublication
        let frame: PreparingFrame
        let draft: FrameDraft
    }

    private func start(_ output: UInt64, in lane: Lane) throws -> Started {
        let publication = try requireValue(lane.scene.publish(), "no room for the scene")
        let request = Lane.request(nil, on: output)
        guard
            case .preparing(let frame) = lane.frames.start(
                request, of: publication, colorAdjustment: .init())
        else { throw VulkanLaneTestFailure.requirement("output \(output) prepares no frame") }
        return Started(
            request: request, publication: publication, frame: frame, draft: frame.claim.draft())
    }

    private func complete(_ started: Started, in lane: Lane) -> ScanoutDrawing {
        lane.frames.complete(
            started.request, of: started.publication, started.frame, draft: started.draft)
    }

    /// Complete `started` on a display that takes it. Returns the client
    /// content the frame shows.
    private func show(_ started: Started, in lane: Lane) throws -> [UInt64?] {
        let offer = try requireValue(complete(started, in: lane).offer, "no frame was offered")
        lane.frames.settle(offer, accepted: true)
        lane.renderer.waitForGpuIdle()
        lane.frames.retireCompletedFrames()
        return offer.contributions.map(\.content)
    }

    /// While one output's frame is prepared, another output that shows the
    /// same window goes on showing its client's commits, each with a buffer
    /// of its own.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aSlowOutputHoldsUpNoOther(_ composing: Composing) throws {
        let lane = try makeTwoOutputs(composing)
        try attach(try lane.makeBuffer(), in: lane, content: 6)
        try lane.commit()
        let waiting = try start(Self.slow, in: lane)
        for content in UInt64(7)...10 {
            try attach(try lane.makeBuffer(), in: lane, content: content)
            try lane.commit()
            #expect(try show(try start(Self.fast, in: lane), in: lane) == [content])
        }
        // The window's older content went with those, so the slow output shows
        // the newest instead of a mixture.
        #expect(try show(waiting, in: lane) == [10])
        let core = lane.renderer.core
        #expect(core.everyOutputShows(core.admission.adoptedRevision))
        #expect(!lane.renderer.core.awaitsFrame)
    }

    /// One output's display refuses its frame while the other's is prepared.
    /// Only the refused output still lacks what the frame showed.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aRefusedFrameLeavesTheOtherOutputsAlone(_ composing: Composing) throws {
        let lane = try makeTwoOutputs(composing)
        try attach(try lane.makeBuffer(), in: lane, content: 6)
        try lane.commit()
        let refused = try start(Self.fast, in: lane)
        let other = try start(Self.slow, in: lane)
        let offer = try requireValue(complete(refused, in: lane).offer, "no frame was offered")
        lane.frames.settle(offer, accepted: false)
        #expect(try show(other, in: lane) == [6])
        let core = lane.renderer.core
        #expect(!core.everyOutputShows(core.admission.adoptedRevision))
        #expect(try show(try start(Self.fast, in: lane), in: lane) == [6])
        #expect(core.everyOutputShows(core.admission.adoptedRevision))
    }

    /// An output that goes while its frame is prepared takes the frame with
    /// it, and what its client did meanwhile reaches the output that stays.
    @Test(arguments: Composing.allCases)
    func gpuDRM_anOutputLeavesWhileItsFrameIsPrepared(_ composing: Composing) throws {
        let lane = try makeTwoOutputs(composing)
        try lane.commit()
        let gone = try start(Self.slow, in: lane)
        try attach(try lane.makeBuffer(), in: lane, content: 6)
        try lane.commit()
        lane.frames.detach(Self.slow)
        #expect(complete(gone, in: lane).outcome == .failed(.unavailable))
        #expect(!lane.renderer.core.awaitsFrame)
        #expect(try show(try start(Self.fast, in: lane), in: lane) == [6])
    }

    /// The session locks while a frame is prepared. The frame shows nothing of
    /// the client, whose window it was prepared with.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aFramePreparedBeforeALockShowsNoWindow(_ composing: Composing) throws {
        let lane = try makeTwoOutputs(composing)
        try lane.commit()
        let prepared = try start(Self.slow, in: lane)
        lane.frames.adopt(
            try requireValue(
                lane.scene.store.publishScene(lockComposition: [:], lockGeneration: 1),
                "no room for the locked scene"))
        #expect(try show(prepared, in: lane) == [])
    }

    enum Restart: CaseIterable { case newerContent, refusedClientBuffer }

    /// The session locks while an unlocked frame is on its way, and a copy is
    /// asked for after that. The frame then starts again, still from the
    /// unlocked scene. The copy waits for a frame of the locked one.
    @Test(arguments: Composing.allCases, Restart.allCases)
    func gpuDRM_aCopyAskedForUnderALockNeverHoldsAnEarlierScene(
        _ composing: Composing, _ restart: Restart
    ) throws {
        let lane = try makeLane(composing)
        let buffer = try lane.makeBuffer()
        try attach(buffer, in: lane)
        try lane.commit()
        let candidate = restart == .refusedClientBuffer ? Self.candidate(laidOutAs: buffer) : nil
        let request = Lane.request(candidate)
        let unlocked = try requireValue(lane.scene.publish(), "no room for the scene")
        let step = lane.frames.start(request, of: unlocked, colorAdjustment: .init())

        var pixel: [UInt8]?
        try requireTrue(
            lane.renderer.core.requestFrameCopy(
                1,
                FrameCopyRequest(
                    outputID: Self.outputID, width: Int32(Self.side), height: Int32(Self.side),
                    destination: .pixels, lockGeneration: 1),
                completion: { outcome in
                    MainActor.assumeIsolated {
                        guard case .copied(let copied?) = outcome else { return pixel = [] }
                        pixel = copied.bytes().map { Array($0.prefix(4)) } ?? []
                    }
                }),
            "the copy was refused")

        let restarted: ScanoutDrawing
        switch (restart, step) {
        case (.newerContent, .preparing(let frame)):
            let draft = frame.claim.draft()
            try attach(try lane.makeBuffer(), in: lane, content: 6)
            try requireTrue(
                lane.renderer.beginReadSurfaceTextureBGRA(
                    7, clientSurfaceID: UInt32(Self.surfaceID)
                ) { _ in },
                "the surface was not read")
            restarted = lane.frames.complete(request, of: unlocked, frame, draft: draft)
        case (.refusedClientBuffer, .drawn(let direct)):
            let offer = try requireValue(direct.offer, "nothing was offered")
            #expect(offer.isClientBuffer)
            lane.frames.settle(offer, accepted: false)
            restarted = lane.frames.composed(request, of: unlocked)
        default: throw VulkanLaneTestFailure.requirement("the frame started another way")
        }
        let offer = try requireValue(restarted.offer, "no frame was offered")
        #expect(!offer.contributions.isEmpty)
        #expect(restarted.copies?.ids ?? [] == [])
        lane.frames.settle(offer, accepted: true)

        let locked = try requireValue(
            lane.scene.store.publishScene(lockComposition: [:], lockGeneration: 1),
            "no room for the locked scene")
        let blank = lane.frames.draw(Lane.request(nil), of: locked, colorAdjustment: .init())
        #expect(blank.copies?.ids == [1])
        lane.frames.settle(try requireValue(blank.offer, "no locked frame"), accepted: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while pixel == nil, ContinuousClock.now < deadline {
            lane.renderer.core.pollWork()
            sched_yield()
        }
        #expect(pixel == [0, 0, 0, 255])
        lane.renderer.waitForGpuIdle()
    }

    /// The device is lost while both outputs' frames are prepared. Neither is
    /// drawn from what the lost device held, and both show the window on the
    /// device that replaces it.
    @Test(arguments: Composing.allCases)
    func gpuDRM_bothOutputsRecoverFromALossDuringPreparation(_ composing: Composing) throws {
        let lane = try makeTwoOutputs(composing)
        try lane.commit()
        // The frames go before the next scene, whose room they hold.
        do {
            let frames = try [Self.slow, Self.fast].map { try start($0, in: lane) }
            unsafe lane.renderer.core.gpu.graphiteContext.loseDevice()
            for frame in frames {
                if let offer = complete(frame, in: lane).offer {
                    lane.frames.settle(offer, accepted: true)
                }
            }
        }
        #expect(!lane.renderer.core.isDeviceLost)
        #expect(!lane.renderer.core.awaitsFrame)
        for output in [Self.slow, Self.fast] {
            try lane.commit()
            #expect(try show(try start(output, in: lane), in: lane) == [5])
        }
    }

    /// The device imports a buffer once while it lives: its probe's import
    /// serves its first attachment, a later attachment takes the import back
    /// once the earlier one retires, every attachment shares one framebuffer
    /// and one recorder image, and the client's release closes them.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aBufferImportsOnceWhileItLives(_ composing: Composing) throws {
        let lane = try makeLane(composing)
        let renderer = lane.renderer
        let probed = try lane.makeBuffer()
        let unprobed = try lane.makeBuffer()
        // Drawn with a fence, so a display may also scan it out.
        func attach(_ buffer: ScanoutBuffer) throws { try self.attach(buffer, in: lane) }
        func retire() {
            renderer.waitForGpuIdle()
            renderer.pollGpuWork()
        }
        let start = renderer.clientImports
        try requireTrue(
            renderer.canImportSurfaceDmabuf(
                fd: probed.keptDmaBufFd, width: Self.side, height: Self.side,
                drmFormat: probed.drmFormat, modifier: probed.modifier,
                planes: Self.planes(of: probed), identity: probed, client: 1),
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
        #expect(counts.wraps - start.wraps == 2, "each import is wrapped once")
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

    /// A client rotates three buffers, painting each anew before it attaches
    /// it. The display takes the first round of attachments, refuses the
    /// second so the renderer composes them, and the third is composed and
    /// copied into a fourth buffer of the client's, so each buffer takes
    /// every path. Once each use has happened once, nothing is imported or
    /// duplicated and no buffer gains a framebuffer; every frame holds the
    /// colors just painted, and every attachment and copy ends once.
    @Test(arguments: Composing.allCases)
    func gpuDRM_rotatedBuffersKeepTheirImportsOnEveryPath(_ composing: Composing) throws {
        let lane = try makeLane(composing)
        let renderer = lane.renderer
        let validation = try #require(renderer.core.gpu.device.instance.validation)
        let buffers = try (0..<3).map { _ in try lane.makeBuffer() }
        let capture = try lane.makeBuffer()
        let candidate = Self.candidate(laidOutAs: buffers[0])
        // A buffer's next round always paints it another color.
        let palette = [
            nucleus.skia.Color(r: 1, g: 0, b: 0, a: 1), nucleus.skia.Color(r: 0, g: 0, b: 1, a: 1),
            nucleus.skia.Color(r: 1, g: 1, b: 1, a: 1), nucleus.skia.Color(r: 1, g: 1, b: 0, a: 1),
        ]
        let log = ReleaseLog()
        var outcomes: [UInt64: [Bool]] = [:]
        var expectedOutcomes = 0
        var framebuffers: [ObjectIdentifier: ClientFramebuffer] = [:]
        var onScreen: ScanoutOffer?
        let start = renderer.clientImports
        var warm = start
        for round in 0..<9 {
            // Round 6 captures for the first time: from round 7 on, every
            // use has happened before.
            if round == 7 { warm = renderer.clientImports }
            let buffer = buffers[round % 3]
            let color = palette[round % palette.count]
            try attach(
                buffer, in: lane, color: color, content: UInt64(round + 1),
                retired: log.handler("\(round)"))
            try lane.commit()
            let kept = try #require(lane.frames.keptFramebuffer(buffer))
            #expect(framebuffers[ObjectIdentifier(buffer), default: kept] === kept)
            framebuffers[ObjectIdentifier(buffer)] = kept

            let copyID = UInt64(round + 1)
            expectedOutcomes += 1
            try lane.copy(copyID) { outcome in
                guard case .copied(let pixels?) = outcome, let bytes = pixels.bytes() else {
                    outcomes[copyID, default: []].append(false)
                    return
                }
                #expect(Array(bytes.prefix(4)) == Self.bgra(color), "round \(round)")
                outcomes[copyID, default: []].append(true)
            }
            let path = round / 3
            if path == 2 {
                let target = try requireValue(
                    renderer.frameCopyTarget(
                        fd: capture.keptDmaBufFd, width: Self.side, height: Self.side,
                        drmFormat: capture.drmFormat, modifier: capture.modifier,
                        planes: Self.planes(of: capture), identity: capture, client: 1),
                    "the client's capture buffer is no target")
                let captureID = copyID + 100
                expectedOutcomes += 1
                try lane.copy(captureID, into: target) { outcome in
                    guard case .copied = outcome else {
                        outcomes[captureID, default: []].append(false)
                        return
                    }
                    outcomes[captureID, default: []].append(true)
                }
            }

            let offered = try lane.draw(candidate)
            let direct = try requireValue(offered.offer, "round \(round) offered nothing")
            #expect(direct.isClientBuffer, "round \(round)")
            let shown: ScanoutOffer
            if path == 0 {
                shown = direct
                #expect(shown.contributions.map(\.path) == [.direct])
            } else {
                lane.frames.settle(direct, accepted: false)
                let composed = try lane.compose(candidate)
                shown = try requireValue(composed.offer, "round \(round) composed nothing")
                #expect(!shown.isClientBuffer)
                #expect(shown.contributions.map(\.path) == [.sampled])
            }
            #expect(shown.contributions.map(\.content) == [UInt64(round + 1)])
            lane.frames.settle(shown, accepted: true)
            // The display lets go of what it showed once the next frame is up.
            onScreen = shown
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while outcomes.values.reduce(0, { $0 + $1.count }) < expectedOutcomes,
                ContinuousClock.now < deadline
            {
                renderer.core.pollWork()
                sched_yield()
            }
            renderer.waitForGpuIdle()
            renderer.pollGpuWork()
        }

        // Each buffer was imported and duplicated once, the capture target
        // once, and after their first uses nothing was.
        let counts = renderer.clientImports
        #expect(counts.imports - start.imports == 3)
        #expect(counts.reuses - start.reuses == 6)
        #expect(counts.captureImports - start.captureImports == 1)
        #expect(counts.captureReuses - start.captureReuses == 2)
        #expect(counts.probes == start.probes)
        #expect(counts.evictions == start.evictions)
        #expect(counts.imports == warm.imports && counts.captureImports == warm.captureImports)
        #expect(counts.duplicates == warm.duplicates)
        #expect(counts.wraps - start.wraps == 3)
        #expect(framebuffers.count == 3)
        #expect(outcomes.count == 12)
        #expect(outcomes.values.allSatisfy { $0 == [true] }, "\(outcomes)")

        // The client goes away; the frame without it lets the last go.
        renderer.releaseSurfaceTexture(clientSurfaceID: Self.surfaceID)
        let replacement = try lane.draw(nil)
        lane.frames.settle(
            try requireValue(replacement.offer, "no frame without the client"), accepted: true)
        onScreen = nil
        renderer.waitForGpuIdle()
        renderer.pollGpuWork()
        #expect(log.released.sorted() == (0..<9).map { "\($0)" }.sorted())
        for buffer in buffers + [capture] { renderer.releaseClientImports(of: buffer) }
        #expect(renderer.core.gpu.clientImportResidency.idle == 0)
        #expect(buffers.allSatisfy { lane.frames.keptFramebuffer($0) == nil })
        #expect(validation.errorCount == 0)
        withExtendedLifetime(onScreen) {}
    }

    /// A client keeps at most sixteen idle imports. Its seventeenth retired
    /// attachment closes the oldest buffer's import, and that buffer's next
    /// attachment imports it again and shows what the client painted.
    @Test(arguments: Composing.allCases)
    func gpuDRM_anEvictedBufferIsImportedAgain(_ composing: Composing) throws {
        let lane = try makeLane(composing)
        let renderer = lane.renderer
        let validation = try #require(renderer.core.gpu.device.instance.validation)
        let buffers = try (0..<18).map { _ in try lane.makeBuffer() }
        let candidate = Self.candidate(laidOutAs: buffers[0])
        let start = renderer.clientImports
        for buffer in buffers {
            try attach(buffer, in: lane)
            renderer.waitForGpuIdle()
            renderer.pollGpuWork()
        }
        #expect(renderer.clientImports.evictions - start.evictions == 1)
        #expect(renderer.core.gpu.clientImportResidency.idle == 16)

        let blue = nucleus.skia.Color(r: 0, g: 0, b: 1, a: 1)
        try attach(buffers[0], in: lane, color: blue)
        #expect(try composedPixel(in: lane, candidate, copy: 1) == Self.bgra(blue))
        let counts = renderer.clientImports
        #expect(counts.imports - start.imports == 19)
        #expect(counts.reuses == start.reuses)
        #expect(counts.evictions - start.evictions == 2)
        #expect(renderer.core.gpu.clientImportResidency.idle == 16)
        #expect(validation.errorCount == 0)
        withExtendedLifetime(buffers) {}
    }

    /// Imports follow buffer objects, never the storage they name or the
    /// surface they show on. Two objects over one allocation each import it,
    /// and destroying one leaves the other's import and framebuffer. A
    /// surface's name, once it is gone, shows what is attached to it next,
    /// and a buffer moved to another surface takes its import along.
    @Test(arguments: Composing.allCases)
    func gpuDRM_importsFollowBufferObjects(_ composing: Composing) throws {
        let lane = try makeLane(composing)
        let renderer = lane.renderer
        let validation = try #require(renderer.core.gpu.device.instance.validation)
        let storage = try lane.makeBuffer()
        let other = try lane.makeBuffer()
        let (first, second) = (BufferObject(), BufferObject())
        let candidate = Self.candidate(laidOutAs: storage)
        let start = renderer.clientImports
        let blue = nucleus.skia.Color(r: 0, g: 0, b: 1, a: 1)
        try attach(storage, in: lane, as: first, color: nucleus.skia.Color(r: 1, g: 0, b: 0, a: 1))
        try attach(storage, in: lane, as: second, color: blue)
        #expect(try composedPixel(in: lane, candidate, copy: 1) == Self.bgra(blue))
        #expect(renderer.clientImports.imports - start.imports == 2)
        let kept = try #require(lane.frames.keptFramebuffer(second))
        let firstKept = lane.frames.keptFramebuffer(first)
        #expect(firstKept != nil && firstKept !== kept)

        renderer.releaseClientImports(of: first)
        #expect(lane.frames.keptFramebuffer(first) == nil)
        #expect(lane.frames.keptFramebuffer(second) === kept)

        renderer.releaseSurfaceTexture(clientSurfaceID: Self.surfaceID)
        let green = nucleus.skia.Color(r: 0, g: 1, b: 0, a: 1)
        try attach(other, in: lane, color: green)
        #expect(try composedPixel(in: lane, candidate, copy: 2) == Self.bgra(green))

        try lane.show(Self.surfaceID + 1, as: 2, at: 1)
        try attach(storage, in: lane, as: second, to: Self.surfaceID + 1)
        let counts = renderer.clientImports
        #expect(counts.imports - start.imports == 3)
        #expect(counts.reuses - start.reuses == 1)
        #expect(lane.frames.keptFramebuffer(second) === kept)
        #expect(validation.errorCount == 0)
        withExtendedLifetime((first, second, storage, other)) {}
    }

    /// A client attaches the buffer its surface shows again, as one drawing
    /// into a single buffer does, and the surface's color space changes in
    /// between. Both attachments read through one import and one recorder
    /// image, and the frame reads the buffer in the new space.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aBufferAttachedWhileShownSharesItsImport(_ composing: Composing) throws {
        let lane = try makeLane(composing)
        let renderer = lane.renderer
        let validation = try #require(renderer.core.gpu.device.instance.validation)
        let buffer = try lane.makeBuffer()
        let candidate = Self.candidate(laidOutAs: buffer)
        let gray = nucleus.skia.Color(r: 0.5, g: 0.5, b: 0.5, a: 1)
        try attach(buffer, in: lane, color: gray, content: 1)
        let encoded = try composedPixel(in: lane, candidate, copy: 1)
        let start = renderer.clientImports

        renderer.setClientSurfaceColor(
            clientSurfaceID: Self.surfaceID,
            SurfaceColor(space: .parametric(primaries: .sRGB, transfer: .curve(.linear))))
        try attach(buffer, in: lane, color: gray, content: 2)
        let linear = try composedPixel(in: lane, candidate, copy: 2)
        let counts = renderer.clientImports
        #expect(counts.imports == start.imports)
        #expect(counts.duplicates == start.duplicates)
        #expect(counts.wraps == start.wraps)
        #expect(counts.reuses - start.reuses == 1)
        let residency = renderer.core.gpu.clientImportResidency
        #expect(residency.held == 1 && residency.idle == 0)
        // Half intensity reads as itself in sRGB, and linear half encodes
        // as sRGB 0.735.
        #expect(encoded.prefix(3).allSatisfy { abs(Int($0) - 128) <= 2 }, "\(encoded)")
        #expect(linear.prefix(3).allSatisfy { abs(Int($0) - 188) <= 3 }, "\(linear)")
        #expect(validation.errorCount == 0)
    }

    /// A buffer its client synchronizes implicitly gives a display no fence
    /// to wait for, so the renderer composes it, reading it after the GPU
    /// work its client queued.
    @Test(arguments: Composing.allCases)
    func gpuDRM_anImplicitlySynchronizedBufferIsComposed(_ composing: Composing) throws {
        let lane = try makeLane(composing)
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
    @Test(arguments: Composing.allCases)
    func gpuDRM_aRefusedClientBufferIsComposedInstead(_ composing: Composing) throws {
        let lane = try makeLane(composing)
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
    @Test(arguments: Composing.allCases)
    func gpuDRM_aCopyHoldsTheFrameItsDisplayTook(_ composing: Composing) throws {
        let lane = try makeLane(composing)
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
                lane.renderer.core.pollWork()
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
        lane.renderer.core.pollWork()
        #expect(finished.isEmpty)

        let composed = try lane.compose(candidate)
        #expect(composed.copies?.ids == [1])
        let frame = try requireValue(composed.copies?.frame, "the frame took no copy")
        lane.frames.settle(try requireValue(composed.offer, "no composed frame"), accepted: true)
        wait(for: [1])

        try copy(2)
        let shown = try lane.draw(candidate)
        #expect(shown.copies?.ids == [2])
        #expect(shown.copies?.frame == frame &+ 1)
        // What a client's buffer changed is not known.
        #expect(shown.copies?.damage == nil)
        lane.frames.settle(
            try requireValue(shown.offer, "no client buffer offered"), accepted: true)
        wait(for: [1, 2])
    }

    /// A pointer no plane shows must be in the frame, so the client's buffer
    /// cannot go to the screen by itself.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aComposedCursorKeepsTheClientOffThePlane(_ composing: Composing) throws {
        let lane = try makeLane(composing)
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

    // MARK: - Covered clients

    /// Put a translucent square with a shadow over the client.
    private func addCover(
        to lane: Lane, at position: Float = 16, side: Float = 16
    ) throws {
        var square = LayerCreated(
            nodeId: 2, kind: .container, position: Point2D(x: position, y: position),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: side, h: side))
        square.visualStyle = VisualStyle(
            backgroundColor: Color(0, 0, 1, 0.5),
            shadow: LayerShadow(offsetX: 2, blurRadius: 3, color: Color(0, 0, 0, 0.8)))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [square]
        transaction.inserted = [LayerInserted(nodeId: 2, parentId: 0, index: 1)]
        try lane.scene.store.ingest(transaction).get()
    }

    /// The display takes `drawing`'s frame, and the GPU finishes it.
    private func accept(_ drawing: ScanoutDrawing, in lane: Lane) throws -> ScanoutOffer {
        let offer = try requireValue(drawing.offer, "nothing was offered")
        lane.frames.settle(offer, accepted: true)
        lane.renderer.waitForGpuIdle()
        lane.renderer.pollGpuWork()
        lane.frames.retireCompletedFrames()
        return offer
    }

    /// Every pixel of the output's next frame, composed whole.
    private func composedPixels(in lane: Lane, copy id: UInt64) throws -> [UInt8] {
        var pixels: [UInt8]?
        try lane.copy(id) { outcome in
            guard case .copied(let copied?) = outcome else {
                pixels = []
                return
            }
            pixels = copied.bytes()
        }
        let drawing = try lane.draw(nil)
        #expect(drawing.offer?.isClientBuffer == false, "a frame to copy was not composed")
        _ = try accept(drawing, in: lane)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while pixels == nil, ContinuousClock.now < deadline {
            lane.renderer.core.pollWork()
            sched_yield()
        }
        return try requireValue(pixels, "copy \(id) never finished")
    }

    /// The display shows the client's buffer and, over it, the finished
    /// picture of what covers it, as a composed frame has it there.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aCoverHoldsWhatAComposedFrameShowsThere(_ composing: Composing) throws {
        let lane = try makeLane(composing, hasOverlay: true)
        try attach(try lane.makeBuffer(), in: lane)
        try lane.commit(isOpaque: true)
        try addCover(to: lane)
        let drawing = try lane.draw(nil)
        #expect(drawing.scanoutReason == "covered")
        let offer = try accept(drawing, in: lane)
        #expect(offer.isClientBuffer)
        #expect(offer.contributions.map(\.path) == [.direct])
        #expect(offer.contributions.map(\.content) == [5])
        let cover = try requireValue(offer.cover, "nothing covers the client")
        let area = cover.area
        #expect(area.x <= 16 && area.y <= 16 && area.width > 16 && area.width < 40)

        let composed = try composedPixels(in: lane, copy: 1)
        // Show the cover's own buffer, to read it.
        try register(
            cover.buffer.buffer.buffer, in: lane, to: 43, content: 6, fence: cover.fence)
        try lane.show(43, as: 3, at: 2)
        let held = try composedPixels(in: lane, copy: 2)
        let side = Int(Self.side)
        var wrong: [String] = []
        for y in Int(area.y)..<Int(area.y + area.height) {
            for x in Int(area.x)..<Int(area.x + area.width) {
                let pixel = (y * side + x) * 4..<(y * side + x) * 4 + 3
                // A color halfway between two codes takes either, depending
                // on the images it was drawn through.
                if zip(held[pixel], composed[pixel]).contains(where: {
                    abs(Int($0) - Int($1)) > 1
                }) {
                    wrong.append("(\(x), \(y)): \(held[pixel]), not \(composed[pixel])")
                }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count) pixels differ: \(wrong.prefix(4))")
        // Blue over the client's green, which its shadow darkens.
        let inside = (24 * side + 24) * 4
        #expect(composed[inside] > 100 && composed[inside + 1] > 10)
    }

    /// A frame composed because of what covers its client says why.
    @Test func gpuDRM_aRefusedCoverIsTheReasonForComposing() throws {
        for (hasOverlay, reason) in [(true, "cover:size"), (false, "cover:no overlay plane")] {
            let lane = try makeLane(.graphite, hasOverlay: hasOverlay)
            try attach(try lane.makeBuffer(), in: lane)
            try lane.commit(isOpaque: true)
            try addCover(to: lane, at: 2, side: 60)
            let drawing = try lane.draw(nil)
            #expect(drawing.scanoutReason == reason)
            #expect(try accept(drawing, in: lane).isClientBuffer == false)
        }
    }

    /// The cover stays on its plane while nothing in it changes, whatever its
    /// client draws elsewhere.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aCoverIsDrawnAgainOnlyWhereItChanged(_ composing: Composing) throws {
        let lane = try makeLane(composing, hasOverlay: true)
        try attach(try lane.makeBuffer(), in: lane)
        try lane.commit(isOpaque: true)
        try addCover(to: lane)
        let first = try accept(try lane.draw(nil), in: lane)
        var shown = try requireValue(first.cover, "nothing covers the client")

        try lane.commit([RenderRect(x: 50, y: 50, w: 8, h: 8)])
        let elsewhere = try lane.draw(nil, wantsPresent: false)
        #expect(elsewhere.telemetry == nil, "an unchanged cover was drawn again")
        let kept = try accept(elsewhere, in: lane)
        #expect(kept.isClientBuffer && kept.cover?.buffer === shown.buffer)

        // A change off the output shows nothing new.
        let hidden = LayerCreated(
            nodeId: 4, kind: .container, position: Point2D(x: 200, y: 200),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 8, h: 8))
        var addition = Transaction(contextId: compositorContextId)
        addition.created = [hidden]
        addition.inserted = [LayerInserted(nodeId: 4, parentId: 0, index: 2)]
        try lane.scene.store.ingest(addition).get()
        let nothing = try lane.draw(nil, wantsPresent: false)
        #expect(nothing.outcome == .unchanged, "\(nothing.outcome) \(nothing.scanoutReason)")

        try lane.commit([RenderRect(x: 20, y: 20, w: 4, h: 4)])
        let under = try lane.draw(nil, wantsPresent: false)
        #expect(under.telemetry != nil)
        let redrawn = try accept(under, in: lane)
        shown = try requireValue(redrawn.cover, "nothing covers the client")
        #expect(shown.buffer !== kept.cover?.buffer)

        // With nothing left over it, the client shows by itself.
        var removal = Transaction(contextId: compositorContextId)
        removal.removed = [LayerRemoved(nodeId: 2)]
        try lane.scene.store.ingest(removal).get()
        let alone = try accept(try lane.draw(nil), in: lane)
        #expect(alone.isClientBuffer && alone.cover == nil)
    }

    /// A display that refuses the two images gets one frame of both.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aRefusedCoverIsComposedWithItsClient(_ composing: Composing) throws {
        let lane = try makeLane(composing, hasOverlay: true)
        try attach(try lane.makeBuffer(), in: lane)
        try lane.commit(isOpaque: true)
        try addCover(to: lane)
        do {
            let drawing = try lane.draw(nil)
            let covered = try requireValue(drawing.offer, "nothing was offered")
            #expect(covered.cover != nil)
            lane.frames.settle(covered, accepted: false)
        }
        lane.renderer.waitForGpuIdle()
        lane.frames.retireCompletedFrames()
        let composed = try accept(try lane.compose(nil), in: lane)
        #expect(!composed.isClientBuffer && composed.cover == nil)
        // The next frame may use both planes again.
        #expect(try lane.draw(nil).offer?.cover != nil)
    }

    @Test func gpuDRM_whatNoOverlayShowsIsComposed() throws {
        let without = try makeLane(.graphite)
        try attach(try without.makeBuffer(), in: without)
        try without.commit(isOpaque: true)
        try addCover(to: without)
        #expect(try without.draw(nil).offer?.isClientBuffer == false)

        // Too large to be worth a second plane.
        let lane = try makeLane(.graphite, hasOverlay: true)
        try attach(try lane.makeBuffer(), in: lane)
        try lane.commit(isOpaque: true)
        try addCover(to: lane, at: 2, side: 60)
        #expect(try lane.draw(nil).offer?.isClientBuffer == false)
    }

    /// The pointer no plane shows is drawn over everything, in one image.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aComposedCursorKeepsACoveredClientOffThePlane(_ composing: Composing) throws {
        let lane = try makeLane(composing, hasOverlay: true)
        try attach(try lane.makeBuffer(), in: lane)
        try lane.commit(isOpaque: true)
        try addCover(to: lane)
        let cursor = OutputCursor(
            pixels: Array(repeating: 255, count: 8 * 8 * 4), width: 8, height: 8, x: 4, y: 4,
            generation: 1)
        #expect(try lane.draw(nil, cursor: cursor).offer?.isClientBuffer == false)
    }
}
