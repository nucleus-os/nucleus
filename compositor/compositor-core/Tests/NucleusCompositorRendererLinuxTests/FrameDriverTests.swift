internal import NucleusAppHostProtocols
import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import NucleusTypes
import Testing

@testable import NucleusRenderer

struct RendererTestWakeSink: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

@MainActor
@safe final class TestFrameResourceResolver: FrameResourceResolver {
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

    @Test func presentationRevisionsAreAcknowledgedPerOutput() {
        var ledger = OutputPresentationLedger()
        ledger.attach(1)
        ledger.attach(2)
        #expect(ledger.needsTreeRevision(7, outputID: 1))
        #expect(ledger.needsTreeRevision(7, outputID: 2))
        #expect(ledger.needsResourceGeneration(5, outputID: 1))
        #expect(ledger.needsResourceGeneration(5, outputID: 2))

        ledger.acknowledge(1, treeRevision: 7, lockGeneration: 3, resourceGeneration: 5)
        #expect(!ledger.needsTreeRevision(7, outputID: 1))
        #expect(ledger.needsTreeRevision(7, outputID: 2))
        #expect(!ledger.allPresented([1, 2], treeRevision: 7))
        #expect(!ledger.needsLockGeneration(3, outputID: 1))
        #expect(ledger.needsLockGeneration(3, outputID: 2))
        #expect(!ledger.needsResourceGeneration(5, outputID: 1))
        #expect(ledger.needsResourceGeneration(5, outputID: 2))

        ledger.acknowledge(2, treeRevision: 7, lockGeneration: 3, resourceGeneration: 5)
        #expect(ledger.allPresented([1, 2], treeRevision: 7))
        #expect(!ledger.needsResourceGeneration(5, outputID: 2))
    }

