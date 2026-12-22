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

    func hasPendingAcquire(forClientSurfaceID surfaceID: UInt64) -> Bool {
        false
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
    func prepare(
        _ request: FramePlanRequest, content: some FrameContentSource,
        colorPipeline: OutputColorPipeline? = nil, cursor: CursorComposition = .init()
    ) -> PreparedFrame {
        synchronize(with: request.snapshot)
        let draft = draft(request, content: content)
        return draft.prepared(
            with: FrameDraft.Facts(
                generations: FrameGenerations(), contentRange: contentRange(of: draft),
                colorPipeline: colorPipeline,
                history: compositionHistory(output: request.target.outputId), cursor: cursor))
    }

    /// Encode and submit `frame`. Nil when it could not be drawn.
    func render(
        _ frame: PreparedFrame, into surface: nucleus.skia.Surface,
        resolver: any FrameResourceResolver,
        submit: (nucleus.skia.Recording, [UInt64]) -> nucleus.skia.SubmissionResult
    ) -> (encoded: EncodedFrame, submitted: Bool)? {
        guard var encoded = unsafe encode(frame, into: surface, resolver: resolver) else {
            return nil
        }
        let result = unsafe self.submit(&encoded, submit)
        return (encoded, result.isOk())
    }
}

// predicate (hardware-independent) + the end-to-end top-level frame — walk →
// pre-resolve → composite → backdrop → present → submit — over a real Graphite
// context in the mandatory headless Graphite lane.
@Suite struct FrameDriverTests {
    @Test func frameDemandPredicate() {
        #expect(!FrameDemand().shouldRenderThisVblank, "demand-idle-false")
        #expect(FrameDemand(continuousActive: true).shouldRenderThisVblank, "demand-continuous")
        #expect(FrameDemand(frameDue: true).shouldRenderThisVblank, "demand-frame-due")
        #expect(FrameDemand(workPlausible: true).shouldRenderThisVblank, "demand-work-plausible")
    }

