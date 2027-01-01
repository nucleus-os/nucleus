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
        _ region: PlanRect, sigma: Float? = nil, enabled: Bool = true,
        blur: DualKawase = ExecSpec.materialBlur
    ) -> ExecSpec {
        ExecSpec(
            clearBlurSigma: sigma, layerId: 90, groupId: 90, region: region,
            shape: .rect((region.x, region.y, region.w, region.h)), mask: .none, enabled: enabled,
            blur: blur)
    }

    private static func region(_ x: Int32, _ y: Int32, _ w: Int32, _ h: Int32) -> Region {
        Region(RegionRect(x: x, y: y, width: w, height: h))
    }

    private static func piece(
        _ operation: Int, _ x: Int32, _ y: Int32, _ w: Int32, _ h: Int32
    ) -> FrameComposition.Piece {
        .init(operation: operation, area: RegionRect(x: x, y: y, width: w, height: h))
    }

    @Test(arguments: [1, 2, 3])
    func partialRepairMatchesFlatWalkAcrossLeafAndPixelEdges(_ perLayer: Int) throws {
        var flat = FramePlan(FrameInfo(width: 100, height: 100))
        for layer in 0..<32 {
            flat.beginAppearance(of: UInt64(layer + 1))
            for part in 0..<perLayer {
                let x = Float(layer % 8) * 12 - 0.25
                let y = Float(layer / 8) * 24 + Float(part) * 7 + 0.5
                flat.appendFillQuad(.init(dst: Self.rect(x, y, 10, 6), color: (1, 0, 0, 0.5)))
            }
        }
        flat.cullOccludedOps()
        var indexed = flat
        _ = indexed.ops.indexForRepair(owners: flat.owners, appearances: flat.appearances.count)
        // Exercise both axes, the high bit of a 32-command leaf and the
        // ordinary walk for longer leaves.
        for pixel in 0..<Int32(100) {
            let stripe = Self.region(pixel, 0, 1, 100).union(Self.region(0, 99 - pixel, 100, 1))
            let expected = FrameComposition(flat, output: Self.output, repair: stripe)
            let actual = FrameComposition(indexed, output: Self.output, repair: stripe)
            #expect(actual.passes == expected.passes)
            if perLayer <= 2 { #expect(actual.candidates < flat.ops.count) }
        }
        let repair = Self.region(4, 0, 2, 96).union(Self.region(86, 0, 2, 96))
        let prefix = try #require(
            flat.stationaryPrefix(since: flat.drawn.filter { $0.key.layer <= 11 }))
        func split(_ plan: FramePlan) throws -> FrameComposition.Group {
            try #require(
                .init(
                    prefix, of: plan, output: Self.output, repair: repair, valid: Region(),
                    paints: [:]))
        }
        let actual = try split(indexed)
        let expected = try split(flat)
        #expect(actual.materialize.passes == expected.materialize.passes)
        #expect(actual.foreground.passes == expected.foreground.passes)
    }

    @Test func pendingBlurReadsReachCommandsOutsideTheRepair() {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        for layer in 0..<16 {
            plan.beginAppearance(of: UInt64(layer + 1))
            let area = Self.rect(Float(layer * 6), 40, 5, 20)
            plan.appendFillQuad(.init(dst: area, color: (1, 0, 0, 0.5)))
        }
        plan.beginAppearance(of: 90)
        plan.appendBackdropExecSpec(Self.backdrop(Self.rect(40, 40, 20, 20), sigma: 2))
        plan.cullOccludedOps()
        let repair = Self.region(49, 49, 1, 1)
        let expected = FrameComposition(plan, output: Self.output, repair: repair)
        _ = plan.ops.indexForRepair(owners: plan.owners, appearances: plan.appearances.count)
        let actual = FrameComposition(plan, output: Self.output, repair: repair)
        #expect(actual.candidates > 2 && actual.candidates < plan.ops.count)
        #expect(actual.passes == expected.passes)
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
        // Only what the last frame drew the same way is part of the stack.
        let baseOnly = plan.drawn.filter { $0.key.layer == 1 }
        let base = try #require(plan.stationaryPrefix(since: baseOnly))
        #expect(composition.repeatedCost(of: base) == 80 * 80)
        let prefix = try #require(
            plan.stationaryPrefix(since: plan.drawn.filter { $0.key.layer < 3 }))
        #expect(composition.repeatedCost(of: prefix) == 2 * 80 * 80)
        #expect(prefix.clients == [1])
        func group(_ valid: Region) throws -> FrameComposition.Group {
            try #require(
                .init(
                    prefix, of: plan, output: Self.output, repair: repair, valid: valid,
                    paints: [:]))
        }
        let partial = try group(Self.region(0, 0, 50, 100))
        #expect(partial.write == Self.region(50, 10, 40, 80))
        #expect(partial.materialize.clientSurfaceIDs == [1])
        #expect(partial.foreground.clientSurfaceIDs.isEmpty)
        #expect(partial.materialize.violation(in: plan) == nil)
        #expect(partial.foreground.violation(in: plan) == nil)
        #expect(partial.foreground.passes.first == .restore(repair))
        #expect(partial.foreground.passes.count == 2)
        let hit = try group(partial.valid)
        #expect(hit.materialize.passes.isEmpty)
        #expect(hit.materialize.imports.isEmpty)

        var stripes = Region()
        for x in stride(from: Int32(12), through: 72, by: 4) {
            stripes.formUnion(Self.region(x, 0, 1, 100))
        }
        let fragmented = try group(stripes)
        #expect(fragmented.write == repair)
        #expect(fragmented.valid == repair)
    }

    /// A material in the stack is drawn into the image once. A filter for it
    /// samples what lies beneath it, which the finished image no longer shows,
    /// so that is drawn from the bottom again.
    @Test func aStackHoldsAMaterialAndDrawsAgainWhatItsFilterSamples() throws {
        let blur = DualKawase(levels: 1, offset: 1)
        let half = Self.region(0, 0, 50, 50)
        let glass = Self.region(20, 20, 40, 40)
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        plan.beginAppearance(of: 1)
        plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(0, 0, 100, 100)))
        plan.beginAppearance(of: 2)
        plan.appendBackdropExecSpec(Self.backdrop(Self.rect(20, 20, 40, 40), blur: blur))
        plan.beginAppearance(of: 3)
        plan.appendFillQuad(FillQuad(dst: Self.rect(35, 35, 10, 10), color: (1, 0, 0, 0.5)))
        plan.cullOccludedOps()
        let prefix = try #require(
            plan.stationaryPrefix(since: plan.drawn.filter { $0.key.layer < 3 }))
        #expect(prefix.end == 2)
        let id = BackdropID(layer: LayerAppearance(layer: 2))
        func group(
            _ repair: Region, valid: Region, own: Region
        ) throws -> FrameComposition.Group {
            let group = try #require(
                FrameComposition.Group(
                    prefix, of: plan, output: Self.output, repair: repair, valid: valid,
                    usable: [id: own], paints: [:]))
            #expect(group.materialize.violation(in: plan) == nil)
            #expect(group.foreground.violation(in: plan) == nil)
            // No pixel is drawn into the image and read without showing the
            // finished stack.
            #expect(group.read.subtracting(group.valid).isEmpty)
            #expect(group.foreground.filtered.held[id] != nil)
            return group
        }
        func filters(_ group: FrameComposition.Group) -> Int {
            group.materialize.passes.count { if case .filter = $0 { true } else { false } }
        }
        let label = Self.region(35, 35, 10, 10)

        // Nothing is held: the filter samples more than the frame reads, and
        // the rest of that shows no glass.
        let first = try group(label, valid: Region(), own: Region())
        #expect(filters(first) == 1)
        #expect(first.read == label && first.valid == label)
        #expect(label.subtracting(first.write).isEmpty)
        #expect(!first.write.subtracting(label).isEmpty)

        // What was filtered before is not filtered again.
        let kept = try group(label, valid: Region(), own: half)
        #expect(filters(kept) == 0)
        #expect(kept.write == label && kept.valid == label)

        // An image that holds all of it draws nothing, whatever became of what
        // was filtered.
        for own in [half, Region()] {
            let hit = try group(label, valid: glass, own: own)
            #expect(hit.write.isEmpty && hit.materialize.passes.isEmpty)
            #expect(hit.valid == glass)
        }

        // One that lacks a part of the glass, and what is filtered for it,
        // loses the finished pixels that the filter samples. Those the frame
        // reads are finished again.
        let part = try group(
            Self.region(20, 20, 40, 10), valid: Self.region(30, 0, 70, 100), own: Region())
        #expect(filters(part) == 1)
        #expect(!part.write.intersection(Self.region(30, 30, 10, 10)).isEmpty)
        #expect(part.valid == part.held.subtracting(part.write).union(part.read))
    }

    /// Each step of a filter costs a pass. A material keeps its samples for the
    /// next frame unless another filter takes their place, and a clear blur
    /// keeps none.
    @Test(arguments: [nil, 2] as [Float?], [Float(20), 50])
    func aStackCostsThePassesThatEveryFrameRepeats(sigma: Float?, x: Float) throws {
        let blur = DualKawase(levels: 1, offset: 1)
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        plan.beginAppearance(of: 1)
        plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(0, 0, 100, 100)))
        for (layer, x, sigma) in [(UInt64(2), Float(10), sigma), (3, x, nil)] {
            plan.beginAppearance(of: layer)
            plan.appendBackdropExecSpec(
                Self.backdrop(Self.rect(x, 20, 20, 20), sigma: sigma, blur: blur))
        }
        plan.cullOccludedOps()
        let prefix = try #require(
            plan.stationaryPrefix(since: plan.drawn.filter { $0.key.layer < 3 }))
        #expect(prefix.end == 2)
        let composition = FrameComposition(plan, output: Self.output, repair: nil)
        let steps =
            try sigma.map { sigma in
                let clear = try #require(GaussianBlur(sigma: Double(sigma)))
                let area = RegionRect(x: 10, y: 20, width: 20, height: 20)
                return clear.steps(drawing: area, of: Self.output).count
            } ?? (x < 30 ? 1 : 0)
        #expect(
            composition.repeatedCost(of: prefix) / FrameComposition.passCost == UInt64(steps))
    }

    /// All materials share one image of what they filtered. A stack that would
    /// write there over what a material above it counts on is not drawn apart.
    @Test func aStackLeavesWhatAMaterialAboveItFiltered() throws {
        let blur = DualKawase(levels: 1, offset: 1)
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        plan.beginAppearance(of: 1)
        plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(0, 0, 100, 100)))
        for (layer, x) in [(UInt64(2), Float(10)), (3, 40)] {
            plan.beginAppearance(of: layer)
            plan.appendBackdropExecSpec(Self.backdrop(Self.rect(x, 20, 40, 40), blur: blur))
        }
        plan.cullOccludedOps()
        let prefix = try #require(
            plan.stationaryPrefix(since: plan.drawn.filter { $0.key.layer < 3 }))
        #expect(prefix.end == 2)
        let (below, above) = (
            BackdropID(layer: LayerAppearance(layer: 2)),
            BackdropID(layer: LayerAppearance(layer: 3))
        )
        func group(_ usable: [BackdropID: Region]) -> FrameComposition.Group? {
            FrameComposition.Group(
                prefix, of: plan, output: Self.output, repair: Region(Self.output),
                valid: Region(), usable: usable, paints: [:])
        }
        let theirs = Self.region(19, 9, 22, 22)
        #expect(group([above: theirs]) == nil)
        // The one above filters what the stack drew, once that is finished.
        #expect(group([:]) != nil)
        #expect(group([above: theirs, below: Self.region(4, 9, 15, 22)]) == nil)
    }

    /// Windows that overlap leave a fragmented rest of what lies beneath, and
    /// so much of it is hidden that going around them pays.
    @Test func overlappingWindowsHideWhatLiesUnderAllOfThem() {
        let output = RegionRect(x: 0, y: 0, width: 1000, height: 1000)
        var plan = FramePlan(FrameInfo(width: 1000, height: 1000))
        plan.appendTextureQuad(Self.texture(.paint, 1, Self.rect(0, 0, 1000, 1000)))
        var windows = Region()
        var repair = Region()
        for index in 0..<3 {
            let at = Int32(100 + index * 200)
            plan.appendTextureQuad(
                Self.texture(
                    .content, UInt64(index + 2), Self.rect(Float(at), Float(at), 400, 300),
                    opaque: true))
            windows.formUnion(Self.region(at, at, 400, 300))
            // Each casts a shadow around it, so the repair reaches further.
            repair.formUnion(Self.region(at - 20, at - 20, 440, 340))
        }
        let composition = FrameComposition(plan, output: output, repair: repair)
        var beneath = Region()
        for case .draw(let pieces) in composition.passes {
            for piece in pieces where piece.operation == 0 {
                beneath.formUnion(Region(piece.area))
            }
        }
        #expect(beneath.rectangleCount > 4)
        #expect(beneath == repair.subtracting(windows))
        #expect(composition.violation(in: plan) == nil)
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
        #expect(
            covered.passes == [
                .clear(inside),
                .draw([Self.piece(1, 18, 18, 20, 20), Self.piece(2, 20, 20, 10, 10)]),
            ])
        #expect(covered.clientSurfaceIDs == [2, 3])
        #expect(covered.paintings.isEmpty)
        #expect(covered.violation(in: plan) == nil)

        let edge = Self.region(5, 18, 20, 20)
        let shown = FrameComposition(plan, output: Self.output, repair: edge)
        #expect(
            shown.passes == [
                .clear(edge),
                .draw([
                    Self.piece(0, 5, 18, 5, 20),
                    Self.piece(1, 10, 18, 15, 20),
                    Self.piece(2, 20, 20, 5, 10),
                ]),
            ])
        #expect(shown.paintings.count == 1)

        let whole = FrameComposition(plan, output: Self.output, repair: nil)
        #expect(
            whole.passes == [
                .clear(Region(Self.output)),
                .draw([
                    Self.piece(0, 0, 0, 100, 10),
                    Self.piece(0, 0, 10, 10, 60),
                    Self.piece(0, 70, 10, 30, 60),
                    Self.piece(0, 0, 70, 100, 30),
                    Self.piece(1, 10, 10, 60, 60), Self.piece(2, 20, 20, 10, 10),
                    Self.piece(3, 80, 80, 10, 10),
                ]),
            ])
        // Only the operation drawn in part has to be clipped, and it counts
        // once, however many pieces show it.
        guard case .draw(let pieces) = whole.passes.last else { return }
        #expect(pieces.filter { whole.cuts($0, in: plan) }.map(\.operation) == [0, 0, 0, 0])
        #expect(whole.drawnOperationCount == 4)
        let coverage = whole.coverage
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
            #expect(partial.coverage.clear == (alpha == 1 ? 0 : inside.pixelCount))
            #expect(partial.violation(in: plan) == nil)
            let full = FrameComposition(plan, output: Self.output, repair: nil)
            #expect(full.coverage.clear == 10000)
        }
    }

    /// A painting that a color covers hides what lies beneath it, and drawn in
    /// place it takes no clear. One with an image of its own may not get it.
    @Test func anOpaquePaintingHidesWhatLiesBeneath() {
        let color = PaintCommand(
            kind: .rect, w: 100, h: 100, color: Color(r: 0, g: 0, b: 1, a: 1))
        let paints: FramePaints = [
            PaintContentHandle(raw: 2): .init(commands: [color], width: 100, height: 100),
            // A path keeps a texture.
            PaintContentHandle(raw: 3): .init(
                commands: [color, PaintCommand(kind: .path)], width: 100, height: 100),
        ]
        func composition(
            _ paint: UInt64, over place: PlanRect, alpha: Float = 1, mask: RRectMask? = nil,
            repair: Region
        ) -> (pixels: UInt64, clear: UInt64) {
            var plan = FramePlan(FrameInfo(width: 100, height: 100))
            plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(0, 0, 100, 100)))
            plan.appendTextureQuad(
                TextureQuad(
                    layerId: 2, role: .paint, texture: PlanTextureHandle(raw: paint), dst: place,
                    src: nil, alpha: alpha, maskRRect: mask))
            let composition = FrameComposition(
                plan, output: Self.output, repair: repair, paints: paints)
            #expect(composition.violation(in: plan, paints: paints) == nil)
            return (composition.coverage.draw, composition.coverage.clear)
        }
        let whole = Self.rect(0, 0, 100, 100)
        let islands = Self.region(0, 0, 100, 20).union(Self.region(0, 80, 100, 20))
        #expect(composition(2, over: whole, repair: islands) == (4000, 0))
        #expect(composition(3, over: whole, repair: islands) == (4000, 4000))
        #expect(composition(2, over: whole, alpha: 0.5, repair: islands) == (8000, 4000))
        // What it leaves uncovered is drawn, and started from the background.
        let part = Self.rect(0, 0, 100, 90)
        #expect(composition(2, over: part, repair: islands) == (4000, 4000))
        // Off the pixels, its edges show what is beneath.
        #expect(composition(2, over: Self.rect(0.5, 0, 100, 100), repair: islands).clear == 4000)
        // Rounded, it hides its middle.
        let mask = RRectMask(rect: whole, radii: (9, 9, 9, 9))
        #expect(composition(2, over: whole, mask: mask, repair: islands).clear == 4000)
        let middle = Self.region(10, 1, 80, 98)
        #expect(composition(2, over: whole, mask: mask, repair: middle) == (7840, 0))
        // One too small to be worth it goes with its neighbors.
        #expect(
            composition(2, over: Self.rect(0, 0, 60, 60), repair: Self.region(5, 5, 9, 9))
                == (162, 81))
    }

    @Test func fragmentedCoverageKeepsTheOriginalDisjointRepair() {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(0, 0, 100, 100)))
        for x in stride(from: Float(10), to: 90, by: 20) {
            plan.appendFillQuad(FillQuad(dst: Self.rect(x, 0, 5, 100), color: (1, 0, 0, 1)))
        }
        let repair = Self.region(0, 0, 100, 20).union(Self.region(0, 80, 100, 20))
        let composition = FrameComposition(plan, output: Self.output, repair: repair)
        #expect(composition.coverage.skipped == 0)
        #expect(composition.coverage.draw == 4800)
    }

    /// Less than a pixel's hundredth off, a picture's pieces already hold a
    /// column its source does not.
    @Test func anEdgeJustPastAPixelsTakesThatPixel() {
        for (off, left) in [(Float(0.005), Int32(10)), (-0.005, 9)] {
            var plan = FramePlan(FrameInfo(width: 100, height: 100))
            plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(10 + off, 1, 20, 10)))
            let composition = FrameComposition(plan, output: Self.output, repair: nil)
            #expect(composition.passes.last == .draw([Self.piece(0, left, 1, 21, 10)]))
        }
    }

    /// A window's shadow is worked out along its edges alone. The band and the
    /// middle meet at the same pixels whatever a frame repairs, and together
    /// draw each pixel once.
    @Test func aShadowTakesOneColorOverItsFlatMiddle() throws {
        // The shadow leaves the output on the right.
        let output = RegionRect(x: 0, y: 0, width: 400, height: 420)
        var plan = FramePlan(FrameInfo(width: 400, height: 420))
        let quad = ShadowQuad(
            shape: Self.rect(25, 25, 390, 360), cornerRadii: (4, 4, 4, 4), blurSigma: 2,
            color: (0, 0, 0, 1))
        plan.appendShadowQuad(quad)
        let flat = try #require(quad.flatMiddle)
        for repair: Region? in [
            nil, Self.region(0, 0, 90, 90),
            Self.region(0, 0, 9, 420).union(Self.region(140, 140, 9, 9)),
        ] {
            let composition = FrameComposition(plan, output: output, repair: repair)
            #expect(composition.violation(in: plan) == nil)
            guard case .draw(let pieces) = composition.passes.last else {
                Issue.record("the shadow was omitted")
                return
            }
            var middle = Region()
            var band = Region()
            for piece in pieces {
                if piece.isFlat {
                    middle.formUnion(Region(piece.area))
                } else {
                    band.formUnion(Region(piece.area))
                }
            }
            let shown = composition.area.intersection(Self.region(19, 19, 402, 372))
            #expect(middle == shown.intersection(Region(flat)))
            #expect(band == shown.subtracting(Region(flat)))
            #expect(composition.coverage.draw == shown.pixelCount)
            #expect(composition.blurredPixelCount(in: plan) == band.pixelCount)
            #expect(composition.drawnOperationCount == 1)
        }
    }

    /// A backdrop needs what it samples even where an opaque window covers it
    /// afterwards, and splits the drawing around it.
    @Test func aBackdropKeepsWhatItSamples() {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(0, 0, 100, 100)))
        plan.appendBackdropExecSpec(Self.backdrop(Self.rect(40, 40, 20, 20), sigma: 2))
        plan.appendTextureQuad(Self.texture(.content, 2, Self.rect(33, 33, 7, 34), opaque: true))
        let repair = Self.region(33, 33, 34, 34)
        let composition = FrameComposition(plan, output: Self.output, repair: repair)
        #expect(
            composition.passes == [
                .clear(repair), .draw([Self.piece(0, 33, 33, 34, 34)]),
                .backdrop(
                    .init(
                        BackdropDependency(
                            operation: 1, reads: RegionRect(x: 33, y: 33, width: 34, height: 34),
                            writes: RegionRect(x: 40, y: 40, width: 20, height: 20),
                            clear: GaussianBlur(sigma: 2)),
                        draws: Self.region(40, 40, 20, 20), on: Self.output)),
                .draw([Self.piece(2, 33, 33, 7, 34)]),
            ])
        #expect(composition.drawnOperationCount == 3)
        #expect(composition.violation(in: plan) == nil)
        // An image that lacks more than the frame changed has all of that
        // drawn, as if the frame had been prepared for it.
        let wider = Self.region(0, 0, 80, 80)
        let bound = composition.repairing(wider, of: plan, paints: [:])
        #expect(bound.repair == wider)
        #expect(
            bound.passes == FrameComposition(plan, output: Self.output, repair: wider).passes)
        #expect(composition.repairing(repair, of: plan, paints: [:]).passes == composition.passes)
        // One that lies elsewhere, or is off, is left out.
        let corner = Self.region(0, 0, 10, 10)
        #expect(
            FrameComposition(plan, output: Self.output, repair: corner).passes
                == [.clear(corner), .draw([Self.piece(0, 0, 0, 10, 10)])])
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
        for x in [Float(0), 20, 40] {
            plan.appendTextureQuad(Self.texture(.content, 7, Self.rect(x, 0, 10, 10)))
            plan.appendTextureQuad(Self.texture(.paint, 7, Self.rect(x, 0, 10, 10)))
        }
        let composition = FrameComposition(plan, output: Self.output, repair: nil)
        #expect(composition.clientSurfaceIDs == [7])
        #expect(
            composition.paintings.map(\.reference) == [
                PlanTextureReference(role: .paint, handle: PlanTextureHandle(raw: 7))
            ])
        #expect(composition.violation(in: plan) == nil)
    }

    @Test func repairUsesTheVisibleLayersPaintHistory() {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        var left = Self.texture(.paint, 7, Self.rect(0, 0, 10, 10))
        var right = Self.texture(.paint, 7, Self.rect(20, 0, 10, 10))
        left.layerId = 1
        right.layerId = 2
        let first = PaintDamage(rect: .init(w: 2, h: 2), paintings: [.init(raw: 5)])
        let second = PaintDamage(rect: .init(w: 3, h: 3), paintings: [.init(raw: 6)])
        plan.appendTextureQuad(left, localDamage: first)
        plan.appendTextureQuad(right, localDamage: second)
        #expect(plan.resourceSummary.paintRequests.first?.localDamage == first)
        let repair = Self.region(20, 0, 10, 10)
        let visible = FrameComposition(plan, output: Self.output, repair: repair)
        #expect(visible.paintings.first?.localDamage == second)
        plan.appendFillQuad(FillQuad(dst: left.dst, color: (0, 0, 0, 1)))
        plan.cullOccludedOps()
        #expect(plan.resourceSummary.paintRequests.first?.localDamage == second)
    }

    @Test func brokenCompositionsAreNamed() throws {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(0, 0, 100, 100)))
        let glass = Self.backdrop(Self.rect(0, 0, 50, 50))
        plan.appendBackdropExecSpec(glass)
        plan.appendTextureQuad(Self.texture(.content, 1, Self.rect(0, 0, 10, 10)))
        let whole = Region(Self.output)
        let sampled = RegionRect(x: 0, y: 0, width: 50, height: 50)
        let one = PlanTextureReference(role: .content, handle: PlanTextureHandle(raw: 1))
        let two = PlanTextureReference(role: .content, handle: PlanTextureHandle(raw: 2))
        func violation(
            _ passes: [FrameComposition.Pass], imports: [PlanTextureReference]? = nil,
            repair: Region? = nil, usable: [Int: Region] = [:]
        ) -> FrameComposition.Violation? {
            FrameComposition(
                output: Self.output, repair: repair, imports: imports ?? [one], paintings: [],
                passes: passes, usable: usable
            ).violation(in: plan)
        }
        let filter = try #require(BackdropDependency(glass, at: 1, in: Self.output))
        /// All of the half size that the material shows.
        let filtered = glass.blur.filtered(under: sampled, width: 100, height: 100)
        func filtering(
            _ area: RegionRect, for other: BackdropDependency? = nil
        ) -> FrameComposition.Pass {
            .filter(
                .init(
                    other ?? filter,
                    by: glass.blur.pyramid(filtering: area, width: 100, height: 100),
                    on: Self.output))
        }
        func material(
            _ other: BackdropDependency? = nil, draws: Region = Region(sampled)
        ) -> FrameComposition.Pass {
            .backdrop(.init(other ?? filter, draws: draws, on: Self.output))
        }
        let filters = filtering(filtered)
        let backdrop = material()
        let under = Self.piece(0, 0, 0, 100, 100)
        let over = Self.piece(2, 0, 0, 10, 10)
        let first = FrameComposition.Pass.draw([under])
        let last = FrameComposition.Pass.draw([over])
        #expect(violation([.clear(whole), first, filters, backdrop, last]) == nil)
        #expect(violation([.clear(Region(sampled))]) == .unclearedRepair)
        #expect(violation([first]) == .unclearedDraw(0))
        #expect(violation([.clear(whole), .draw([over, under])]) == .unorderedDraw(0))
        #expect(violation([.clear(whole), .draw([under, under])]) == .misplacedPiece(0))
        #expect(
            violation([.clear(whole), .draw([Self.piece(2, 0, 0, 11, 10)])]) == .misplacedPiece(2))
        #expect(violation([.clear(whole), last, backdrop]) == .unorderedDraw(1))
        // A filter takes neither what its material does not sample, nor less.
        #expect(violation([.clear(whole), first, last, filters]) == .unorderedDraw(1))
        #expect(violation([.clear(whole), filters, first]) == .unorderedDraw(0))
        #expect(
            violation([.clear(whole), first], imports: [])
                == .missingContent(0, .texture(one)))
        #expect(
            violation([.clear(whole), first], imports: [one, two])
                == .unusedContent(.texture(two)))
        // The composition holds the finished last frame outside the repair.
        let part = Self.region(0, 0, 40, 40)
        #expect(violation([.clear(part), first], repair: part) == .misplacedPiece(0))
        let inside = FrameComposition.Pass.draw([Self.piece(0, 0, 0, 40, 40)])
        #expect(
            violation([.clear(part), inside, filters], repair: part) == .finishedRead(1))
        // Nothing outside the repair may change, whatever a pass admits to.
        #expect(violation([.clear(whole), inside], repair: part) == .misplacedClear)
        #expect(violation([.restore(whole), inside], repair: part) == .misplacedClear)
        let held = RegionRect(x: 0, y: 0, width: 40, height: 40)
        for writes in [sampled, held] {
            let other = BackdropDependency(
                operation: 1, reads: held, writes: writes, blur: glass.blur)
            #expect(
                violation([.clear(part), inside, material(other, draws: part)], repair: part)
                    == .misplacedFilter(1))
            #expect(
                violation([.clear(whole), first, filtering(filtered, for: other)])
                    == .misplacedFilter(1))
        }
        // It draws none but its own pixels, and none outside the repair.
        #expect(
            violation([.clear(whole), first, filters, material(draws: whole)])
                == .misplacedFilter(1))
        let kept = [1: Region(filtered)]
        #expect(
            violation([.clear(part), inside, material()], repair: part, usable: kept)
                == .misplacedFilter(1))
        // Where it has all it shows filtered, it samples nothing beneath.
        #expect(
            violation([.clear(part), inside, material(draws: part)], repair: part, usable: kept)
                == nil)
        #expect(violation([.clear(whole), first, material()]) == .staleFilter(1))
        var half = filtered
        half.width /= 2
        #expect(
            violation([.clear(whole), first, filtering(half), material()]) == .staleFilter(1))
        // Only a shadow's flat middle shows one color throughout.
        var flat = under
        flat.isFlat = true
        #expect(violation([.clear(whole), .draw([flat])]) == .misplacedPiece(0))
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
        /// Some lie on whole pixels, and most have edges inside one.
        func area() -> PlanRect {
            let steps: UInt64 = next(3) == 0 ? 1 : 4
            func length(_ bound: UInt64) -> Float { Float(next(bound * steps)) / Float(steps) }
            return Self.rect(length(90), length(90), 4 + length(50), 4 + length(50))
        }
        for _ in 0..<40 {
            var plan = FramePlan(FrameInfo(width: 100, height: 100))
            for raw in 1...(4 + next(8)) {
                // Some are part of a window, whose materials sample what lies
                // behind it. Some of those lie in a window of their own.
                switch next(4) {
                case 0: plan.beginWindow(of: raw)
                case 1: plan.endWindow(in: nil)
                default: break
                }
                plan.beginAppearance(of: raw)
                switch next(5) {
                case 0:
                    plan.appendBackdropExecSpec(
                        Self.backdrop(area(), sigma: next(2) == 0 ? 1.5 : nil))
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
                    let samples = Region(dependency.reads).intersection(Region(Self.output))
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
            let graph = FrameGraph(
                .init(
                    .replayed(composition), range: .standard,
                    route: .composed(repair: repair, converts: false, copies: []),
                    target: Self.output),
                of: plan)
            #expect(graph.violation == nil)
            let kept = composition.passes.flatMap { pass -> [Drawn] in
                switch pass {
                case .clear, .restore, .filter: []
                case .draw(let pieces): pieces.map { ($0.operation, $0.area) }
                case .backdrop(let backdrop):
                    backdrop.draws.rectangles.map { (backdrop.operation, $0) }
                }
            }
            let all = plan.ops.indices.map { Drawn(operation: $0, area: nil) }
            let phase = SIMD2(Int32(next(3)), Int32(next(3)))
            let wrong = Self.pixels(in: repair, from: phase).filter {
                Self.look(plan, kept, at: $0) != Self.look(plan, all, at: $0)
            }
            #expect(wrong.isEmpty, "\(wrong.count) pixels differ of \(repair.rectangles)")
        }
    }

    /// Every third pixel of each rectangle, across and down, from `phase` on.
    private static func pixels(
        in region: Region, from phase: SIMD2<Int32>
    ) -> [SIMD2<Int32>] {
        region.rectangles.flatMap { rect in
            stride(from: rect.y + phase.y, to: rect.y + rect.height, by: 3).flatMap { y in
                stride(from: rect.x + phase.x, to: rect.x + rect.width, by: 3).map {
                    SIMD2($0, y)
                }
            }
        }
    }

    /// An operation, and the pixels it was cut to; nil where it was not.
    private typealias Drawn = (operation: Int, area: RegionRect?)

    /// What drawing `operations` leaves at `pixel`: everything blended there
    /// since the last opaque draw. A backdrop also takes in the far corners
    /// of what it samples, as its blur does.
    ///
    /// Where an operation lies follows from its own edges alone, and never
    /// from how the planner rounds them.
    private static func look(
        _ plan: FramePlan, _ operations: [Drawn], at pixel: SIMD2<Int32>
    ) -> [Int] {
        let low = SIMD2<Float>(pixel)
        let high = low + 1
        func touches(_ rect: PlanRect) -> Bool {
            rect.x < high.x && rect.y < high.y && rect.x + rect.w > low.x
                && rect.y + rect.h > low.y
        }
        func fills(_ rect: PlanRect) -> Bool {
            rect.x <= low.x && rect.y <= low.y && rect.x + rect.w >= high.x
                && rect.y + rect.h >= high.y
        }
        var layers: [Int] = []
        for (place, (index, area)) in operations.enumerated() {
            if let area, !touches(PlanRect(area)) { continue }
            switch plan.ops[index] {
            case .textureQuad(let quad):
                guard touches(quad.dst) else { continue }
                if let opaque = quad.opaqueRect, fills(opaque) { layers.removeAll() }
            case .backdrop(let spec):
                guard touches(spec.region) else { continue }
                // A material leaves nothing of what it covers whole.
                if spec.clearBlurSigma == nil, fills(spec.region) { layers.removeAll() }
                // A clear blur reads three deviations around its region.
                let halo = spec.clearBlurSigma.map { (3 * $0).rounded(.up) } ?? 0
                let first = SIMD2(spec.region.x - halo, spec.region.y - halo)
                let last = SIMD2(
                    spec.region.x + spec.region.w + halo, spec.region.y + spec.region.h + halo)
                let left = max(Int32(first.x.rounded(.down)), 0)
                let top = max(Int32(first.y.rounded(.down)), 0)
                let right = min(Int32(last.x.rounded(.up)), output.width) - 1
                let bottom = min(Int32(last.y.rounded(.up)), output.height) - 1
                let source =
                    plan.resourceSummary.backdrops.first { $0.operation == index }?.source ?? index
                for corner in [
                    SIMD2(left, top), SIMD2(right, top), SIMD2(left, bottom),
                    SIMD2(right, bottom),
                ] {
                    // The pieces of it drawn before this one are not beneath.
                    layers += look(
                        plan, operations[..<place].filter { $0.operation < source }, at: corner)
                    layers.append(-1)
                }
            case .fillQuad, .visualStyle, .shadowQuad:
                preconditionFailure("these plans hold textures and backdrops")
            }
            layers.append(index)
        }
        return layers
    }

    @Test func sharedDirectPaintReleasesEachVisibleLayerOnceAcrossRepairCuts() {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        for id: UInt64 in 1...3 {
            plan.appendTextureQuad(
                TextureQuad(
                    layerId: id, role: .paint, texture: .init(raw: 1),
                    dst: Self.rect(10, Float(id * 20), 40, 10), src: nil, alpha: 1))
        }
        let paints: FramePaints = [
            .init(raw: 1): .init(
                commands: [PaintCommand(kind: .rect, w: 40, h: 10)], width: 40, height: 10)
        ]
        let repair = Region(rectangles: [
            RegionRect(x: 10, y: 20, width: 5, height: 30),
            RegionRect(x: 40, y: 20, width: 5, height: 30),
        ])
        let composition = FrameComposition(
            plan, output: Self.output, repair: repair, paints: paints)
        #expect(composition.layersInPlace == [1, 2])
        #expect(composition.paintings.isEmpty)
        #expect(composition.violation(in: plan) == nil)
    }

    /// A painting that qualifies is drawn in place. It takes a texture only
    /// where commands that cover one another fade or meet a rounded edge.
    @Test func aSimplePaintingNeedsNoTexture() throws {
        func rect(_ x: Float) -> PaintCommand { PaintCommand(kind: .rect, x: x, w: 10, h: 10) }
        let paints: FramePaints = [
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
                    dst: Self.rect(10, 10, 40, 10), src: nil, alpha: alpha,
                    maskRRect: mask))
            let composition = FrameComposition(
                plan, output: Self.output, repair: nil, paints: known ? paints : [:])
            #expect(composition.violation(in: plan) == nil)
            guard case .draw(let draws) = composition.passes.last, let draw = draws.first else {
                Issue.record("the painting was omitted")
                return false
            }
            #expect(composition.paintings.isEmpty == draw.inPlace)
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