    @Test func retainedDamageTracksOldAndNewPerOutputFootprints() {
        let old = LayerFrameSnapshot(
            rect: PhysicalRect(x: 10, y: 10, width: 20, height: 20),
            visualSignature: 1, structural: false)
        let moved = LayerFrameSnapshot(
            rect: PhysicalRect(x: 30, y: 10, width: 20, height: 20),
            visualSignature: 2, structural: false)

        let initialPlan = FramePlan()
        initialPlan.recordLayerSnapshot(7, old)
        let initial = FrameDriver.planFrameDamage(
            plan: initialPlan, previous: nil, forceFull: false, width: 100, height: 100)
        #expect(initial.full && initial.bounds == PhysicalRect(x: 0, y: 0, width: 100, height: 100))

        let unchanged = FrameDriver.planFrameDamage(
            plan: initialPlan, previous: [7: old], forceFull: false, width: 100, height: 100)
        #expect(!unchanged.full && unchanged.bounds == nil)

        let movedPlan = FramePlan()
        movedPlan.recordLayerSnapshot(7, moved)
        let changed = FrameDriver.planFrameDamage(
            plan: movedPlan, previous: [7: old], forceFull: false, width: 100, height: 100)
        #expect(!changed.full)
        #expect(changed.bounds == PhysicalRect(x: 10, y: 10, width: 40, height: 20))

        let otherOutput = FrameDriver.planFrameDamage(
            plan: initialPlan, previous: [7: old], forceFull: false, width: 200, height: 100)
        #expect(
            otherOutput.bounds == nil, "another output's unchanged snapshot remains independent")
    }

    @Test func acquireWaitsIncludeOnlyClientSurfacesSampledByThePlan() {
        let plan = FramePlan()
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: TextureHandle(raw: 41),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .paint, texture: TextureHandle(raw: 99),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: TextureHandle(raw: 7),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: TextureHandle(raw: 41),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        #expect(plan.resourceSummary.clientSurfaceIDs == [41, 7])
    }

    @Test func textureResolutionKeepsEqualRawHandlesDistinctByRole() {
        let plan = FramePlan()
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: TextureHandle(raw: 1),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .paint, texture: TextureHandle(raw: 1),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))

        let references = plan.resourceSummary.textureReferences
        #expect(references.count == 2)
        #expect(
            Set(references) == [
                PlanTextureReference(
                    role: .content, handle: TextureHandle(raw: 1)),
                PlanTextureReference(
                    role: .paint, handle: TextureHandle(raw: 1)),
            ])
    }

    @Test @MainActor
    func missingTextureIsResolvedOncePerFrame() {
        let plan = FramePlan()
        let reference = PlanTextureReference(
            role: .content,
            handle: TextureHandle(raw: 7))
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

        unsafe FrameDriver.resolveGenericTextures(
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

        _ = unsafe FrameDriver.resolvePaintImages(
            [88, 99],
            outputID: 1,
            resolver: resolver,
            attempted: &attempted,
            resolved: &resolved)
        _ = unsafe FrameDriver.resolvePaintImages(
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
        let plan = FramePlan()
        plan.recordLayerSnapshot(1, changed)
        plan.appendBackdropExecSpec(
            ExecSpec(
                layerId: 2,
                groupId: 2,
                region: PlanRect(x: 40, y: 40, w: 20, h: 20),
                shape: .rect((0, 0, 20, 20)),
                mask: .none))

        let damage = FrameDriver.planFrameDamage(
            plan: plan,
            previous: [1: old],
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
        kind: NucleusRenderModel.LayerKind = .container,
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
        var backdropRoot = Self.layer(1, x: 0, y: 0, w: 200, h: 200)
        backdropRoot.backdropAttachment = BackdropAttachment(
            materialRole: .default, blendingMode: .behindWindow, state: .active,
            appearance: .auto, emphasized: false, mask: .none, shape: .rect((0, 0, 200, 200)))
        var contentChild = Self.layer(2, x: 10, y: 10, w: 100, h: 100)
        contentChild.initialContent = .external(IOSurfaceID(raw: 5))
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
                    handle: TextureHandle(raw: 5))] = source

            var resolveCalls = 0
            let firstRequest = FrameDriver.FramePlanRequest(
                tree: tree,
                target: target,
                frame: FrameInfo(outputId: 1, frameSerial: 1))
            let result = try unsafe requireValue(
                driver.renderFrame(
                    driver.planFrame(firstRequest, resolver: resolver), scanout: scanout,
                    resolver: resolver
                ) { recording, _ in
                    unsafe context.submitAsync(recording, firstRequest.frame.frameSerial)
                },
                "first end-to-end frame failed")
            resolveCalls += resolver.textureCalls.count
            #expect(result.presented)
            #expect(result.submitted)
            _ = driver.producer.drainStats()

            // A second frame reuses the persistent accumulator (no re-create).
            resolver.textureCalls.removeAll()
            let secondRequest = FrameDriver.FramePlanRequest(
                tree: tree,
                target: target,
                frame: FrameInfo(outputId: 1, frameSerial: 2))
            let second = try unsafe requireValue(
                driver.renderFrame(
                    driver.planFrame(secondRequest, resolver: resolver), scanout: scanout,
                    resolver: resolver
                ) { recording, _ in
                    unsafe context.submitAsync(recording, secondRequest.frame.frameSerial)
                },
                "second end-to-end frame failed")
            resolveCalls += resolver.textureCalls.count
            _ = driver.producer.drainStats()

            #expect(resolveCalls == 2)
            #expect(second.presented)
            #expect(second.submitted)
            let submissionsCompleted = unsafe waitForGraphiteSerial(
                context: context,
                serial: secondRequest.frame.frameSerial)
            try requireTrue(
                submissionsCompleted,
                "frame driver submissions did not complete")
        }
    }

    @MainActor private final class PaddedPixels: ClientShmStorage {
        let bytes: [UInt8] = [24, 16, 8, 128, 251, 252, 253, 254, 0, 0, 0, 0, 11, 22, 33, 44]

        func withPixels<T>(_ body: (borrowing Span<UInt8>) -> T) -> T {
            let value = bytes
            return body(value.span)
        }
    }

    @Test @MainActor
    func gpuHeadless_paddedShmSwitchesAlphaWithoutSwappingChannels() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "SHM layout"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context, resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()), "frame driver")
            defer { driver.shutdown() }
            var texture: nucleus.skia.UploadTexture?
            for (i, opaque) in [false, true, false].enumerated() {
                let source = try #require(
                    ClientShmImage(
                        width: 1, height: 2, stride: 8,
                        drmFormat: opaque ? DrmFourcc.xrgb8888 : DrmFourcc.argb8888,
                        retaining: PaddedPixels()))
                let next = try unsafe requireValue(
                    unsafe driver.stageClientUpload(replacing: texture, image: source), "stage")
                unsafe texture = next
                let target = unsafe driver.recorder.makeOffscreenSurface(1, 2, .standard)
                let canvas = unsafe target.getCanvas()
                var clear = nucleus.skia.Color()
                clear.a = 0
                unsafe canvas.clear(clear)
                var rect = nucleus.skia.RectF()
                rect.width = 1
                rect.height = 2
                unsafe canvas.drawImage(next.image(), rect, 1)
                let submitted = unsafe submitGraphiteAndWait(
                    context: context,
                    recording: driver.recorder.snapRecording(), serial: UInt64(i + 1))
                try requireTrue(submitted, "SHM submission")
                let pixels = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: target),
                    "SHM readback")
                #expect(pixels == [8, 16, 24, opaque ? 255 : 128, 0, 0, 0, opaque ? 255 : 0])
            }
        }
    }

    @Test @MainActor
    func gpuHeadless_abandonedUploadPreservesResidentPixels() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "FrameDriver upload rollback"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context,
                    resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }

            let green: [UInt8] = [UInt8](repeating: 0, count: 16).enumerated().map {
                switch $0.offset % 4 {
                case 1, 3: 255
                default: 0
                }
            }
            let texture = try unsafe requireValue(
                unsafe driver.stageClientUpload(
                    replacing: nil,
                    image: ClientShmImage(
                        width: 2, height: 2, drmFormat: DrmFourcc.argb8888, copiedRows: green)!),
                "initial upload failed")
            let image = unsafe texture.image()
            let initialTarget = unsafe driver.recorder.makeOffscreenSurface(2, 2, .standard)
            var rect = nucleus.skia.RectF()
            rect.width = 2
            rect.height = 2
            unsafe initialTarget.getCanvas().drawImage(image, rect, 1)
            let initialResult = unsafe context.submitAsync(
                driver.recorder.snapRecording(), 1)
            try requireTrue(initialResult.isOk(), "initial upload submission failed")
            let initialUploadCompleted =
                unsafe waitForGraphiteSerial(context: context, serial: 1)
            try requireTrue(
                initialUploadCompleted,
                "initial upload did not complete")

            var red = [UInt8](repeating: 0, count: 16)
            for index in stride(from: 0, to: red.count, by: 4) {
                red[index + 2] = 255
                red[index + 3] = 255
            }
            _ = try unsafe requireValue(
                unsafe driver.stageClientUpload(
                    replacing: texture,
                    image: ClientShmImage(
                        width: 2, height: 2, drmFormat: DrmFourcc.argb8888, copiedRows: red)!),
                "replacement upload failed")
            driver.abandonSubmissionScope()

            let verificationTarget =
                unsafe driver.recorder.makeOffscreenSurface(2, 2, .standard)
            unsafe verificationTarget.getCanvas().drawImage(image, rect, 1)
            let verificationResult = unsafe context.submitAsync(
                driver.recorder.snapRecording(), 2)
            try requireTrue(
                verificationResult.isOk(),
                "verification submission failed")
            let verificationCompleted =
                unsafe waitForGraphiteSerial(context: context, serial: 2)
            try requireTrue(
                verificationCompleted,
                "verification submission did not complete")
            let pixels = try requireValue(
                unsafe readGraphiteSurfaceRGBA(
                    context: context,
                    surface: verificationTarget),
                "verification readback failed")
            #expect(Array(pixels.prefix(4)) == [0, 255, 0, 255])
            let completedSubmissionTimingCount =
                unsafe context.completedSubmissionTimingCount()
            #expect(completedSubmissionTimingCount == 0)
        }
    }
}