    @Test func outputRenderGateTreatsCursorAndInitialFrameAsIndependentDemand() {
        #expect(
            !OutputPresentationLedger.shouldRenderOutput(
                hasPendingDamage: false, forced: false,
                wantsPresent: false, needsInitialFrame: false))
        #expect(
            OutputPresentationLedger.shouldRenderOutput(
                hasPendingDamage: false, forced: false,
                wantsPresent: true, needsInitialFrame: false))
        #expect(
            OutputPresentationLedger.shouldRenderOutput(
                hasPendingDamage: false, forced: false,
                wantsPresent: false, needsInitialFrame: true))
    }

    @Test @MainActor func presentationRevisionsAreAcknowledgedPerOutput() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var create = Transaction(contextId: compositorContextId)
        create.created = [LayerCreated(nodeId: 7, kind: .container)]
        try store.ingest(create).get()
        var ledger = OutputPresentationLedger()
        ledger.attach(1)
        ledger.attach(2)
        ledger.publish(store.publish()!)
        #expect(ledger.needsTreeRevision(store.revision, outputID: 1))
        #expect(ledger.needsTreeRevision(store.revision, outputID: 2))
        #expect(ledger.needsResourceGeneration(5, outputID: 1))
        #expect(ledger.needsResourceGeneration(5, outputID: 2))

        ledger.acknowledge(
            ledger.entries[1]?.binding, treeRevision: store.revision, lockGeneration: 3,
            resourceGeneration: 5)
        #expect(!ledger.needsTreeRevision(store.revision, outputID: 1))
        #expect(ledger.needsTreeRevision(store.revision, outputID: 2))
        #expect(!ledger.everyOutputShows(store.revision))
        #expect(!ledger.needsLockGeneration(3, outputID: 1))
        #expect(ledger.needsLockGeneration(3, outputID: 2))
        #expect(!ledger.needsResourceGeneration(5, outputID: 1))
        #expect(ledger.needsResourceGeneration(5, outputID: 2))

        ledger.acknowledge(
            ledger.entries[2]?.binding, treeRevision: store.revision, lockGeneration: 3,
            resourceGeneration: 5)
        #expect(ledger.everyOutputShows(store.revision))
        #expect(!ledger.needsResourceGeneration(5, outputID: 2))
    }

    @Test func retainedDamageTracksOldAndNewPerOutputFootprints() {
        let old = LayerFrameSnapshot(
            rect: PhysicalRect(x: 10, y: 10, width: 20, height: 20),
            visualSignature: 1, structural: false)
        let moved = LayerFrameSnapshot(
            rect: PhysicalRect(x: 30, y: 10, width: 20, height: 20),
            visualSignature: 2, structural: false)

        var initialPlan = FramePlan()
        initialPlan.recordLayerSnapshot(7, old)
        let initial = FrameDamage.plan(
            plan: initialPlan, previous: nil, forceFull: false, width: 100, height: 100)
        #expect(initial.full && initial.bounds == PhysicalRect(x: 0, y: 0, width: 100, height: 100))

        let unchanged = FrameDamage.plan(
            plan: initialPlan, previous: initialPlan.layerSnapshots, forceFull: false, width: 100,
            height: 100)
        #expect(!unchanged.full && unchanged.bounds == nil)

        var movedPlan = FramePlan()
        movedPlan.recordLayerSnapshot(7, moved)
        let changed = FrameDamage.plan(
            plan: movedPlan, previous: initialPlan.layerSnapshots, forceFull: false, width: 100,
            height: 100)
        #expect(!changed.full)
        #expect(changed.bounds == PhysicalRect(x: 10, y: 10, width: 40, height: 20))

        let otherOutput = FrameDamage.plan(
            plan: initialPlan, previous: initialPlan.layerSnapshots, forceFull: false, width: 200,
            height: 100)
        #expect(
            otherOutput.bounds == nil, "another output's unchanged snapshot remains independent")
    }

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

        unsafe FrameTexturePass.resolveGenericTextures(
            summary: plan.resourceSummary,
            resolver: resolver,
            into: &resolved)

        #expect(resolver.textureCalls == [reference])
        let resolvedIsEmpty = unsafe resolved.isEmpty
        #expect(resolvedIsEmpty)
    }

    @Test @MainActor
    func missingPaintImageIsResolvedOnceAcrossPaintRequests() {
        let resolver = TestFrameResourceResolver()
        var attempted: Set<UInt64> = []
        var resolved: [UInt64: nucleus.skia.Image] = unsafe [:]

        _ = unsafe FrameTexturePass.resolvePaintImages(
            [88, 99],
            outputID: 1,
            resolver: resolver,
            attempted: &attempted,
            resolved: &resolved)
        _ = unsafe FrameTexturePass.resolvePaintImages(
            [88],
            outputID: 1,
            resolver: resolver,
            attempted: &attempted,
            resolved: &resolved)

        #expect(resolver.paintImageCalls == [88, 99])
        let resolvedIsEmpty = unsafe resolved.isEmpty
        #expect(resolvedIsEmpty)
    }

    @Test
    func backdropDamageUsesTheFinalResourceSummary() {
        let old = LayerFrameSnapshot(
            rect: PhysicalRect(x: 45, y: 45, width: 2, height: 2),
            visualSignature: 1,
            structural: false)
        let changed = LayerFrameSnapshot(
            rect: old.rect,
            visualSignature: 2,
            structural: false)
        var plan = FramePlan()
        plan.recordLayerSnapshot(1, changed)
        plan.appendBackdropExecSpec(
            ExecSpec(
                layerId: 2,
                groupId: 2,
                region: PlanRect(x: 40, y: 40, w: 20, h: 20),
                shape: .rect((0, 0, 20, 20)),
                mask: .none))

        let damage = FrameDamage.plan(
            plan: plan,
            previous: [LayerAppearance(layer: 1): old],
            forceFull: false,
            width: 100,
            height: 100)

        #expect(
            damage.bounds
                == PhysicalRect(
                    x: 40,
                    y: 40,
                    width: 20,
                    height: 20))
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
            scale: 1, fractionalScale: 2, overlayUsableArea: UsableArea())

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
            let firstRequest = FrameDriver.FramePlanRequest(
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
            _ = driver.producer.drainStats()

            // A second frame reuses the persistent accumulator (no re-create).
            resolver.textureCalls.removeAll()
            let secondRequest = FrameDriver.FramePlanRequest(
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
            _ = driver.producer.drainStats()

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
