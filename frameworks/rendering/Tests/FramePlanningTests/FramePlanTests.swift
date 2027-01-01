import RenderModel
import Testing

@testable import FramePlanning

// ops, counters, inline backdrop commands) and the pure plan-command lowering (textured quad native vs fill
// sizing, source-rect basis, opaque coverage, rounded clip mask).
// Hardware-independent.
@Suite struct FramePlanTests {
    static func target() -> RenderTarget {
        RenderTarget(
            outputId: 1, logicalRect: LogicalRect(x: 0, y: 0, width: 200, height: 200),
            pixelSize: PixelSize(width: 400, height: 400), scale: 1, fractionalScale: 2,
            overlayUsableArea: UsableArea())
    }

    static func input(layerRect: LogicalRect, bounds: Bounds, clip: ClipState = .none) -> LayerInput
    {
        LayerInput(
            layerId: 1, layer: Layer(id: 1, kind: .container), bounds: bounds,
            parentMatrix: M44.identity, worldMatrix: M44.identity, clip: clip,
            layerRect: layerRect, visibleRect: layerRect, combinedOpacity: 1)
    }

    @Test func planContainerOps() {
        var plan = FramePlan()
        plan.appendTextureQuad(
            TextureQuad(
                texture: PlanTextureHandle(raw: 1),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendFillQuad(FillQuad(dst: PlanRect(x: 0, y: 0, w: 5, h: 5), color: (1, 0, 0, 1)))
        #expect(plan.ops.count == 2, "ops-count")
        #expect(plan.counters.textureQuads == 1 && plan.counters.fillQuads == 1, "counters")
        if case .textureQuad = plan.ops[0] {
            #expect(true, "op-order")
        } else {
            #expect(Bool(false), "op-order")
        }
    }

    @Test func clearBackdropIncludesNeighboringPixelsInDamage() {
        var plan = FramePlan(FrameInfo(width: 200, height: 160))
        let region = PlanRect(x: 30, y: 40, w: 60, h: 80)
        let spec = ExecSpec(
            clearBlurSigma: 4, layerId: 1, groupId: 0, blendingMode: .withinWindow,
            region: region, shape: .rect((30, 40, 60, 80)), mask: .none)
        plan.appendBackdropExecSpec(spec)
        #expect(
            plan.resourceSummary.backdrops == [
                BackdropDependency(
                    operation: 0, reads: RegionRect(x: 16, y: 26, width: 88, height: 108),
                    writes: RegionRect(x: 30, y: 40, width: 60, height: 80),
                    clear: GaussianBlur(sigma: 4))
            ])
        // One that is off reads nothing, and neither does one beside the output
        // or one too narrow to change anything.
        var sharp = spec
        sharp.clearBlurSigma = 0
        plan.appendBackdropExecSpec(sharp)
        var off = spec
        off.enabled = false
        plan.appendBackdropExecSpec(off)
        var beside = spec
        beside.region.x = 200
        plan.appendBackdropExecSpec(beside)
        #expect(plan.resourceSummary.backdrops.count == 1)
    }

    @Test func backdropCommandsPreserveInsertionOrder() {
        var plan = FramePlan()
        func spec(_ layer: UInt64, z: Int32) -> ExecSpec {
            ExecSpec(
                layerId: layer, zBand: z, groupId: 1, region: PlanRect(x: 0, y: 0, w: 10, h: 10),
                shape: .rect((0, 0, 10, 10)), mask: .none)
        }
        plan.appendBackdropExecSpec(spec(5, z: 4))
        plan.appendBackdropExecSpec(spec(6, z: 2))
        plan.appendBackdropExecSpec(spec(7, z: 4))
        let backdropLayers = plan.ops.compactMap { op -> UInt64? in
            if case .backdrop(let command) = op { return command.layerId }
            return nil
        }
        #expect(backdropLayers == [5, 6, 7], "backdrop-insertion-order")
        #expect(plan.backdropDrawCount() == 3, "backdrop-draw-count")
    }

    @Test func backdropRemainsBetweenUnderlyingContentAndChrome() {
        var plan = FramePlan()
        plan.appendFillQuad(
            FillQuad(
                dst: PlanRect(x: 0, y: 0, w: 100, h: 100), color: (0, 0, 0, 1)))
        plan.appendBackdropExecSpec(
            ExecSpec(
                layerId: 2, groupId: 1,
                region: PlanRect(x: 0, y: 0, w: 100, h: 40),
                shape: .rect((0, 0, 100, 40)), mask: .none))
        plan.appendTextureQuad(
            TextureQuad(
                layerId: 3, role: .paint, texture: PlanTextureHandle(raw: 9),
                dst: PlanRect(x: 8, y: 8, w: 72, h: 28),
                src: PlanRect(x: 0, y: 0, w: 108, h: 42), alpha: 1))
        #expect(plan.ops.count == 3)
        if case .fillQuad = plan.ops[0] {} else { #expect(Bool(false)) }
        if case .backdrop = plan.ops[1] {} else { #expect(Bool(false)) }
        if case .textureQuad = plan.ops[2] {} else { #expect(Bool(false)) }
    }

    @Test func opaqueCoverageCullsOnlyFullyHiddenDraws() {
        var plan = FramePlan()
        let rect = PlanRect(x: 0, y: 0, w: 100, h: 100)
        plan.appendTextureQuad(
            TextureQuad(
                layerId: 1, role: .content, texture: PlanTextureHandle(raw: 1),
                dst: rect, src: rect, alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                layerId: 2, role: .content, texture: PlanTextureHandle(raw: 2),
                dst: rect, src: rect, alpha: 1, opaqueRect: rect))
        plan.cullOccludedOps()
        #expect(plan.ops.count == 1)
        #expect(plan.resourceSummary.clientSurfaceIDs == [2])
        #expect(plan.clientDraws.map(\.operation) == [0])
        #expect(plan.resourceSummary.textureReferences.map(\.handle.raw) == [2])
        if case .textureQuad(let quad) = plan.ops[0] {
            #expect(quad.layerId == 2)
        } else {
            #expect(Bool(false))
        }

        var fractional = FramePlan()
        fractional.appendTextureQuad(
            TextureQuad(
                layerId: 1, role: .content, texture: PlanTextureHandle(raw: 1),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: rect, alpha: 1))
        fractional.appendTextureQuad(
            TextureQuad(
                layerId: 2, role: .content, texture: PlanTextureHandle(raw: 2),
                dst: rect, src: rect, alpha: 1,
                opaqueRect: PlanRect(x: 0.2, y: 0.2, w: 9.6, h: 9.6)))
        fractional.cullOccludedOps()
        #expect(fractional.ops.count == 2, "inward opaque rounding must not over-cull")
        #expect(fractional.clientDraws.map(\.operation) == [0, 1])
        #expect(fractional.work.copied == 0)

        var rounded = FramePlan()
        rounded.appendTextureQuad(
            TextureQuad(
                layerId: 1, role: .content, texture: PlanTextureHandle(raw: 1),
                dst: rect, src: rect, alpha: 1))
        rounded.appendFillQuad(
            FillQuad(
                dst: rect, color: (0, 0, 0, 1), blendMode: .src,
                maskRRect: RRectMask(rect: rect, radii: (8, 8, 8, 8))))
        rounded.cullOccludedOps()
        #expect(rounded.ops.count == 2, "rounded opaque draws do not cover their corner pixels")
    }

    /// Whether a layer's background or its content is what is opaque, round
    /// corners cost it only the strips beside them.
    @Test func aRoundedBackgroundHidesWhatLiesUnderItsMiddle() {
        let window = PlanRect(x: 10, y: 10, w: 300, h: 200)
        func background(_ dst: PlanRect, opacity: Float = 1) -> VisualStyleQuad {
            VisualStyleQuad(
                dst: dst, backgroundColor: (0.1, 0.1, 0.1, opacity), borderWidths: (0, 0, 0, 0),
                borderTopColor: (0, 0, 0, 0), borderRightColor: (0, 0, 0, 0),
                borderBottomColor: (0, 0, 0, 0), borderLeftColor: (0, 0, 0, 0),
                cornerRadii: (20, 8, 12, 4), alpha: 1)
        }
        let middle = RegionRect(x: 31, y: 11, width: 266, height: 198)
        #expect(PlanOp.visualStyle(background(window)).opaqueArea == middle)
        #expect(
            PlanOp.fillQuad(
                FillQuad(
                    dst: window, color: (0, 0, 0, 1),
                    maskRRect: RRectMask(rect: window, radii: (20, 8, 12, 4)))
            ).opaqueArea == middle)
        #expect(PlanOp.visualStyle(background(window, opacity: 0.5)).opaqueArea == nil)
        // Going around so few pixels costs more than drawing them.
        let chip = PlanRect(x: 0, y: 0, w: 60, h: 40)
        #expect(PlanOp.visualStyle(background(chip)).opaqueArea == nil)

        var plan = FramePlan()
        for (layer, x) in [(UInt64(1), Float(12)), (2, 100)] {
            let dst = PlanRect(x: x, y: 12, w: 40, h: 40)
            plan.appendTextureQuad(
                TextureQuad(
                    layerId: layer, role: .content, texture: PlanTextureHandle(raw: layer),
                    dst: dst, src: dst, alpha: 1))
        }
        plan.appendVisualStyle(background(window))
        plan.cullOccludedOps()
        // The first shows beside the corner.
        #expect(plan.resourceSummary.clientSurfaceIDs == [1])
        #expect(plan.ops.count == 2)
    }

    /// A layer that is painted anew casts the shadow it did before.
    @Test func newPaintLeavesTheShadowAlone() {
        func drawn(_ painting: UInt64, blur: Float = 6) -> FramePlan {
            var plan = FramePlan(FrameInfo(width: 400, height: 400))
            plan.beginAppearance(of: 1, content: .all)
            let dst = PlanRect(x: 100, y: 100, w: 80, h: 60)
            plan.appendShadowQuad(
                ShadowQuad(shape: dst, blurSigma: blur, color: (0, 0, 0, 0.5)))
            plan.appendTextureQuad(
                TextureQuad(
                    layerId: 1, role: .paint, texture: PlanTextureHandle(raw: painting), dst: dst,
                    src: nil, alpha: 1))
            plan.cullOccludedOps()
            return plan
        }
        let before = drawn(1)
        #expect(
            drawn(2).damage(since: before.drawn, preservesContents: true).repair
                == Region(RegionRect(x: 100, y: 100, width: 80, height: 60)))
        // Another shadow is drawn wherever either falls.
        #expect(
            drawn(2, blur: 10).damage(since: before.drawn, preservesContents: true).repair
                == Region(RegionRect(x: 70, y: 70, width: 140, height: 120)))
    }

    /// Occlusion moves operations, and each backdrop still reads exactly
    /// those that remain before it.
    @Test func backdropsSampleThePrefixDrawnBeforeThem() {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        func fill(_ x: Float, _ width: Float) {
            plan.appendFillQuad(
                FillQuad(
                    dst: PlanRect(x: x, y: 0, w: width, h: 100), color: (0, 0, 0, 1),
                    blendMode: .src))
        }
        func backdrop(_ layer: UInt64, _ x: Float) {
            plan.appendBackdropExecSpec(
                ExecSpec(
                    layerId: layer, groupId: layer, region: PlanRect(x: x, y: 0, w: 20, h: 20),
                    shape: .rect((x, 0, 20, 20)), mask: .none))
        }
        fill(0, 10)  // Covered by the next fill, so it is never drawn.
        fill(0, 50)
        backdrop(1, 0)
        fill(60, 10)
        backdrop(2, 50)
        #expect(plan.resourceSummary.backdrops.map(\.prefix) == [0..<2, 0..<4])
        plan.cullOccludedOps()
        #expect(plan.ops.count == 4)
        #expect(plan.resourceSummary.backdrops.map(\.prefix) == [0..<1, 0..<3])
        for dependency in plan.resourceSummary.backdrops {
            guard case .backdrop = plan.ops[dependency.operation] else {
                Issue.record("operation \(dependency.operation) is not a backdrop")
                continue
            }
        }
    }

    /// A window's glass samples what lies behind the window, whatever the window
    /// draws before it. Two panes of it share that.
    @Test func aWindowsGlassSamplesWhatLiesBehindTheWindow() throws {
        var plan = Self.windowPlan { plan in
            Self.show(1, 0, 60, in: &plan)
            plan.beginWindow(of: 2)
            Self.show(2, 5, 40, in: &plan)
            Self.glass(3, 10, in: &plan)
            Self.show(4, 10, 5, in: &plan)
            Self.glass(5, 20, in: &plan)
            Self.glass(6, 20, clear: 2, in: &plan)
            plan.endWindow(in: nil)
            Self.glass(7, 30, in: &plan)
        }
        func prefixes() -> [Range<Int>] { plan.resourceSummary.backdrops.map(\.prefix) }
        // The clear blur samples what it is drawn over, as does glass of no
        // window.
        #expect(prefixes() == [0..<1, 0..<1, 0..<5, 0..<6])
        plan.cullOccludedOps()
        #expect(prefixes() == [0..<1, 0..<1, 0..<5, 0..<6])
        let placed = plan.placedBackdrops
        #expect(placed.map(\.order) == [2, 4, 5, 6])
        #expect(placed.map(\.source) == [1, 1, 5, 6])
        #expect(placed.map { $0.window?.layer } == [2, 2, nil, nil])
    }

    /// Glass that asks for what its own window draws gets that, and so does
    /// glass above it, as an image can hold what only one of them filters at a
    /// time. Hiding the first changes nothing about the second.
    @Test func glassOverGlassWithinItsWindowSamplesThatToo() {
        func plan(hidesFirst: Bool) -> FramePlan {
            var plan = Self.windowPlan { plan in
                Self.show(1, 0, 60, in: &plan)
                plan.beginWindow(of: 2)
                Self.show(2, 5, 40, in: &plan)
                Self.glass(3, 10, within: true, in: &plan)
                if hidesFirst { Self.show(4, 5, 40, solid: true, in: &plan) }
                Self.glass(5, 44, in: &plan)
            }
            #expect(plan.resourceSummary.backdrops.last?.source == plan.ops.count - 1)
            plan.cullOccludedOps()
            return plan
        }
        let shown = plan(hidesFirst: false)
        #expect(shown.resourceSummary.backdrops.map(\.source) == [2, 3])
        let hidden = plan(hidesFirst: true)
        #expect(hidden.resourceSummary.backdrops.map(\.source) == [hidden.ops.count - 1])
    }

    /// The stationary stack goes on over a backdrop that stands still with all
    /// it samples. Where the glass of a window is not part of it, nothing of
    /// the window is, also where a clear blur of the window comes first.
    @Test func theStationaryStackHoldsAWindowWithItsGlassOrNotAtAll() throws {
        /// The layers below the split when `moving` is the first that changed.
        func stack(clear: Bool = false, moving: UInt64) throws -> [UInt64] {
            var plan = Self.windowPlan { plan in
                Self.show(1, 0, 60, in: &plan)
                plan.beginWindow(of: 2)
                Self.show(2, 5, 40, in: &plan)
                if clear { Self.glass(3, 10, clear: 2, in: &plan) }
                Self.glass(4, 20, in: &plan)
                // What the glass holds, such as the buttons of a title bar.
                plan.beginAppearance(of: 5)
                plan.appendTextureQuad(
                    TextureQuad(
                        layerId: 5, role: .paint, texture: PlanTextureHandle(raw: 7),
                        dst: PlanRect(x: 21, y: 2, w: 4, h: 4), src: nil, alpha: 1,
                        foregroundVibrancy: .init(backdropGroupId: 4, variant: .light)))
                Self.show(6, 5, 40, in: &plan)
            }
            plan.cullOccludedOps()
            let same = plan.drawn.filter { $0.key.layer < moving }
            return try #require(plan.stationaryPrefix(since: same)).layers.map(\.layer)
        }
        #expect(try stack(moving: 6) == [1, 2, 4, 5])
        #expect(try stack(moving: 5) == [1, 2, 4])
        #expect(try stack(clear: true, moving: 5) == [1, 2, 3, 4])
        #expect(try stack(moving: 4) == [1])
        #expect(try stack(clear: true, moving: 4) == [1])
        #expect(try stack(moving: 2) == [1])
    }

    /// Popups sample the window they open over.
    @Test func aWindowInsideAnotherSamplesThatOne() {
        let plan = Self.windowPlan { plan in
            Self.show(1, 0, 60, in: &plan)
            plan.beginWindow(of: 2)
            Self.show(2, 5, 40, in: &plan)
            let outer = plan.window
            plan.beginWindow(of: 3)
            Self.show(4, 8, 20, in: &plan)
            Self.glass(5, 10, in: &plan)
            plan.endWindow(in: outer)
            Self.show(6, 8, 4, in: &plan)
        }
        #expect(plan.resourceSummary.backdrops.map(\.prefix) == [0..<2])
        #expect(plan.window == LayerAppearance(layer: 2))
    }

    /// What a window hides of the scene behind it stays where its glass
    /// samples that, and only there.
    @Test func whatAWindowsGlassSamplesIsNotCulled() {
        /// The layers that still draw.
        func layers(glass: Bool) -> Set<UInt64> {
            var plan = Self.windowPlan { plan in
                Self.show(1, 10, 20, in: &plan)
                plan.beginWindow(of: 2)
                Self.show(2, 12, 6, in: &plan)
                Self.show(3, 0, 60, solid: true, in: &plan)
                if glass { Self.glass(4, 10, in: &plan) }
            }
            plan.cullOccludedOps()
            return Set(plan.drawn.keys.map(\.layer))
        }
        #expect(layers(glass: false) == [3])
        // The window's own hidden layer is not part of what it samples.
        #expect(layers(glass: true) == [1, 3, 4])
    }

    private static func windowPlan(_ draw: (inout FramePlan) -> Void) -> FramePlan {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        draw(&plan)
        return plan
    }

    private static func show(
        _ layer: UInt64, _ x: Float, _ width: Float, solid: Bool = false, in plan: inout FramePlan
    ) {
        plan.beginAppearance(of: layer)
        plan.appendFillQuad(
            FillQuad(
                dst: PlanRect(x: x, y: 0, w: width, h: 100),
                color: (0, 0, 0, solid ? 1 : 0.5), blendMode: solid ? .src : .srcOver))
    }

    private static func glass(
        _ layer: UInt64, _ x: Float, clear: Float? = nil, within: Bool = false,
        in plan: inout FramePlan
    ) {
        plan.beginAppearance(of: layer)
        plan.appendBackdropExecSpec(
            ExecSpec(
                clearBlurSigma: clear, layerId: layer, groupId: layer,
                blendingMode: within ? .withinWindow : .behindWindow,
                region: PlanRect(x: x, y: 0, w: 8, h: 20), shape: .rect((x, 0, 8, 20)),
                mask: .none))
    }

    /// A finished plan is a value: building on a copy leaves it as it was.
    @Test func aPlanDoesNotChangeWithItsCopies() {
        var plan = FramePlan()
        let rect = PlanRect(x: 0, y: 0, w: 10, h: 10)
        plan.appendFillQuad(FillQuad(dst: rect, color: (1, 0, 0, 1)))
        let finished = plan
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: PlanTextureHandle(raw: 3), dst: rect, src: rect, alpha: 1))
        #expect(finished.ops.count == 1 && plan.ops.count == 2)
        #expect(finished.resourceSummary.clientSurfaceIDs.isEmpty)
    }

    @Test func lowerTextureQuadNative() {
        // identity (native) mapping with a 2× buffer.
        let content = TextureContent(
            texture: PlanTextureHandle(raw: 1), kind: .waylandExternal, role: .content,
            srcWidth: 200, srcHeight: 100, logicalSize: Bounds(w: 100, h: 50),
            opaqueFullSurface: true)
        let quad = lowerTextureQuad(
            Self.target(),
            Self.input(
                layerRect: LogicalRect(x: 0, y: 0, width: 100, height: 50),
                bounds: Bounds(w: 100, h: 50)), content)!
        #expect(quad.dst == PlanRect(x: 0, y: 0, w: 200, h: 100), "native-dst")
        #expect(quad.src == PlanRect(x: 0, y: 0, w: 200, h: 100), "native-src")
        #expect(quad.opaqueRect == quad.dst, "native-opaque")
        #expect(quad.maskRRect == nil && quad.role == .content, "native-mask-role")
    }

    @Test func onlyTheInteriorOfAnOpaqueRoundedWindowHidesOtherDraws() throws {
        let rect = LogicalRect(x: 0, y: 0, width: 100, height: 50)
        var input = Self.input(
            layerRect: rect, bounds: Bounds(w: 100, h: 50),
            clip: .rect(RoundedClip(rect: rect, radii: (5, 8, 4, 6))))
        let content = TextureContent(
            texture: PlanTextureHandle(raw: 1), kind: .waylandExternal, role: .content,
            srcWidth: 200, srcHeight: 100, logicalSize: input.bounds, opaqueFullSurface: true)
        let quad = try #require(lowerTextureQuad(Self.target(), input, content))
        #expect(quad.opaqueRect == PlanRect(x: 13, y: 1, w: 170, h: 98))
        #expect(quad.maskRRect != nil)
        input.combinedOpacity = 0.999
        #expect(lowerTextureQuad(Self.target(), input, content)?.opaqueRect == nil)
    }

    @Test func lowerTextureQuadScaled() {
        // a scaled layer fills its rect; source basis = rendered.
        let content = TextureContent(
            texture: PlanTextureHandle(raw: 1), kind: .waylandExternal, role: .content,
            srcWidth: 200, srcHeight: 100, logicalSize: Bounds(w: 100, h: 50))
        let quad = lowerTextureQuad(
            Self.target(),
            Self.input(
                layerRect: LogicalRect(x: 0, y: 0, width: 200, height: 100),
                bounds: Bounds(w: 100, h: 50)), content)!
        #expect(quad.dst == PlanRect(x: 0, y: 0, w: 400, h: 200), "scaled-dst")
        #expect(quad.src == PlanRect(x: 0, y: 0, w: 200, h: 100), "scaled-src")
        #expect(quad.opaqueRect == nil, "scaled-not-opaque")
    }

    @Test func roundedClipMaskEmission() {
        // rounded clip emits a physical mask; square clip nil.
        let rounded = ClipState.rect(
            RoundedClip(
                rect: LogicalRect(x: 0, y: 0, width: 100, height: 100),
                radii: (8, 8, 8, 8)))
        let mask = roundedClipMask(Self.target(), rounded)!
        #expect(mask.rect == PlanRect(x: 0, y: 0, w: 200, h: 200), "mask-rect")
        #expect(float4Equal(mask.radii, (16, 16, 16, 16)), "mask-radii")
        let square = ClipState.rect(
            RoundedClip(rect: LogicalRect(x: 0, y: 0, width: 100, height: 100)))
        #expect(roundedClipMask(Self.target(), square) == nil, "mask-square-nil")
        #expect(roundedClipMask(Self.target(), .none) == nil, "mask-none-nil")
    }
}
