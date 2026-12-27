import NucleusGraphics
import RenderModel
import Testing

@testable import FramePlanning

@Suite struct FrameCompositionTests {
    private static let output = RegionRect(x: 0, y: 0, width: 100, height: 100)

    private static func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> PlanRect {
        PlanRect(x: x, y: y, w: w, h: h)
    }

    private static func texture(
        _ role: TextureQuadRole, _ raw: UInt64, _ dst: PlanRect, opaque: Bool = false
    ) -> TextureQuad {
        TextureQuad(
            layerId: raw, role: role, texture: PlanTextureHandle(raw: raw), dst: dst, src: dst,
            alpha: 1, opaqueRect: opaque ? dst : nil)
    }

    private static func backdrop(
        _ region: PlanRect, sigma: Float? = nil, enabled: Bool = true
    ) -> ExecSpec {
        ExecSpec(
            clearBlurSigma: sigma, layerId: 90, groupId: 90, region: region,
            shape: .rect((region.x, region.y, region.w, region.h)), mask: .none, enabled: enabled)
    }

    private static func region(_ x: Int32, _ y: Int32, _ w: Int32, _ h: Int32) -> Region {
        Region(RegionRect(x: x, y: y, width: w, height: h))
    }

    @Test func aBackdropReadsTheRestoredStackAndOnlyMissingPixelsAreRebuilt() throws {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        let area = Self.rect(0, 0, 100, 100)
        plan.beginAppearance(of: 1)
        plan.appendTextureQuad(Self.texture(.content, 1, area))
        plan.beginAppearance(of: 2)
        plan.appendFillQuad(FillQuad(dst: area, color: (1, 0, 0, 0.5)))
        plan.beginAppearance(of: 3)
        plan.appendBackdropExecSpec(Self.backdrop(Self.rect(40, 40, 20, 20), sigma: 2))
        plan.cullOccludedOps()
        let repair = Self.region(10, 10, 80, 80)
        let composition = FrameComposition(plan, output: Self.output, repair: repair)
        #expect(composition.stationaryPrefix(of: plan, since: nil) == nil)
        let baseOnly = plan.drawn.filter { $0.key.layer == 1 }
        #expect(composition.stationaryPrefix(of: plan, since: baseOnly) == nil)
        let prefix = try #require(composition.stationaryPrefix(of: plan, since: plan.drawn))
        #expect(prefix.clients == [1])
        func group(_ valid: Region) -> FrameComposition.Group {
            .init(prefix, of: plan, output: Self.output, repair: repair, valid: valid, paints: [:])
        }
        let partial = group(Self.region(0, 0, 50, 100))
        #expect(partial.write == Self.region(50, 10, 40, 80))
        #expect(partial.materialize.clientSurfaceIDs == [1])
        #expect(partial.foreground.clientSurfaceIDs.isEmpty)
        #expect(partial.materialize.violation(in: plan) == nil)
        #expect(partial.foreground.violation(in: plan) == nil)
        #expect(partial.foreground.passes.first == .restore(repair))
        #expect(partial.foreground.passes.count == 2)
        let hit = group(partial.valid)
        #expect(hit.materialize.passes.isEmpty)
        #expect(hit.materialize.imports.isEmpty)

        var stripes = Region()
        for x in stride(from: Int32(12), through: 72, by: 4) {
            stripes.formUnion(Self.region(x, 0, 1, 100))
        }
        let fragmented = group(stripes)
        #expect(fragmented.write == repair)
        #expect(fragmented.valid == repair)
    }

