import FrameExecution
@testable import FramePlanning
import NucleusComposition
import NucleusGraphics
internal import NucleusRendering
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

struct RendererTestWakeSink: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

@safe final class TestFrameResourceResolver: FrameResourceResolver, FrameContentSource {
    var paintContents: [PaintContentHandle: PaintContentStore.Content] = [:]
    var paintImages: [UInt64: nucleus.skia.Image] = unsafe [:]
    var textures: [PlanTextureReference: nucleus.skia.Image] = unsafe [:]
    var paintImageCalls: [UInt64] = []
    var textureCalls: [PlanTextureReference] = []
    var pendingAcquires: Set<UInt64> = []

    func hasPendingAcquire(forClientSurfaceID surfaceID: UInt64) -> Bool {
        pendingAcquires.contains(surfaceID)
    }

    func paintContent(
        for handle: PaintContentHandle
    ) -> PaintContentStore.Content? {
        paintContents[handle]
    }

    func runtimeEffect(for handle: UInt64) -> RuntimeEffectSource? { nil }

    func paintImage(
        for handle: UInt64,
        outputID: UInt64
    ) -> nucleus.skia.Image? {
        paintImageCalls.append(handle)
        return unsafe paintImages[handle]
    }

    func texture(
        for reference: PlanTextureReference
    ) -> nucleus.skia.Image? {
        textureCalls.append(reference)
        return unsafe textures[reference]
    }
}

/// The steps a render core takes for one frame, over a driver alone.
extension FrameDriver {
    /// `scene` follows the snapshots of every frame it is given for. Without
    /// one, the snapshot is compiled from nothing.
    func prepare(
        _ request: FramePlanRequest, content: some FrameContentSource,
        colorPipeline: OutputColorPipeline? = nil, cursor: CursorComposition = .init(),
        copies: [UInt64] = [], targetHoldsComposition: Bool = false,
        generations: FrameGenerations = FrameGenerations(),
        scene: CompiledScene = CompiledScene()
    ) -> PreparedFrame {
        scene.update(request.snapshot, paints: resourceHost.paintContents)
        updateImages(of: scene)
        var request = request
        request.history = compositionHistory(outputID: request.target.outputId)
        request.cursor = cursor
        let draft = FrameDraft(request, scene: scene.view, content: content)
        return draft.prepared(
            with: FrameDraft.Facts(
                generations: generations, contentRange: contentRange(of: draft),
                colorPipeline: colorPipeline, copies: copies,
                targetHoldsComposition: targetHoldsComposition))
    }

    /// Encode and submit `frame`, whose passes must keep every rule of their
    /// graph and scene. Nil when it could not be drawn.
    func render(
        _ frame: PreparedFrame, into surface: nucleus.skia.Surface,
        resolver: any FrameResourceResolver, finalPassTarget: FinalPassHistory.Target? = nil,
        copies: [FrameCopyTarget] = [],
        submit: (nucleus.skia.Recording, [UInt64]) -> nucleus.skia.SubmissionResult
    ) -> (encoded: EncodedFrame, submitted: Bool)? {
        guard
            var encoded = unsafe encode(
                frame, into: surface, resolver: resolver, finalPassTarget: finalPassTarget,
                copies: copies)
        else {
            return nil
        }
        #expect(encoded.graph.violation == nil)
        #expect(
            encoded.scene.composition.violation(in: frame.plan, paints: frame.content.paints)
                == nil)
        #expect(
            encoded.scene.group?.materialize.violation(
                in: frame.plan, paints: frame.content.paints) == nil)
        let result = unsafe self.submit(&encoded, as: frame.plan.frame.frameSerial, submit)
        return (encoded, result.isOk())
    }
}

/// The end-to-end frame (walk, resolve, composite, filter, present and submit)
/// over a real Graphite context in the headless lane.
@Suite struct FrameDriverTests {
    @Test func acquireWaitsIncludeOnlyClientSurfacesSampledByThePlan() {
        var plan = FramePlan()
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: PlanTextureHandle(raw: 41),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .paint, texture: PlanTextureHandle(raw: 99),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: PlanTextureHandle(raw: 7),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: PlanTextureHandle(raw: 41),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        #expect(plan.resourceSummary.clientSurfaceIDs == [41, 7])
    }

