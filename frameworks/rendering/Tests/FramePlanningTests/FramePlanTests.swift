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
        var plan = FramePlan()
        let region = PlanRect(x: 30, y: 40, w: 60, h: 80)
        let spec = ExecSpec(
            clearBlurSigma: 4, layerId: 1, groupId: 0, blendingMode: .withinWindow,
            region: region, shape: .rect((30, 40, 60, 80)), mask: .none)
        plan.appendBackdropExecSpec(spec)
        #expect(
            plan.resourceSummary.backdrops == [
                BackdropDependency(
                    operation: 0, reads: RegionRect(x: 18, y: 28, width: 84, height: 104),
                    writes: RegionRect(x: 30, y: 40, width: 60, height: 80))
            ])
        // One that is off reads nothing.
        var off = spec
        off.enabled = false
        plan.appendBackdropExecSpec(off)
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