    /// A repair inside an opaque window needs nothing that lies under it,
    /// though the frame shows that elsewhere.
    @Test func anOpaqueWindowEndsTheNeedForWhatItCovers() {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        plan.appendTextureQuad(Self.texture(.paint, 1, Self.rect(0, 0, 100, 100)))
        plan.appendTextureQuad(Self.texture(.content, 2, Self.rect(10, 10, 60, 60), opaque: true))
        plan.appendTextureQuad(Self.texture(.content, 3, Self.rect(20, 20, 10, 10)))
        plan.appendTextureQuad(Self.texture(.content, 4, Self.rect(80, 80, 10, 10)))

        let inside = Self.region(18, 18, 20, 20)
        let covered = FrameComposition(plan, output: Self.output, repair: inside)
        #expect(covered.passes == [.clear(inside), .draw([.init(1), .init(2)])])
        #expect(covered.clientSurfaceIDs == [2, 3])
        #expect(covered.producers.isEmpty)
        #expect(covered.violation(in: plan) == nil)

        let edge = Self.region(5, 18, 20, 20)
        let shown = FrameComposition(plan, output: Self.output, repair: edge)
        let strip = FrameComposition.Draw(0, clip: Self.region(5, 18, 5, 20))
        #expect(shown.passes == [.clear(edge), .draw([strip, .init(1), .init(2)])])
        #expect(shown.producers.count == 1)

        let whole = FrameComposition(plan, output: Self.output, repair: nil)
        let visible = Region(Self.output).subtracting(Self.region(10, 10, 60, 60))
        let background = FrameComposition.Draw(0, clip: visible)
        #expect(
            whole.passes == [
                .clear(Region(Self.output)), .draw([background, .init(1), .init(2), .init(3)]),
            ])
        let coverage = whole.coverage(in: plan)
        #expect(coverage.clear == 10000)
        #expect(coverage.draw == 10200)
        #expect(coverage.skipped == 3600)
        #expect(FrameComposition(plan, output: Self.output, repair: Region()).passes.isEmpty)
    }

    @Test func aSolidFirstDrawCanInitializeOnlyWhatItFullyCovers() {
        let area = Self.rect(0.2, 0.2, 99.6, 99.6)
        let inside = Self.region(1, 1, 98, 98)
        for alpha: Float in [1, 0.999] {
            var plan = FramePlan(FrameInfo(width: 100, height: 100))
            plan.appendFillQuad(FillQuad(dst: area, color: (0, 0, 1, alpha)))
            let partial = FrameComposition(plan, output: Self.output, repair: inside)
            #expect(partial.coverage(in: plan).clear == (alpha == 1 ? 0 : inside.pixelCount))
            #expect(partial.violation(in: plan) == nil)
            let full = FrameComposition(plan, output: Self.output, repair: nil)
            #expect(full.coverage(in: plan).clear == 10000)
        }
    }

    @Test func fragmentedCoverageKeepsTheOriginalDisjointRepair() {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(0, 0, 100, 100)))
        for x in stride(from: Float(10), to: 90, by: 20) {
            plan.appendFillQuad(FillQuad(dst: Self.rect(x, 0, 5, 100), color: (1, 0, 0, 1)))
        }
        let repair = Self.region(0, 0, 100, 20).union(Self.region(0, 80, 100, 20))
        let composition = FrameComposition(plan, output: Self.output, repair: repair)
        #expect(composition.coverage(in: plan).skipped == 0)
        #expect(composition.coverage(in: plan).draw == 4800)
    }

    /// A backdrop needs what it samples even where an opaque window covers it
    /// afterwards, and splits the drawing around it.
    @Test func aBackdropKeepsWhatItSamples() {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(0, 0, 100, 100)))
        plan.appendBackdropExecSpec(Self.backdrop(Self.rect(40, 40, 20, 20), sigma: 2))
        plan.appendTextureQuad(Self.texture(.content, 2, Self.rect(34, 34, 6, 32), opaque: true))
        let repair = Self.region(34, 34, 32, 32)
        let composition = FrameComposition(plan, output: Self.output, repair: repair)
        #expect(
            composition.passes == [
                .clear(repair), .draw([.init(0)]), .backdrop(1, samples: repair), .draw([.init(2)]),
            ])
        #expect(composition.drawnOperationCount == 3)
        #expect(composition.intermediatePixelCount == 32 * 32)
        #expect(composition.violation(in: plan) == nil)
        // One that lies elsewhere, or is off, is left out.
        let corner = Self.region(0, 0, 10, 10)
        #expect(
            FrameComposition(plan, output: Self.output, repair: corner).passes
                == [.clear(corner), .draw([.init(0)])])
        var off = FramePlan(FrameInfo(width: 100, height: 100))
        off.appendBackdropExecSpec(Self.backdrop(Self.rect(0, 0, 50, 50), enabled: false))
        #expect(
            FrameComposition(off, output: Self.output, repair: nil).passes
                == [.clear(Region(Self.output))])
    }

    /// Content is made or imported once, however often it is drawn, and equal
    /// handles of different kinds stay apart.
    @Test func contentIsNamedOnce() {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        let material = ShadowMaterial(
            layerId: 1, rasterWidth: 8, rasterHeight: 8, shapeRect: Self.rect(2, 2, 4, 4),
            cornerRadii: (0, 0, 0, 0), blurSigma: 1, color: (0, 0, 0, 1))
        for x in [Float(0), 20, 40] {
            plan.appendShadowQuad(
                ShadowQuad(
                    material: material, dst: Self.rect(x, 0, 8, 8),
                    src: Self.rect(0, 0, 8, 8), alpha: 1))
            plan.appendTextureQuad(Self.texture(.content, 7, Self.rect(x, 0, 10, 10)))
            plan.appendTextureQuad(Self.texture(.paint, 7, Self.rect(x, 0, 10, 10)))
        }
        let composition = FrameComposition(plan, output: Self.output, repair: nil)
        #expect(composition.clientSurfaceIDs == [7])
        #expect(
            composition.producers.map(\.content) == [
                .shadow(layer: 1),
                .texture(PlanTextureReference(role: .paint, handle: PlanTextureHandle(raw: 7))),
            ])
        #expect(composition.violation(in: plan) == nil)
    }

    @Test func brokenCompositionsAreNamed() {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(0, 0, 100, 100)))
        plan.appendBackdropExecSpec(Self.backdrop(Self.rect(0, 0, 50, 50)))
        plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(0, 0, 10, 10)))
        let whole = Region(Self.output)
        let sampled = Self.region(0, 0, 50, 50)
        let one = PlanTextureReference(role: .content, handle: PlanTextureHandle(raw: 1))
        let two = PlanTextureReference(role: .content, handle: PlanTextureHandle(raw: 2))
        func violation(
            _ passes: [FrameComposition.Pass], imports: [PlanTextureReference]? = nil,
            repair: Region? = nil
        ) -> FrameComposition.Violation? {
            FrameComposition(
                output: Self.output, repair: repair, imports: imports ?? [one], producers: [],
                passes: passes
            ).violation(in: plan)
        }
        let backdrop = FrameComposition.Pass.backdrop(1, samples: sampled)
        let first = FrameComposition.Pass.draw([.init(0)])
        let last = FrameComposition.Pass.draw([.init(2)])
        #expect(violation([.clear(whole), first, backdrop, last]) == nil)
        #expect(violation([first]) == .unclearedRepair)
        #expect(violation([.clear(whole), .draw([.init(2), .init(0)])]) == .unorderedDraw(0))
        #expect(violation([.clear(whole), last, backdrop]) == .unorderedDraw(1))
        #expect(
            violation([.clear(whole), first], imports: [])
                == .missingContent(0, .texture(one)))
        #expect(
            violation([.clear(whole), first], imports: [one, two])
                == .unusedContent(.texture(two)))
        // The composition holds the finished last frame outside the repair.
        let part = Self.region(0, 0, 40, 40)
        #expect(
            violation([.clear(part), first, backdrop], repair: part) == .finishedRead(1))
    }

    /// Whatever a plan draws and a frame repairs, the passes hold together
    /// and leave every pixel as drawing all of the plan does.
    @Test(arguments: 1...8 as ClosedRange<UInt64>)
    func leavingOperationsOutChangesNoPixel(seed: UInt64) {
        var state = seed &* 0x9E37_79B9_7F4A_7C15
        func next(_ bound: UInt64) -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state % bound
        }
        func area() -> PlanRect {
            Self.rect(
                Float(next(90)), Float(next(90)), Float(4 + next(50)), Float(4 + next(50)))
        }
        for _ in 0..<40 {
            var plan = FramePlan(FrameInfo(width: 100, height: 100))
            for raw in 1...(4 + next(8)) {
                switch next(5) {
                case 0: plan.appendBackdropExecSpec(Self.backdrop(area()))
                case 1, 2:
                    plan.appendTextureQuad(Self.texture(.content, raw, area(), opaque: true))
                default: plan.appendTextureQuad(Self.texture(.paint, raw, area()))
                }
            }
            // Damage planning puts all a reached backdrop samples in a repair.
            var repair = Region(area().outwardRect!).intersection(Region(Self.output))
            var grown = true
            while grown {
                grown = false
                for dependency in plan.resourceSummary.backdrops {
                    let samples = Region(dependency.sampleRegion.outwardRect!)
                        .intersection(Region(Self.output))
                    if !samples.intersection(repair).isEmpty,
                        !samples.subtracting(repair).isEmpty
                    {
                        repair.formUnion(samples)
                        grown = true
                    }
                }
            }
            let composition = FrameComposition(plan, output: Self.output, repair: repair)
            #expect(composition.violation(in: plan) == nil)
            let kept = composition.passes.flatMap { pass -> [FrameComposition.Draw] in
                switch pass {
                case .clear, .restore: []
                case .draw(let operations): operations
                case .backdrop(let index, _): [.init(index)]
                }
            }
            let all = plan.ops.indices.map { FrameComposition.Draw($0) }
            let wrong = Self.pixels(in: repair).filter {
                Self.look(plan, kept, at: $0) != Self.look(plan, all, at: $0)
            }
            #expect(wrong.isEmpty, "\(wrong.count) pixels differ of \(repair.rectangles)")
        }
    }

    private static func pixels(in region: Region) -> [SIMD2<Int32>] {
        region.rectangles.flatMap { rect in
            stride(from: rect.y, to: rect.y + rect.height, by: 3).flatMap { y in
                stride(from: rect.x, to: rect.x + rect.width, by: 3).map { SIMD2($0, y) }
            }
        }
    }

    /// What drawing `operations` leaves at `pixel`: everything blended there
    /// since the last opaque draw. A backdrop also takes in the far corners
    /// of what it samples, as its blur does.
    private static func look(
        _ plan: FramePlan, _ operations: [FrameComposition.Draw], at pixel: SIMD2<Int32>
    ) -> [Int] {
        var layers: [Int] = []
        for (place, draw) in operations.enumerated() {
            let index = draw.operation
            if let clip = draw.clip, !clip.contains(x: Double(pixel.x), y: Double(pixel.y)) {
                continue
            }
            guard let covered = plan.ops[index].footprint,
                covered.intersection(
                    RegionRect(x: pixel.x, y: pixel.y, width: 1, height: 1)) != nil
            else { continue }
            if plan.ops[index].opaqueArea != nil { layers.removeAll() }
            if case .backdrop = plan.ops[index] {
                let right = min(covered.x + covered.width, output.width) - 1
                let bottom = min(covered.y + covered.height, output.height) - 1
                for corner in [
                    SIMD2(covered.x, covered.y), SIMD2(right, covered.y),
                    SIMD2(covered.x, bottom), SIMD2(right, bottom),
                ] {
                    layers += look(plan, Array(operations[..<place]), at: corner)
                    layers.append(-1)
                }
            }
            layers.append(index)
        }
        return layers
    }

    /// A painting that qualifies is drawn in place. It takes a texture only
    /// where commands that cover one another fade or meet a rounded edge.
    @Test func aSimplePaintingNeedsNoTexture() throws {
        func rect(_ x: Float) -> PaintCommand { PaintCommand(kind: .rect, x: x, w: 10, h: 10) }
        let paints: [PaintContentHandle: PaintContentStore.Content] = [
            PaintContentHandle(raw: 1): .init(
                commands: [rect(0), rect(20)], width: 40, height: 10),
            PaintContentHandle(raw: 2): .init(commands: [rect(0), rect(5)], width: 40, height: 10),
        ]
        func isDirect(
            _ paint: UInt64, alpha: Float = 1, mask: RRectMask? = nil,
            known: Bool = true
        ) -> Bool {
            var plan = FramePlan(FrameInfo(width: 100, height: 100))
            plan.appendTextureQuad(
                TextureQuad(
                    layerId: paint, role: .paint, texture: PlanTextureHandle(raw: paint),
                    dst: Self.rect(10, 10, 40, 10), src: PlanRect(), alpha: alpha,
                    maskRRect: mask))
            let composition = FrameComposition(
                plan, output: Self.output, repair: nil, paints: known ? paints : [:])
            #expect(composition.violation(in: plan) == nil)
            guard case .draw(let draws) = composition.passes.last, let draw = draws.first else {
                Issue.record("the painting was omitted")
                return false
            }
            #expect(composition.producers.isEmpty == draw.inPlace)
            return draw.inPlace
        }
        let around = RRectMask(rect: Self.rect(0, 0, 100, 100), radii: (12, 12, 12, 12))
        let corner = RRectMask(rect: Self.rect(8, 8, 100, 100), radii: (12, 12, 12, 12))
        for paint: UInt64 in [1, 2] {
            #expect(isDirect(paint))
            #expect(isDirect(paint, mask: around))
            #expect(!isDirect(paint, known: false))
        }
        #expect(isDirect(1, alpha: 0.5))
        #expect(isDirect(1, mask: corner))
        #expect(!isDirect(2, alpha: 0.5))
        #expect(!isDirect(2, mask: corner))
    }
}