    @Test func textureResolutionKeepsEqualRawHandlesDistinctByRole() {
        var plan = FramePlan()
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: PlanTextureHandle(raw: 1),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .paint, texture: PlanTextureHandle(raw: 1),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))

        let references = plan.resourceSummary.textureReferences
        #expect(references.count == 2)
        #expect(
            Set(references) == [
                PlanTextureReference(
                    role: .content, handle: PlanTextureHandle(raw: 1)),
                PlanTextureReference(
                    role: .paint, handle: PlanTextureHandle(raw: 1)),
            ])
    }

    @Test @MainActor
    func missingTextureIsResolvedOncePerFrame() {
        var plan = FramePlan()
        let reference = PlanTextureReference(
            role: .content,
            handle: PlanTextureHandle(raw: 7))
        for layerID in 1...3 {
            plan.appendTextureQuad(
                TextureQuad(
                    layerId: UInt64(layerID),
                    role: reference.role,
                    texture: reference.handle,
                    dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                    src: PlanRect(x: 0, y: 0, w: 10, h: 10),
                    alpha: 1))
        }
        let resolver = TestFrameResourceResolver()
        var resolved: [PlanTextureReference: nucleus.skia.Image] = unsafe [:]

        unsafe FrameTexturePass.resolveImports(
            FrameComposition(
                plan, output: RegionRect(x: 0, y: 0, width: 10, height: 10), repair: nil
            ).imports,
            resolver: resolver,
            into: &resolved)

        #expect(resolver.textureCalls == [reference])
        let resolvedIsEmpty = unsafe resolved.isEmpty
        #expect(resolvedIsEmpty)
    }

    static func layer(
        _ id: UInt64,
        kind: RenderModel.LayerKind = .container,
        x: Float, y: Float, w: Float, h: Float
    ) -> LayerCreated {
        LayerCreated(
            nodeId: id,
            kind: kind,
            position: Point2D(x: x, y: y),
            anchorPoint: Point2D(x: 0, y: 0),
            bounds: Bounds(w: w, h: h))
    }

    /// What each pass of `graph` does, in order.
    private nonisolated static func order(of graph: FrameGraph) -> [String] {
        graph.passes.map { pass in
            switch pass.work {
            case .scene(.clear): "clear"
            case .scene(.restore): "restore"
            case .scene(.draw(let pieces)): "draw \(pieces.map(\.operation))"
            case .scene(.filter(let filtering)): "filter \(filtering.material.operation)"
            case .scene(.backdrop(let backdrop)): "backdrop \(backdrop.operation)"
            case .blur(let step, of: _): "blur \(step)"
            case .spread(let step, of: _): "spread \(step.kind)"
            case .copy: "copy"
            case .scale: "scale"
            case .blendPointer: "pointer"
            case .convert: "convert"
            }
        }
    }

    /// A composition the device has no room for is refused before anything is
    /// submitted. The driver still draws one that fits.
    @Test @MainActor
    func gpuHeadless_aFrameWithoutRoomIsRefused() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var fill = Self.layer(1, x: 0, y: 0, w: 128, h: 128)
        fill.visualStyle = VisualStyle(backgroundColor: Color(0.2, 0.4, 0.6, 1))
        var setup = Transaction(contextId: compositorContextId)
        setup.created = [fill]
        setup.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: .max)]
        try store.ingest(setup).get()
        let snapshot = try requireValue(store.publish(), "no scene")
        let room = CompositionFormat(width: 64, height: 64, range: .standard).bytes
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "Refused frame"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context, resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink(), limits: .init(budget: room, ceiling: room)),
                "no frame driver")
            defer { driver.shutdown() }
            var serial: UInt64 = 0
            func draw(side: UInt32) throws -> [UInt8]? {
                serial += 1
                let target = RenderTargetAssembly.make(
                    .init(
                        outputId: 1,
                        logicalRect: .init(width: Double(side), height: Double(side)),
                        pixelSize: .init(width: side, height: side), fractionalScale: 1))
                let surface = unsafe driver.recorder.makeOffscreenSurface(
                    Int32(side), Int32(side), .standard)
                let resolver = TestFrameResourceResolver()
                let frame = driver.prepare(
                    FramePlanRequest(
                        snapshot: snapshot, damage: snapshot.damage, target: target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial, fullDamage: true)),
                    content: resolver)
                guard
                    let drawn = unsafe driver.render(
                        frame, into: surface, resolver: resolver,
                        submit: { recording, _ in unsafe context.submitAsync(recording, serial) })
                else { return nil }
                #expect(drawn.submitted)
                try requireTrue(
                    unsafe waitForGraphiteSerial(context: context, serial: serial),
                    "the frame did not complete")
                return try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "no readback")
            }
            #expect(try draw(side: 128) == nil)
            #expect(driver.stores.storage.takenBytes == 0 && driver.stores.storage.refusals == 1)
            let pixels = try draw(side: 64)
            #expect(
                pixels == [[UInt8]](repeating: [51, 102, 153, 255], count: 64 * 64).flatMap { $0 })
            #expect(driver.stores.storage.takenBytes == room)
        }
    }

    @Test @MainActor
    func gpuHeadless_endToEndFrame() throws {
        // Build a tree: a backdrop root with an external-content child + a paint
        // content layer.
        var tree = LayerTree()
        var publication = RenderPublication()
        var backdropRoot = Self.layer(1, x: 0, y: 0, w: 200, h: 200)
        backdropRoot.backdropAttachment = BackdropAttachment(
            materialRole: .default, blendingMode: .behindWindow, state: .active,
            appearance: .auto, emphasized: false, mask: .none, shape: .rect((0, 0, 200, 200)))
        var contentChild = Self.layer(2, x: 10, y: 10, w: 100, h: 100)
        contentChild.initialContent = .external(ClientSurfaceID(raw: 5))
        var painted = Self.layer(3, x: 120, y: 20, w: 80, h: 80)
        painted.initialContent = .paint(PaintContentHandle(raw: 9))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [backdropRoot, contentChild, painted]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
            LayerInserted(nodeId: 3, parentId: 0, index: 1),
        ]
        guard
            case .success = TransactionApplier.apply(
                transaction,
                to: &tree)
        else {
            Issue.record("end-to-end frame tree setup was rejected")
            return
        }

        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(x: 0, y: 0, width: 200, height: 200),
            pixelSize: PixelSize(width: 400, height: 400),
            scale: 1, fractionalScale: 2, overlayUsableArea: UsableArea(),
            materialBlur: DualKawase(levels: 2, offset: 3))

        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "FrameDriverTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context,
                    resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }

            // A small green source image stands in for resolved content.
            var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
            for i in 0..<(16 * 16) {
                pixels[i * 4 + 1] = 255
                pixels[i * 4 + 3] = 255
            }
            let decodedSource = nucleus.skia.makeRasterImageRGBA(
                16, 16, pixels.span)
            let source = unsafe driver.recorder.makeTextureImage(decodedSource)

            let scanout = unsafe driver.recorder.makeOffscreenSurface(400, 400, .standard)

            let resolver = TestFrameResourceResolver()
            resolver.paintContents[PaintContentHandle(raw: 9)] =
                PaintContentStore.Content(
                    commands: [
                        PaintCommand(
                            kind: .rect, x: 0, y: 0, w: 80, h: 80,
                            color: Color(r: 0.8, g: 0.1, b: 0.1, a: 1)),
                        PaintCommand(
                            kind: .image, x: 8, y: 8, w: 16, h: 16,
                            imageHandle: 88),
                    ], width: 80, height: 80)
            unsafe resolver.paintImages[88] = source
            unsafe resolver.textures[
                PlanTextureReference(
                    role: .content,
                    handle: PlanTextureHandle(raw: 5))] = source

            var resolveCalls = 0
            let snapshot = publication.publish(&tree, revision: 1)
            let firstRequest = FramePlanRequest(
                snapshot: snapshot, damage: snapshot.damage,
                target: target,
                frame: FrameInfo(outputId: 1, frameSerial: 1))
            let result = try unsafe requireValue(
                driver.render(
                    driver.prepare(firstRequest, content: resolver), into: scanout,
                    resolver: resolver
                ) { recording, _ in
                    unsafe context.submitAsync(recording, firstRequest.frame.frameSerial)
                },
                "first end-to-end frame failed")
            resolveCalls += resolver.textureCalls.count
            #expect(result.submitted)
            // The frame looks up what its graph names: the image a painting
            // draws no less than what its passes sample.
            #expect(result.encoded.graph.images == [88])
            #expect(resolver.paintImageCalls == [88])
            // The same in a process that records a trace.
            #expect(
                Self.order(of: result.encoded.graph) == [
                    // A display that shows a point as two pixels takes three
                    // levels, which are six steps with the last.
                    "clear", "blur 0", "blur 1", "blur 2", "blur 3", "blur 4", "backdrop 0",
                    "draw [1, 2]", "copy",
                ])

            // A second frame reuses the persistent accumulator (no re-create).
            resolver.textureCalls.removeAll()
            let secondRequest = FramePlanRequest(
                snapshot: snapshot,
                target: target,
                frame: FrameInfo(outputId: 1, frameSerial: 2))
            let second = try unsafe requireValue(
                driver.render(
                    driver.prepare(secondRequest, content: resolver), into: scanout,
                    resolver: resolver
                ) { recording, _ in
                    unsafe context.submitAsync(recording, secondRequest.frame.frameSerial)
                },
                "second end-to-end frame failed")
            resolveCalls += resolver.textureCalls.count

            #expect(resolveCalls == 2)
            #expect(second.submitted)
            let submissionsCompleted = unsafe waitForGraphiteSerial(
                context: context,
                serial: secondRequest.frame.frameSerial)
            try requireTrue(
                submissionsCompleted,
                "frame driver submissions did not complete")
        }
    }
}
