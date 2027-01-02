import BitmeadowGraphics
@testable import RenderModel
import Testing

@testable import FrameExecution

@Suite struct FrameDrawsTests {
    private static let output = RegionRect(x: 0, y: 0, width: 200, height: 120)
    private static let ground: Float4 = (0.25, 0.5, 0.75, 1)
    /// Every image is 100 by 80, but for the painting, which is a pixel larger
    /// than the place it shows in.
    private static let image = FrameDraws.Shown(width: 100, height: 80)

    private static func client(_ raw: UInt64) -> FrameComposition.Content {
        .texture(.init(role: .content, handle: .init(raw: raw)))
    }

    private static func window(
        _ raw: UInt64, _ x: Float, _ y: Float, w: Float = 60, h: Float = 40,
        src: PlanRect? = PlanRect(x: 10, y: 20, w: 60, h: 40),
        transform: BufferTransform = .none, alpha: Float = 0.5, mask: RRectMask? = nil,
        opaque: PlanRect? = nil
    ) -> TextureQuad {
        TextureQuad(
            role: .content, texture: .init(raw: raw), dst: PlanRect(x: x, y: y, w: w, h: h),
            src: src, transform: transform, alpha: alpha, maskRRect: mask, opaqueRect: opaque)
    }

    private static func plan(_ quads: TextureQuad...) -> FramePlan {
        var plan = FramePlan(
            FrameInfo(outputId: 1, width: UInt32(output.width), height: UInt32(output.height)))
        for quad in quads { plan.appendTextureQuad(quad) }
        return plan
    }

    /// The draws of a frame that shows `plan` by `route`, into an image that
    /// lacks `repair`, and the run that draws the scene.
    private static func draws(
        _ plan: FramePlan, repair: Region? = nil, route: FrameGraph.Route = .direct,
        pointer: RegionRect? = nil, copies: [FrameGraph.Copy] = [],
        paints: FramePaints = [:], scale: Double = 1,
        missing: Set<FrameComposition.Content> = [], shown: FrameDraws.Shown = image
    ) throws -> (draws: FrameDraws, run: FrameDraws.Run) {
        let graph = FrameGraph(
            .init(
                .replayed(FrameComposition(plan, output: output, repair: repair, paints: paints)),
                range: .standard, route: route, target: output, pointer: pointer),
            of: plan)
        #expect(graph.violation == nil)
        var draws = FrameDraws()
        try draws.draw(graph, of: plan, paints: paints, scale: scale, over: ground, copies: copies)
        {
            missing.contains($0) ? nil : shown
        }
        return (draws, try #require(draws.runs.first))
    }

    /// The draws of a painting of `commands`, 100 points by 60, shown at
    /// `place` with nothing else.
    private static func painted(
        _ commands: [PaintCommand], at place: PlanRect = PlanRect(x: 20, y: 30, w: 100, h: 60),
        scale: Double = 1, alpha: Float = 1, mask: RRectMask? = nil, repair: Region? = nil
    ) throws -> FrameDraws {
        let content = PaintContentStore.Content(commands: commands, width: 100, height: 60)
        try #require(content.direct != nil)
        let plan = plan(
            TextureQuad(
                role: .paint, texture: .init(raw: 4), dst: place, src: nil, alpha: alpha,
                maskRRect: mask))
        return try draws(plan, repair: repair, paints: [.init(raw: 4): content], scale: scale).draws
    }

    private static func shape(
        _ x: Float, _ y: Float, _ w: Float, _ h: Float, radius: Float = 0, stroke: Float? = nil,
        color: Color = Color(r: 1, g: 0.5, b: 0, a: 0.5), transform: PaintTransform? = nil
    ) -> PaintCommand {
        PaintCommand(
            kind: radius > 0 ? .roundedRect : .rect, x: x, y: y, w: w, h: h, radius: radius,
            strokeWidth: stroke ?? 0, color: color, stroke: stroke != nil, transform: transform)
    }

    /// Where `quad` reads its image at the center of pixel (x, y).
    private static func texel(
        _ quad: FrameDraws.Quad, _ x: Float, _ y: Float
    ) -> SIMD2<Float> {
        let at = SIMD4(x + 0.5, y + 0.5, 1, 0)
        return SIMD2((quad.column * at).sum(), (quad.row * at).sum())
    }

    // MARK: - Batches

    @Test func consecutiveDrawsOfOneImageTakeOneBatchAndOthersKeepTheirOrder() throws {
        var plan = Self.plan(Self.window(1, 0, 0), Self.window(1, 20, 10))
        plan.appendFillQuad(FillQuad(dst: PlanRect(x: 5, y: 5, w: 9, h: 9), color: (1, 0, 0, 0.5)))
        plan.appendTextureQuad(Self.window(1, 30, 20))
        #expect(try Self.draws(plan).draws.batches.map(\.count) == [4])

        // Sorted by image, the second of these would show above the third.
        let stacked = Self.plan(
            Self.window(1, 0, 0), Self.window(2, 10, 10), Self.window(1, 20, 20))
        let batches = try Self.draws(stacked).draws.batches
        #expect(batches.map(\.source) == [1, 2, 1].map { .content(Self.client($0)) })
        #expect(batches.map(\.first) == [0, 1, 2])
    }

    @Test func aColorGoesWithWhicheverImageFollowsIt() throws {
        var plan = FramePlan()
        for x in 0..<3 {
            plan.appendFillQuad(
                FillQuad(dst: PlanRect(x: Float(x), y: 0, w: 9, h: 9), color: (1, 0, 0, 0.5)))
        }
        plan.appendTextureQuad(Self.window(1, 0, 0))
        let batches = try Self.draws(plan).draws.batches
        #expect(batches.map(\.count) == [4])
        #expect(batches.first?.source == .content(Self.client(1)))
    }

    /// An opaque piece reads nothing beneath it, and what its image claims to
    /// hide cannot show through whatever it holds.
    @Test func onlyWhatHidesEverythingReplacesWhatItCovers() throws {
        let rect = PlanRect(x: 20, y: 20, w: 60, h: 40)
        func replaces(_ quad: TextureQuad) throws -> [Bool] {
            try Self.draws(Self.plan(quad)).draws.batches.map(\.replaces)
        }
        #expect(try replaces(Self.window(1, 20, 20, alpha: 1, opaque: rect)) == [true])
        #expect(try replaces(Self.window(1, 20, 20, alpha: 0.5, opaque: rect)) == [false])
        #expect(try replaces(Self.window(1, 20, 20, alpha: 1)) == [false])
        // The corners show what is beneath, and they are part of the piece.
        let inside = PlanRect(x: 29, y: 21, w: 42, h: 38)
        let mask = RRectMask(rect: rect, radii: (8, 8, 8, 8))
        #expect(
            try replaces(Self.window(1, 20, 20, alpha: 1, mask: mask, opaque: inside)) == [false])
    }

    // MARK: - From the composition on

    /// Consecutive passes into one image are one run, whatever they do, and no
    /// batch reaches from one run into the next.
    @Test func eachImageIsWrittenInOneRun() throws {
        let pointer = RegionRect(x: 190, y: 100, width: 16, height: 16)
        let whole = FrameGraph.Copy(id: 7, source: Self.output, width: 200, height: 120)
        let (draws, _) = try Self.draws(
            Self.plan(Self.window(1, 0, 0)),
            route: .composed(repair: nil, converts: true, copies: [whole]), pointer: pointer,
            copies: [whole])
        #expect(draws.runs.map(\.image) == [.composition, .pointerBlend, .target, .copy(7)])
        #expect(
            draws.runs.map(\.load)
                == [.clear(SIMD4(0.25, 0.5, 0.75, 1)), .discard, .discard, .discard])
        #expect(draws.runs.map(\.batches.count) == [1, 2, 2, 1])
        #expect(
            draws.batches.map(\.program) == [.quad, .quad, .quad, .convert, .convert, .quad])
        #expect(
            draws.batches.dropFirst().map(\.source)
                == [.composition, .pointer, .composition, .pointerBlend, .composition].map {
                    .image($0)
                })
        #expect(draws.batches.map(\.replaces) == [false, true, false, true, true, true])

        // The pointer's image starts where the pointer does, and the display
        // cuts it off.
        let blend = try #require(draws.runs.first { $0.image == .pointerBlend })
        #expect(blend.area == RegionRect(x: 0, y: 0, width: 10, height: 16))
        let copied = draws.quads[draws.batches[blend.batches.lowerBound].first]
        #expect(copied.area == SIMD4(0, 0, 10, 16))
        #expect(Self.texel(copied, 3, 4) == SIMD2(193.5, 104.5))
        let converted = try #require(
            draws.batches.first { $0.source == .image(.pointerBlend) })
        let quad = draws.quads[converted.first]
        #expect(quad.area == SIMD4(190, 100, 200, 116))
        #expect(Self.texel(quad, 193, 104) == SIMD2(3.5, 4.5))
    }

    /// The pointer lies over a composition that already holds what is beneath.
    @Test func aPointerDrawnStraightOverTheSceneSharesItsRun() throws {
        let pointer = RegionRect(x: 50, y: 40, width: 16, height: 16)
        let (draws, run) = try Self.draws(Self.plan(Self.window(1, 0, 0)), pointer: pointer)
        #expect(draws.runs == [run])
        #expect(draws.batches.map(\.source).last == .image(.pointer))
        let quad = try #require(draws.quads.last)
        #expect(quad.features == [.image, .exact])
        #expect(Self.texel(quad, 50, 40) == SIMD2(0.5, 0.5))
    }

    /// A copy of a part reads nothing beside it, where its edges filter too.
    @Test func aScaledCopyStaysInsideThePartItShows() throws {
        let copy = FrameGraph.Copy(
            id: 9, source: RegionRect(x: 30, y: 20, width: 20, height: 20), width: 60, height: 60,
            pointer: RegionRect(x: 45, y: 35, width: 16, height: 16))
        let (draws, _) = try Self.draws(
            Self.plan(Self.window(1, 0, 0)),
            route: .composed(repair: nil, converts: false, copies: [copy]), copies: [copy])
        let run = try #require(draws.runs.first { $0.image == .copy(9) })
        #expect(run.load == .discard)
        let batches = draws.batches[run.batches]
        #expect(batches.map(\.source) == [.image(.composition), .image(.copyPointer(9))])
        let scene = draws.quads[try #require(batches.first).first]
        #expect(scene.texels == SIMD4(30.5, 20.5, 49.5, 39.5))
        #expect(scene.features == .image)
        #expect(Self.texel(scene, 1, 1) == SIMD2(30.5, 20.5))
        let pointer = draws.quads[try #require(batches.last).first]
        #expect(pointer.area == SIMD4(45, 45, 60, 60))
        #expect(Self.texel(pointer, 46, 46) == SIMD2(0.5, 0.5))
    }

    /// The color that fills the display is what it is cleared to, also where the
    /// planner leaves some of it out beneath something else. A color above it is
    /// drawn, and so is a picture that hides everything.
    @Test func whatFillsTheDisplayIsClearedToAndNotDrawn() throws {
        func background(_ color: Float4) -> VisualStyleQuad {
            VisualStyleQuad(
                dst: PlanRect(Self.output), backgroundColor: color, borderWidths: (0, 0, 0, 0),
                borderTopColor: (0, 0, 0, 0), borderRightColor: (0, 0, 0, 0),
                borderBottomColor: (0, 0, 0, 0), borderLeftColor: (0, 0, 0, 0),
                cornerRadii: (0, 0, 0, 0), alpha: 1)
        }
        var plan = FramePlan()
        plan.appendVisualStyle(background((0, 1, 0, 1)))
        plan.appendFillQuad(
            FillQuad(dst: PlanRect(x: 20, y: 30, w: 8, h: 8), color: (1, 0, 0, 1)))
        let filled = try Self.draws(plan)
        #expect(filled.run.load == .clear(SIMD4(0, 1, 0, 1)))
        #expect(filled.draws.quads.map(\.area) == [SIMD4(20, 30, 28, 38)])
        #expect(filled.draws.styled.isEmpty)
        // Elsewhere the image keeps what it holds.
        let part = try Self.draws(
            plan,
            repair: Region(rectangles: [
                RegionRect(x: 0, y: 0, width: 24, height: 34),
                RegionRect(x: 100, y: 80, width: 10, height: 10),
            ]))
        #expect(part.run.load == .keep)
        #expect(part.draws.styled.isEmpty && part.draws.quads.last?.color == SIMD4(1, 0, 0, 1))
        #expect(part.draws.quads.count > 2)

        plan = FramePlan()
        plan.appendVisualStyle(background((0, 1, 0, 0.5)))
        let faint = try Self.draws(plan)
        #expect(faint.run.load == .clear(SIMD4(0.25, 0.5, 0.75, 1)))
        #expect(faint.draws.quads.map(\.color) == [SIMD4(0, 0.5, 0, 0.5)])
    }

    /// Below what hides it the background is never drawn, since that would draw
    /// those pixels twice. It comes before the first draw that shows it.
    @Test func theBackgroundIsDrawnOnlyWhereItCanShow() throws {
        let ground = SIMD4<Float>(0.25, 0.5, 0.75, 1)
        let islands = Region(rectangles: [
            RegionRect(x: 0, y: 0, width: 100, height: 60),
            RegionRect(x: 100, y: 80, width: 80, height: 40),
        ])
        func window(_ width: Float, _ height: Float) -> TextureQuad {
            Self.window(
                1, 0, 0, w: width, h: height, alpha: 1,
                opaque: PlanRect(w: width, h: height))
        }
        let covered = try Self.draws(
            Self.plan(window(200, 120), Self.window(2, 0, 0)), repair: islands)
        #expect(covered.run.load == .keep)
        #expect(!covered.draws.quads.contains { $0.color == ground })

        let part = try Self.draws(
            Self.plan(window(200, 50), Self.window(2, 0, 0)), repair: islands)
        #expect(
            part.draws.quads.filter { $0.color == ground }.map(\.area)
                == [SIMD4(0, 50, 100, 60), SIMD4(100, 80, 180, 120)])
        #expect(part.draws.quads.last?.color != ground)
        #expect(try Self.draws(FramePlan(), repair: islands).draws.quads.count == 2)

        // A painting's own background takes the place of the window's.
        let color = Self.shape(0, 0, 100, 60, color: Color(r: 1, g: 0, b: 0, a: 1))
        let painted = try Self.painted(
            [color], at: PlanRect(Self.output), scale: 2, repair: islands)
        #expect(painted.quads.map(\.color) == [SIMD4(1, 0, 0, 1), SIMD4(1, 0, 0, 1)])
        // Only a large area is worth a command of its own.
        #expect(painted.batches.map(\.program) == [.fill, .quad])
        #expect(painted.batches.map(\.replaces) == [true, true])
    }

    // MARK: - What the image holds before

    @Test func aRepairWithHolesKeepsWhatLiesInThem() throws {
        let plan = Self.plan(Self.window(1, 0, 0))
        let whole = try Self.draws(plan)
        let ground = SIMD4<Float>(0.25, 0.5, 0.75, 1)
        #expect(whole.run.load == .clear(ground))
        #expect(whole.run.area == Self.output)
        #expect(whole.draws.quads.count == 1)

        let islands = Region(rectangles: [
            RegionRect(x: 0, y: 0, width: 10, height: 10),
            RegionRect(x: 100, y: 80, width: 10, height: 10),
        ])
        let split = try Self.draws(plan, repair: islands)
        #expect(split.run.load == .keep)
        #expect(split.run.area == RegionRect(x: 0, y: 0, width: 110, height: 90))
        // Both islands are drawn from the background up, in one draw.
        #expect(split.draws.batches.first?.replaces == true)
        #expect(split.draws.batches.first?.count == 2)
        #expect(split.draws.quads.prefix(2).allSatisfy { $0.color == ground })
    }

    /// An image made for one recording holds nothing before it, so what a cut
    /// leaves out of it is not worth loading.
    @Test func whatNothingHoldsIsNeverLoaded() throws {
        let corners = Region(rectangles: [
            RegionRect(x: 40, y: 40, width: 6, height: 6),
            RegionRect(x: 60, y: 60, width: 6, height: 6),
        ])
        let (draws, _) = try Self.draws(
            Self.plan(Self.window(1, 0, 0)), repair: corners,
            route: .composed(repair: corners, converts: true, copies: []),
            pointer: RegionRect(x: 44, y: 44, width: 18, height: 18))
        #expect(draws.runs.map(\.image) == [.composition, .pointerBlend, .target])
        #expect(draws.runs.map(\.load) == [.keep, .discard, .keep])
        #expect(draws.runs[1].area == RegionRect(x: 0, y: 0, width: 18, height: 18))
    }

    @Test func aColorOverEverythingIsClearedToAndNotDrawn() throws {
        var plan = FramePlan()
        plan.appendFillQuad(FillQuad(dst: PlanRect(Self.output), color: (0, 1, 0, 1)))
        plan.appendTextureQuad(Self.window(1, 0, 0))
        let whole = try Self.draws(plan)
        #expect(whole.run.load == .clear(SIMD4(0, 1, 0, 1)))
        #expect(whole.draws.quads.count == 1)
        let islands = Region(rectangles: [
            RegionRect(x: 0, y: 0, width: 10, height: 10),
            RegionRect(x: 100, y: 80, width: 10, height: 10),
        ])
        #expect(try Self.draws(plan, repair: islands).run.load == .keep)
    }

    /// The planner leaves out what a window hides, so where the window has no
    /// image the background shows, and never what the image held before.
    @Test func aMissingImageShowsTheBackgroundWhereItWouldHideOthers() throws {
        let ground = SIMD4<Float>(0.25, 0.5, 0.75, 1)
        let cover = Self.window(
            1, 0, 0, w: 200, h: 120, alpha: 1, opaque: PlanRect(Self.output))
        #expect(try Self.draws(Self.plan(cover)).run.load == .discard)
        let missing = try Self.draws(Self.plan(cover), missing: [Self.client(1)])
        #expect(missing.run.load == .clear(ground))
        #expect(missing.draws.quads.isEmpty)

        let islands = Region(rectangles: [
            RegionRect(x: 0, y: 0, width: 10, height: 10),
            RegionRect(x: 100, y: 80, width: 10, height: 10),
        ])
        let split = try Self.draws(
            Self.plan(cover), repair: islands, missing: [Self.client(1)])
        #expect(split.run.load == .keep)
        #expect(split.draws.quads.allSatisfy { $0.color == ground })
        #expect(split.draws.batches.map(\.replaces) == [true])
        // What shows through it anyway is drawn beneath it.
        let glass = try Self.draws(
            Self.plan(Self.window(1, 0, 0)), missing: [Self.client(1)])
        #expect(glass.draws.quads.isEmpty)
    }

    /// The stack covers all that the foreground is drawn over, so nothing the
    /// image held is loaded or cleared first.
    @Test func aRestoredStackReplacesWhatTheImageHeld() throws {
        var plan = FramePlan(FrameInfo(width: 200, height: 120))
        plan.beginAppearance(of: 1)
        plan.appendTextureQuad(Self.window(1, 0, 0))
        plan.beginAppearance(of: 2)
        plan.appendTextureQuad(Self.window(2, 30, 30))
        plan.cullOccludedOps()
        let below = try #require(
            plan.stationaryPrefix(since: plan.drawn.filter { $0.key.layer == 1 }))
        let group = try #require(
            FrameComposition.Group(
                below, of: plan, output: Self.output, repair: Region(Self.output), valid: Region(),
                paints: [:]))
        let graph = FrameGraph(
            .init(
                .retained(group), range: .standard, route: .direct, target: Self.output), of: plan)
        var draws = FrameDraws()
        try draws.draw(graph, of: plan, paints: [:], scale: 1, over: Self.ground) { _ in Self.image
        }
        #expect(draws.runs.map(\.image) == [.retained, .target])
        #expect(draws.runs.map(\.load) == [.clear(SIMD4(0.25, 0.5, 0.75, 1)), .discard])
        let batches = draws.batches[draws.runs[1].batches]
        #expect(batches.map(\.source) == [.image(.retained), .content(Self.client(2))])
        #expect(batches.map(\.replaces) == [true, false])
        let restored = draws.quads[try #require(batches.first).first]
        #expect(Self.texel(restored, 12, 34) == SIMD2(12.5, 34.5))
    }

    // MARK: - Where an image is read

    @Test(arguments: (0..<8).map { BufferTransform(rawValue: $0)! })
    func everyPixelReadsWhatTheClientStoredForIt(_ transform: BufferTransform) throws {
        // The client stored a picture of 60 by 40 from (10, 20) on.
        let stored =
            transform.swapsAxes
            ? PlanRect(x: 10, y: 20, w: 40, h: 60) : PlanRect(x: 10, y: 20, w: 60, h: 40)
        let plan = Self.plan(Self.window(1, 30, 50, src: stored, transform: transform))
        let quad = try #require(
            try Self.draws(plan, shown: .init(width: 80, height: 90)).draws.quads.first)
        #expect(quad.features.contains(.exact))
        for (x, y) in [(0, 0), (59, 0), (0, 39), (59, 39), (17, 5)] {
            let there = transform.apply(
                x: Double(x) + 0.5, y: Double(y) + 0.5, width: 60, height: 40)
            #expect(
                Self.texel(quad, 30 + Float(x), 50 + Float(y))
                    == SIMD2(10 + Float(there.x), 20 + Float(there.y)))
        }
    }

    @Test func aCutChangesNothingButTheArea() throws {
        // Its middle is too small to be drawn apart.
        let mask = RRectMask(
            rect: PlanRect(x: 10.5, y: 8, w: 90, h: 70), radii: (30, 30, 30, 30))
        let plan = Self.plan(Self.window(1, 10.5, 8.25, w: 91.5, h: 61, mask: mask))
        let whole = try #require(try Self.draws(plan).draws.quads.first)
        #expect(whole.features == [.image, .edges, .mask])
        #expect(whole.area == SIMD4(10, 8, 102, 70))
        let repair = Region(rectangles: [
            RegionRect(x: 12, y: 9, width: 7, height: 5),
            RegionRect(x: 90, y: 60, width: 30, height: 30),
        ])
        let cut = try Self.draws(plan, repair: repair).draws.quads.filter {
            $0.features.contains(.image)
        }
        #expect(cut.map(\.area) == [SIMD4(12, 9, 19, 14), SIMD4(90, 60, 102, 70)])
        for var piece in cut {
            piece.area = whole.area
            #expect(piece == whole)
        }
    }

    /// Only pixels near a rounded window's edges are tested against its mask.
    /// The rest hide what lies beneath where the window is opaque.
    @Test(arguments: [false, true])
    func theMiddleOfARoundedWindowIsDrawnWithoutItsMask(isOpaque: Bool) throws {
        let place = PlanRect(x: 20, y: 10, w: 100, h: 80)
        let mask = RRectMask(rect: place, radii: (0, 0, 9, 6))
        let draws = try Self.draws(
            Self.plan(
                Self.window(
                    1, 20, 10, w: 100, h: 80, src: nil, alpha: isOpaque ? 1 : 0.5, mask: mask,
                    opaque: isOpaque ? mask.middle(of: place) : nil))
        ).draws
        let pieces = draws.batches.filter { $0.source != nil }
            .flatMap { batch in
                draws.quads[batch.first..<batch.first + batch.count].map { (batch.replaces, $0) }
            }
            .filter { $0.1.features.contains(.image) }
        let plain = pieces.filter { !$0.1.features.contains(.mask) }
        #expect(plain.map(\.1.area) == [SIMD4(27, 11, 110, 89)])
        #expect(plain.map(\.0) == [isOpaque])
        let masked = pieces.filter { $0.1.features.contains(.mask) }
        #expect(masked.allSatisfy { !$0.0 && $0.1.mask == SIMD4(20, 10, 120, 90) })
        // Together they are the window, and no pixel is drawn twice.
        var covered = Region()
        for (_, quad) in pieces {
            let area = RegionRect(
                x: Int32(quad.area.x), y: Int32(quad.area.y),
                width: Int32(quad.area.z - quad.area.x), height: Int32(quad.area.w - quad.area.y))
            #expect(covered.intersection(Region(area)).isEmpty)
            covered.formUnion(area)
        }
        #expect(covered == Region(RegionRect(x: 20, y: 10, width: 100, height: 80)))
    }

    @Test func onlyWholePixelsShownOneForOneAreReadUnfiltered() throws {
        func features(_ quad: TextureQuad) throws -> FrameDraws.Features {
            try #require(try Self.draws(Self.plan(quad)).draws.quads.first).features
        }
        #expect(try features(Self.window(1, 4, 4)) == [.image, .exact])
        #expect(try features(Self.window(1, 4, 4, w: 61)) == .image)
        // An edge just off a pixel's takes in a pixel the source has none for.
        for off: Float in [0.005, -0.005] {
            #expect(try features(Self.window(1, 4 + off, 4)) == [.image, .edges])
            #expect(try features(Self.window(1, 4, 4, h: 40 + off)) == [.image, .edges])
            for source in [
                PlanRect(x: 10 + off, y: 20, w: 60, h: 40),
                PlanRect(x: 10, y: 20, w: 60 + off, h: 40),
            ] {
                #expect(try features(Self.window(1, 4, 4, src: source)) == .image)
            }
        }
    }

    /// Linear filtering takes in two pixels of an axis, so it reads all of an
    /// image that shrinks by less than a pixel.
    @Test func aClientShrunkByMoreThanAPixelIsAveraged() throws {
        func program(_ quad: TextureQuad) throws -> FrameDraws.Program {
            try #require(try Self.draws(Self.plan(quad)).draws.batches.first).program
        }
        #expect(try program(Self.window(1, 0, 0, w: 59, h: 39)) == .quad)
        #expect(try program(Self.window(1, 0, 0, w: 58, h: 40)) == .shrunk)
        #expect(try program(Self.window(1, 0, 0, w: 90, h: 60)) == .quad)
        // A quarter turn stores what is shown across in the image's rows.
        #expect(try program(Self.window(1, 0, 0, w: 40, h: 60, transform: .quarter)) == .quad)
        #expect(try program(Self.window(1, 0, 0, transform: .quarter)) == .shrunk)
        var painting = Self.window(1, 0, 0, w: 30, h: 20)
        painting.role = .paint
        #expect(try program(painting) == .quad)
    }

    /// A client's own colors change how its image is read and nothing else, in
    /// a frame and in a copy of its buffer.
    @Test func aClientsOwnColorsAreDecodedWhereverItIsShown() throws {
        let decoding = try #require(
            ColorDecoding(
                SurfaceColor(
                    space: .parametric(primaries: .displayP3, transfer: .curve(.power(2.2))))))
        let declared = FrameDraws.Shown(width: 100, height: 80, decoding: decoding)
        let plan = Self.plan(
            Self.window(1, 0, 0, w: 30, h: 20), Self.window(1, 40, 30, alpha: 1),
            Self.window(1, 80, 30, transform: .quarter))
        let plain = try Self.draws(plan).draws
        let decoded = try Self.draws(plan, shown: declared).draws
        #expect(decoded.quads.isEmpty)
        #expect(decoded.decoded.map(\.quad) == plain.quads)
        #expect(decoded.decoded.allSatisfy { $0.decoding == decoding })
        #expect(decoded.batches.map(\.program) == [.decoded])
        #expect(decoded.batches.map(\.count) == [3])

        let copy = FrameGraph.Copy(
            id: 9, source: RegionRect(x: 0, y: 0, width: 100, height: 80), width: 50, height: 40)
        let buffer = PlanTextureReference(role: .content, handle: .init(raw: 1))
        var copied = FrameDraws()
        try copied.draw(
            FrameGraph([copy], of: .client(buffer)), of: FramePlan(), paints: [:], scale: 1,
            over: Self.ground, copies: [copy]
        ) { _ in declared }
        #expect(copied.batches.map(\.program) == [.decoded])
        #expect(copied.batches.map(\.source) == [.content(Self.client(1))])
        #expect(copied.batches.map(\.replaces) == [true])
    }

    /// White is white in every space, at the brightness its encoding gives it.
    @Test func everyDecodingKeepsWhiteWhite() throws {
        let light = SurfaceTransfer.hybridLogGamma(
            referenceWhite: 200, peak: 1000, systemGamma: 1.2)
        let warm = DisplayPrimaries(
            red: DisplayPrimaries.sRGB.red, green: DisplayPrimaries.sRGB.green,
            blue: DisplayPrimaries.sRGB.blue, white: Chromaticity(x: 0.3457, y: 0.3585))
        let spaces: [(space: SurfaceColorSpace, white: Float)] = [
            (.parametric(primaries: .displayP3, transfer: .curve(.sRGB)), 1),
            (.parametric(primaries: warm, transfer: .curve(.linear)), 1),
            (
                .parametric(
                    primaries: .bt2020, transfer: .perceptualQuantizer(referenceWhite: 200)), 50
            ),
            (.parametric(primaries: .bt2020, transfer: light), 5),
            (
                // sRGB as its profile maps it to D50.
                .calibrated(
                    transfer: .curve(.sRGB),
                    toXYZ: [
                        0.4361, 0.3851, 0.1431, 0.2225, 0.7169, 0.0606, 0.0139, 0.0971, 0.7141,
                    ]), 1
            ),
        ]
        for (space, white) in spaces {
            let decoding = try #require(ColorDecoding(SurfaceColor(space: space)))
            let rows = [decoding.red, decoding.green, decoding.blue]
            for row in rows {
                let sum = row.x + row.y + row.z
                #expect(abs(sum / white - 1) < 0.002, "\(space): \(sum), not \(white)")
            }
            #expect(abs(rows.map(\.w).reduce(0, +) - 1) < 0.002)
        }
        #expect(ColorDecoding(SurfaceColor(space: .icc([0, 1, 2]))) == nil)
    }

    @Test func aSharedPaintingStopsWhereItsPlaceDoes() throws {
        let painting = TextureQuad(
            role: .paint, texture: .init(raw: 4), dst: PlanRect(x: 7, y: 9, w: 99, h: 80),
            src: nil, alpha: 1)
        let quad = try #require(try Self.draws(Self.plan(painting)).draws.quads.first)
        #expect(quad.area == SIMD4(7, 9, 106, 89))
        #expect(Self.texel(quad, 7, 9) == SIMD2(0.5, 0.5))
        #expect(Self.texel(quad, 105, 88) == SIMD2(98.5, 79.5))
        #expect(quad.features == [.image, .exact])
    }

    @Test func clippingGlyphsKeepsTheSameTexelsAndBatch() throws {
        func label(_ id: UInt64, _ x: Float) -> TextureQuad {
            TextureQuad(
                role: .paint, texture: .init(raw: id),
                dst: PlanRect(x: x, y: 10, w: 10, h: 8), src: nil, alpha: 1)
        }
        var shown = FrameDraws.Shown(width: 10, height: 8)
        shown.glyphRun = .init(
            page: 0,
            glyphs: [
                .init(area: RegionRect(x: -1, y: -2, width: 12, height: 12), dx: 17, dy: 22)
            ])
        let plan = Self.plan(label(4, 10), label(5, 20))
        let repair = Region(RegionRect(x: 15, y: 11, width: 8, height: 6))
        let draws = try Self.draws(plan, repair: repair, shown: shown).draws
        #expect(draws.batches.map(\.source) == [.glyphs(0)])
        #expect(draws.batches.map(\.program) == [.glyph])
        #expect(draws.quads.isEmpty)
        #expect(draws.glyphs.map(\.origin) == [SIMD2(15, 11), SIMD2(20, 11)])
        #expect(draws.glyphs.map(\.atlas) == [SIMD4(22, 23, 5, 6), SIMD4(17, 23, 3, 6)])
    }

    @Test func labelsCanPassDisjointSolidsButAllEarlierInkStillMatters() throws {
        func label(_ x: Float) -> TextureQuad {
            TextureQuad(
                role: .paint, texture: .init(raw: 4),
                dst: PlanRect(x: x, y: 10, w: 20, h: 8), src: nil, alpha: 1)
        }
        func solid(_ x: Float) -> FillQuad {
            FillQuad(dst: PlanRect(x: x, y: 10, w: 20, h: 8), color: (1, 0, 0, 0.5))
        }
        var plan = Self.plan()
        plan.appendFillQuad(solid(10))
        plan.appendTextureQuad(label(10))
        // The second background touches the first label and covers the second.
        plan.appendFillQuad(solid(30))
        plan.appendTextureQuad(label(30))
        // Overlap the first label by one pixel, missing the most recent one.
        plan.appendFillQuad(solid(-9))
        plan.appendTextureQuad(label(50))
        var shown = FrameDraws.Shown(width: 20, height: 8)
        shown.glyphRun = .init(
            page: 1,
            glyphs: [.init(area: RegionRect(x: 0, y: 0, width: 20, height: 8), dx: 0, dy: 0)])
        let draws = try Self.draws(plan, shown: shown).draws
        #expect(draws.batches.map(\.program) == [.quad, .glyph, .quad, .glyph])
        #expect(draws.batches.map(\.first) == [0, 0, 2, 2])
        #expect(draws.batches.map(\.count) == [2, 2, 1, 1])
    }

    @Test func glyphsAndOverlappingColorsKeepOrderAcrossRecordStreams() throws {
        let label = TextureQuad(
            role: .paint, texture: .init(raw: 4),
            dst: PlanRect(x: 10, y: 10, w: 20, h: 8), src: nil, alpha: 1)
        var plan = Self.plan(label)
        plan.appendFillQuad(
            FillQuad(dst: PlanRect(x: 12, y: 12, w: 3, h: 3), color: (1, 0, 0, 0.5)))
        plan.appendTextureQuad(label)
        var shown = FrameDraws.Shown(width: 20, height: 8)
        shown.glyphRun = .init(
            page: 1,
            glyphs: [
                .init(area: RegionRect(x: 0, y: 0, width: 20, height: 8), dx: 1004, dy: 1016)
            ])
        let draws = try Self.draws(plan, shown: shown).draws
        #expect(draws.batches.map(\.program) == [.glyph, .quad, .glyph])
        #expect(draws.batches.map(\.first) == [0, 0, 1])
        #expect(draws.glyphs.count == 2 && draws.quads.count == 1)
        #expect(draws.glyphs.last?.atlas == SIMD4(1004, 1016, 20, 8))
    }

    @Test func retainedAndForegroundPaintingsEachStartAtIndexZero() throws {
        var plan = FramePlan(FrameInfo(width: 200, height: 120))
        for id: UInt64 in [1, 2] {
            plan.beginAppearance(of: id)
            plan.appendTextureQuad(
                TextureQuad(
                    role: .paint, texture: .init(raw: id),
                    dst: PlanRect(x: Float(id) * 30, y: 0, w: 20, h: 8), src: nil, alpha: 1))
        }
        plan.cullOccludedOps()
        let below = try #require(
            plan.stationaryPrefix(since: plan.drawn.filter { $0.key.layer == 1 }))
        let group = try #require(
            FrameComposition.Group(
                below, of: plan, output: Self.output, repair: Region(Self.output), valid: Region(),
                paints: [:]))
        let graph = FrameGraph(
            .init(
                .retained(group), range: .standard, route: .direct, target: Self.output), of: plan)
        let bottom = FrameDraws.Shown(width: 20, height: 8, place: .init(page: 3, x: 0, y: 0))
        let top = FrameDraws.Shown(width: 20, height: 8, place: .init(page: 7, x: 0, y: 0))
        var draws = FrameDraws()
        try draws.draw(
            graph, of: plan, paints: [:], scale: 1, over: Self.ground,
            paintings: .init(foreground: [top], retained: [bottom])
        ) { _ in nil }
        #expect(draws.batches.map(\.source) == [.page(3), .image(.retained), .page(7)])
    }

    @Test func aMissingPaintingKeepsTheIndicesOfSharedAndSplitDraws() throws {
        func cell(_ id: UInt64, _ x: Float) -> TextureQuad {
            TextureQuad(
                role: .paint, texture: .init(raw: id),
                dst: PlanRect(x: x, y: 0, w: 20, h: 8), src: nil, alpha: 1)
        }
        let plan = Self.plan(cell(9, 0), cell(4, 30), cell(4, 60))
        let repair = Region(rectangles: [
            RegionRect(x: 0, y: 0, width: 35, height: 8),
            RegionRect(x: 40, y: 0, width: 40, height: 8),
        ])
        let scene = FrameComposition(plan, output: Self.output, repair: repair)
        try #require(scene.paintings.map { $0.reference.handle.raw } == [9, 4])
        var shown = FrameDraws.Shown(width: 20, height: 8)
        shown.glyphRun = .init(
            page: 2,
            glyphs: [
                .init(area: RegionRect(x: 0, y: 0, width: 20, height: 8), dx: 0, dy: 0)
            ])
        let graph = FrameGraph(scene, of: plan, for: [])
        var draws = FrameDraws()
        try draws.draw(
            graph, of: plan, paints: [:], scale: 1, over: Self.ground,
            paintings: .init(foreground: [nil, shown])
        ) { _ in
            Issue.record("A painting was looked up as an external image")
            return nil
        }
        #expect(draws.glyphs.map(\.origin) == [SIMD2(30, 0), SIMD2(40, 0), SIMD2(60, 0)])
    }

    @Test func aGlyphRunJoinsOnlyItsVisibleQuadsAcrossRepairPieces() throws {
        let plan = Self.plan(
            TextureQuad(
                role: .paint, texture: .init(raw: 4),
                dst: PlanRect(x: 10, y: 10, w: 20, h: 8), src: nil, alpha: 1))
        var shown = FrameDraws.Shown(width: 20, height: 8)
        shown.glyphRun = .init(
            page: 2,
            glyphs: [
                .init(area: RegionRect(x: -1, y: 0, width: 6, height: 8), dx: 30, dy: 5),
                .init(area: RegionRect(x: 5, y: 0, width: 5, height: 8), dx: 12, dy: 6),
                .init(area: RegionRect(x: 10, y: 0, width: 3, height: 8), dx: 40, dy: 7),
                .init(area: RegionRect(x: 13, y: 0, width: 9, height: 8), dx: 60, dy: 8),
            ])
        let repair = Region(rectangles: [
            RegionRect(x: 12, y: 11, width: 6, height: 5),
            RegionRect(x: 25, y: 11, width: 5, height: 5),
        ])
        let draws = try Self.draws(plan, repair: repair, shown: shown).draws
        let batches = draws.batches.filter { $0.source == .glyphs(2) }
        try #require(batches.count == 1)
        let batch = batches[0]
        try #require(batch.count == 3)
        let ink = draws.glyphs[batch.first..<(batch.first + batch.count)]
        #expect(ink.map(\.origin) == [SIMD2(12, 11), SIMD2(15, 11), SIMD2(25, 11)])
        #expect(
            ink.map(\.atlas) == [
                SIMD4(32, 6, 3, 5), SIMD4(17, 7, 3, 5), SIMD4(75, 9, 5, 5),
            ])
    }

    /// A painting on a page shows as it would from an image of its own, never
    /// reads what lies beside it, and shares a batch with others there.
    @Test(arguments: [Float(0), 0.25])
    func paintingsOnAPageTakeOneBatch(_ offset: Float) throws {
        func label(_ raw: UInt64, _ y: Float) -> TextureQuad {
            TextureQuad(
                role: .paint, texture: .init(raw: raw),
                dst: PlanRect(x: 5 + offset, y: y + offset, w: 100, h: 30), src: nil, alpha: 0.5,
                maskRRect: nil)
        }
        let plan = Self.plan(label(4, 10), label(5, 60))
        let alone = try Self.draws(plan, shown: .init(width: 100, height: 30)).draws
        #expect(alone.batches.count == 2)
        let place = FrameDraws.Place(page: 9, x: 40, y: 72)
        let paged = try Self.draws(
            plan, shown: .init(width: 100, height: 30, place: place)
        ).draws
        #expect(paged.batches.map(\.source) == [.page(9)])
        #expect(paged.batches.map(\.count) == [2])
        for (own, shared) in zip(alone.quads, paged.quads) {
            #expect(shared.area == own.area && shared.features == own.features)
            #expect(shared.texels == own.texels + SIMD4(40, 72, 40, 72))
            #expect(
                Self.texel(shared, 30, 20) == Self.texel(own, 30, 20) + SIMD2(40, 72))
        }
    }

    /// Each tile reads the pixels it would of one large image, up to a seam
    /// they share out between them, and only the painting's own edges and mask
    /// cut it.
    @Test(arguments: [Float(0), 0.25])
    func tilesShowWhatOneImageWould(_ offset: Float) throws {
        let (width, height) = (Int32(4096), Int32(2048))
        let production = PaintProduction(
            layerID: 1, revision: 4,
            content: .init(commands: [], width: Float(width), height: Float(height)), scale: 1,
            localDamage: nil)
        let place = PlanRect(
            x: offset - 1000, y: offset - 1000, w: Float(width), h: Float(height))
        // Its middle is too small to be drawn apart.
        let mask = RRectMask(
            rect: PlanRect(x: offset, y: offset, w: 130, h: 100), radii: (50, 50, 50, 50))
        let plan = Self.plan(
            TextureQuad(
                role: .paint, texture: .init(raw: 4), dst: place, src: nil, alpha: 0.5,
                maskRRect: mask))
        let tiles = try #require(
            production.tiles(
                showing: PlanRect(
                    x: 1000 / Float(width), y: 1000 / Float(height), w: 200 / Float(width),
                    h: 120 / Float(height))))
        #expect(tiles.count == 4)
        let whole = try #require(
            try Self.draws(plan, shown: .init(width: width, height: height)).draws.quads.first)
        let drawn = try Self.draws(
            plan, shown: .init(width: width, height: height, tiles: tiles)
        ).draws

        var shown = Region()
        for (index, batch) in drawn.batches.enumerated() {
            let texture = FrameComposition.Content.texture(
                .init(role: .paint, handle: .init(raw: 4)))
            #expect(batch.source == .content(texture, tile: index))
            #expect(batch.count == 1 && !batch.replaces)
            let quad = drawn.quads[batch.first]
            let area = try #require(
                PlanRect(
                    x: quad.area.x, y: quad.area.y, w: quad.area.z - quad.area.x,
                    h: quad.area.w - quad.area.y
                ).wholePixels)
            #expect(Region(area).intersection(shown).isEmpty)
            shown.formUnion(Region(area))
            #expect(quad.features == whole.features)
            #expect(quad.edges == whole.edges && quad.mask == whole.mask)
            #expect(quad.radii == whole.radii && quad.color == whole.color)
            let held = tiles[index].held
            for (x, y) in [(quad.area.x, quad.area.y), (quad.area.z - 1, quad.area.w - 1)] {
                #expect(
                    Self.texel(quad, x, y) + SIMD2(Float(held.x), Float(held.y))
                        == Self.texel(whole, x, y))
                // Filtering finds each neighbor it blends in the tile itself.
                let texel = Self.texel(quad, x, y)
                #expect(texel.x >= 0.5 && texel.x <= Float(held.width) - 0.5)
                #expect(texel.y >= 0.5 && texel.y <= Float(held.height) - 0.5)
            }
        }
        #expect(shown == Region(RegionRect(x: 0, y: 0, width: 200, height: 120)))
    }

    /// Only the tiles that are there are drawn, each from its own image.
    @Test func aMissingTileLeavesItsPlaceAlone() throws {
        let content = PaintContentStore.Content(commands: [], width: 4096, height: 2048)
        let production = PaintProduction(
            layerID: 1, revision: 4, content: content, scale: 1, localDamage: nil)
        let tiles = try #require(
            production.tiles(showing: PlanRect(x: 0, y: 0, w: 1100 / 4096, h: 0.01)))
        #expect(tiles.count == 2)
        let plan = Self.plan(
            TextureQuad(
                role: .paint, texture: .init(raw: 4),
                dst: PlanRect(x: -960, y: 0, w: 4096, h: 2048), src: nil, alpha: 1))
        let quads = try Self.draws(
            plan, shown: .init(width: 4096, height: 2048, tiles: [tiles[1]])
        ).draws.quads.filter { $0.features.contains(.image) }
        #expect(quads.map(\.area) == [SIMD4(64, 0, 200, 120)])
    }

    @Test func readsStayInsideTheSourceAndTheImage() throws {
        func texels(_ source: PlanRect) throws -> SIMD4<Float> {
            let quad = Self.window(1, 0, 0, src: source)
            return try #require(try Self.draws(Self.plan(quad)).draws.quads.first).texels
        }
        #expect(try texels(PlanRect(x: 10, y: 20, w: 60, h: 40)) == SIMD4(10.5, 20.5, 69.5, 59.5))
        #expect(try texels(PlanRect(x: 90, y: 20, w: 30, h: 40)) == SIMD4(90.5, 20.5, 99.5, 59.5))
        // All that shows of it is less than a pixel, and it reads no other.
        #expect(try texels(PlanRect(x: 3.25, y: 0, w: 0.5, h: 80)) == SIMD4(3.5, 0.5, 3.5, 79.5))
    }

    // MARK: - Shapes

    @Test func aStyleCarriesItsBordersAndCornersPremultiplied() throws {
        var plan = FramePlan()
        plan.appendVisualStyle(
            VisualStyleQuad(
                dst: PlanRect(x: 10, y: 10, w: 40, h: 20), backgroundColor: (1, 0.5, 0, 0.5),
                borderWidths: (2, 0, -1, 90), borderTopColor: (1, 1, 1, 1),
                borderRightColor: (0, 0, 0, 0), borderBottomColor: (0, 0, 0, 0),
                borderLeftColor: (0, 1, 0, 0.5), cornerRadii: (20, 20, 0, 0), alpha: 0.5))
        let drawn = try Self.draws(plan).draws
        let style = try #require(drawn.styled.first)
        #expect(style.background == SIMD4(0.25, 0.125, 0, 0.25))
        #expect(style.top == SIMD4(repeating: 0.5))
        #expect(style.left == SIMD4(0, 0.25, 0, 0.25))
        #expect(style.widths == SIMD4(2, 0, 0, 40))
        #expect(style.radii == SIMD4(20, 20, 0, 0))
        #expect(
            drawn.batches == [
                .init(program: .styled, replaces: false, source: nil, first: 0, count: 1)
            ])
    }

    /// A background without a border that shows is the color it is, in the batch
    /// of whatever is beside it.
    @Test func aStyleWithoutABorderIsAColor() throws {
        func draws(_ radius: Float, x: Float = 10, border: Float4) throws -> FrameDraws {
            var plan = FramePlan()
            plan.appendVisualStyle(
                VisualStyleQuad(
                    dst: PlanRect(x: x, y: 10, w: 40, h: 20), backgroundColor: (1, 0.5, 0, 0.5),
                    borderWidths: (border.3 > 0 ? 0 : 3, 0, 0, 0), borderTopColor: border,
                    borderRightColor: border, borderBottomColor: border, borderLeftColor: border,
                    cornerRadii: (radius, radius, radius, radius), alpha: 0.5))
            plan.appendTextureQuad(Self.window(1, 80, 0))
            return try Self.draws(plan).draws
        }
        for border in [(1, 1, 1, 1), (1, 1, 1, 0)] as [Float4] {
            let square = try draws(0, border: border)
            #expect(square.styled.isEmpty && square.batches.map(\.count) == [2])
            #expect(square.quads.first?.color == SIMD4(0.25, 0.125, 0, 0.25))
            #expect(square.quads.first?.features == [])
            let between = try #require(try draws(0, x: 10.5, border: border).quads.first)
            #expect(between.features == .edges && between.edges == SIMD4(10.5, 10, 50.5, 30))
            let round = try draws(6, border: border)
            #expect(round.styled.isEmpty && round.batches.map(\.count) == [2])
            #expect(round.quads.first?.features == .mask)
            #expect(round.quads.first?.mask == SIMD4(10, 10, 50, 30))
            #expect(round.quads.first?.radii == SIMD4(repeating: 6))
        }
    }

    /// A large border is drawn along its sides alone. What it surrounds is the
    /// color of the background, which hides what lies beneath where it is
    /// opaque, or nothing.
    @Test(arguments: [Float(0), 0.5, 1])
    func aBordersMiddleIsItsBackground(alpha: Float) throws {
        var plan = FramePlan()
        plan.appendVisualStyle(
            VisualStyleQuad(
                dst: PlanRect(x: 10, y: 10, w: 160, h: 100), backgroundColor: (1, 0.5, 0, alpha),
                borderWidths: (1, 2, 3, 4), borderTopColor: (1, 1, 1, 1),
                borderRightColor: (1, 1, 1, 1), borderBottomColor: (1, 1, 1, 1),
                borderLeftColor: (1, 1, 1, 1), cornerRadii: (8, 6, 5, 7), alpha: 1))
        let draws = try Self.draws(plan).draws
        // A pixel within the border, and beyond the corners along the top.
        let middle = SIMD4<Float>(23, 12, 161, 106)
        let plain = draws.batches.filter { $0.program == .quad || $0.program == .fill }
            .flatMap { draws.quads[$0.first..<$0.first + $0.count] }
            .filter { $0.color == SIMD4(alpha, 0.5 * alpha, 0, alpha) }
        #expect(plain.map(\.area) == (alpha > 0 ? [middle] : []))
        #expect(draws.batches.contains { $0.program == .fill } == (alpha == 1))
        var covered = Region()
        for style in draws.styled {
            let area = RegionRect(
                x: Int32(style.area.x), y: Int32(style.area.y),
                width: Int32(style.area.z - style.area.x),
                height: Int32(style.area.w - style.area.y))
            #expect(covered.intersection(Region(area)).isEmpty)
            covered.formUnion(area)
        }
        let whole = Region(RegionRect(x: 10, y: 10, width: 160, height: 100))
        let hole = Region(RegionRect(x: 23, y: 12, width: 138, height: 94))
        #expect(covered == whole.subtracting(hole))
    }

    /// CSS shrinks all the corners together until none overlap.
    @Test func cornersThatOverlapShrinkTogether() throws {
        let mask = RRectMask(rect: PlanRect(x: 0, y: 0, w: 60, h: 40), radii: (60, 20, 0, 20))
        let quad = try #require(
            try Self.draws(Self.plan(Self.window(1, 0, 0, mask: mask))).draws.quads.first)
        #expect(quad.radii == SIMD4(30, 10, 0, 10))
    }

    // MARK: - Paintings drawn in place

    /// A window's small drawings are many, so what goes in one draw matters.
    @Test func aPaintingsPlainShapesAndImagesGoInOneDraw() throws {
        let draws = try Self.painted([
            Self.shape(0, 0, 100, 60), Self.shape(10, 10, 30, 20, radius: 6),
            PaintCommand(kind: .image, x: 50, y: 10, w: 40, h: 40, imageHandle: 77),
            Self.shape(5, 5, 90, 1),
        ])
        #expect(draws.batches.map(\.program) == [.quad])
        #expect(draws.batches.map(\.count) == [4])
        #expect(draws.batches.first?.source == .content(.image(77)))
        #expect(draws.quads.map(\.features) == [[], .mask, .image, []])
        #expect(draws.quads.first?.area == SIMD4(20, 30, 120, 90))
        #expect(draws.quads.first?.color == SIMD4(0.5, 0.25, 0, 0.5))
        #expect(draws.quads[1].mask == SIMD4(30, 40, 60, 60))
        #expect(draws.quads[1].radii == SIMD4(repeating: 6))
        // The image is 100 by 80, and is stretched over its place.
        #expect(Self.texel(draws.quads[2], 70, 40) == SIMD2(1.25, 1))
    }

    /// An image asked for its nearest pixels reads the texel under each
    /// pixel's center, whatever its size, where another is filtered.
    @Test func anImageDrawnWithItsNearestPixelsFiltersNothing() throws {
        func features(_ flags: PaintCommandFlags) throws -> FrameDraws.Features? {
            try Self.painted([
                PaintCommand(
                    kind: .image, flags: flags, x: 50, y: 10, w: 40, h: 40, imageHandle: 77)
            ]).quads.first?.features
        }
        #expect(try features(.default) == .image)
        #expect(try features([.antialias, .nearestImage]) == [.image, .exact])
    }

    /// Lengths scale with the output, and rules and strokes take whole pixels,
    /// as they do in a painting's texture.
    @Test func aPaintingIsDrawnAtTheOutputsScale() throws {
        let place = PlanRect(x: 20, y: 30, w: 125, h: 75)
        let draws = try Self.painted(
            [Self.shape(10, 10, 40, 1), Self.shape(20, 20, 40, 20, radius: 4, stroke: 2)],
            at: place, scale: 1.25)
        // From 12.5 to 62.5 across and 12.5 to 13.75 down, on whole pixels.
        #expect(draws.quads.first?.features == [])
        let rule = try #require(draws.quads.first).area
        #expect(rule.w - rule.y == 1)
        #expect(draws.batches.map(\.program) == [.quad, .shape])
        let ring = try #require(draws.quads.last)
        #expect(ring.features == .hollow)
        // 2.5 pixels thick is drawn as whole pixels, the same on every side.
        let width = ring.texels - ring.edges
        #expect(width.x == width.x.rounded() && width.x > 0)
        #expect(width == SIMD4(width.x, width.x, -width.x, -width.x))
        #expect(ring.edges == ring.edges.rounded(.toNearestOrEven))
    }

    /// An opaque color is written without reading what it hides. One small
    /// enough costs less blended with its neighbors than in a draw of its own.
    @Test func onlyALargeOpaqueShapeReplacesWhatItCovers() throws {
        let opaque = Color(r: 0, g: 1, b: 0, a: 1)
        func batches(_ command: PaintCommand, alpha: Float = 1) throws -> [Bool] {
            try Self.painted([command, Self.shape(1, 1, 4, 4)], alpha: alpha).batches
                .map(\.replaces)
        }
        #expect(try batches(Self.shape(0, 0, 100, 60, color: opaque)) == [true, false])
        #expect(try batches(Self.shape(0, 0, 100, 60, color: opaque), alpha: 0.5) == [false])
        #expect(try batches(Self.shape(0, 0, 40, 40, color: opaque)) == [false])
        #expect(try batches(Self.shape(0, 0, 100, 60, radius: 4, color: opaque)) == [false])
    }

    @Test func aPaintingOverEverythingIsClearedTo() throws {
        let content = PaintContentStore.Content(
            commands: [
                Self.shape(0, 0, 200, 120, color: Color(r: 0, g: 1, b: 0, a: 1)),
                Self.shape(9, 9, 9, 9),
            ], width: 200, height: 120)
        let plan = Self.plan(
            TextureQuad(
                role: .paint, texture: .init(raw: 4), dst: PlanRect(Self.output), src: nil,
                alpha: 1))
        let (draws, run) = try Self.draws(plan, paints: [.init(raw: 4): content])
        #expect(run.load == .clear(SIMD4(0, 1, 0, 1)))
        #expect(draws.quads.count == 1)
    }

    /// Nothing is drawn where a border leaves a large hole.
    @Test func aBorderSkipsTheHoleItLeaves() throws {
        func covered(_ command: PaintCommand) throws -> [SIMD4<Float>] {
            try Self.painted(
                [command], at: PlanRect(x: 0, y: 0, w: 200, h: 120), scale: 2
            ).quads.map(\.area)
        }
        let areas = try covered(Self.shape(1, 1, 98, 58, radius: 8, stroke: 2))
        #expect(areas.count == 4)
        let pixels = areas.reduce(Float(0)) { $0 + ($1.z - $1.x) * ($1.w - $1.y) }
        #expect(pixels < 200 * 120 / 2)
        // None of what is left out lies on the stroke or its corners.
        for area in areas { #expect(all(area .>= 0)) }
        #expect(try covered(Self.shape(10, 10, 20, 20, stroke: 2)).count == 1)
    }

    /// Where a command turns, its own space decides what a pixel is part of.
    @Test func aTurnedShapeKeepsItsOwnSpace() throws {
        let turn = PaintTransform(a: 0, b: 2, c: -2, d: 0, tx: 50, ty: 10)
        let quarter = try Self.painted([Self.shape(0, 0, 20, 10, transform: turn)])
        // A quarter turn's sides are still along the pixels.
        #expect(quarter.batches.map(\.program) == [.quad])
        #expect(quarter.quads.first?.area == SIMD4(50, 40, 70, 80))

        let slanted = PaintTransform(a: 0.6, b: 0.8, c: -0.8, d: 0.6, tx: 50, ty: 10)
        let draws = try Self.painted([Self.shape(0, 0, 20, 10, transform: slanted)])
        let quad = try #require(draws.quads.first)
        #expect(draws.batches.map(\.program) == [.shape])
        #expect(quad.edges == SIMD4(0, 0, 20, 10))
        // (10, 5) lies at (6 - 4 + 50, 8 + 3 + 10) in the painting.
        let there = Self.texel(quad, 71.5, 50.5)
        #expect(abs(there.x - 10) < 0.001 && abs(there.y - 5) < 0.001)
        #expect(quad.area == SIMD4(62, 40, 82, 62))
    }

    /// A repair cuts what is drawn and changes nothing else about it.
    @Test func aCutPaintingDrawsAsItDoesWhole() throws {
        let commands = [
            Self.shape(3.3, 4.7, 60, 30, radius: 7),
            Self.shape(10, 10, 70, 40, radius: 3, stroke: 3),
            PaintCommand(kind: .image, x: 50, y: 10, w: 40, h: 40, imageHandle: 77),
        ]
        let whole = try Self.painted(commands).quads
        let repair = RegionRect(x: 40, y: 42, width: 50, height: 20)
        let cut = try Self.painted(commands, repair: Region(repair)).quads
        #expect(cut.count == whole.count)
        for (var piece, original) in zip(cut, whole) {
            #expect(piece.area.x >= 40 && piece.area.y >= 42)
            #expect(piece.area.z <= 90 && piece.area.w <= 62)
            piece.area = original.area
            #expect(piece == original)
        }
    }

    @Test func aPaintingsMissingImageLeavesTheRestDrawn() throws {
        let content = PaintContentStore.Content(
            commands: [
                Self.shape(0, 0, 10, 10),
                PaintCommand(kind: .image, x: 50, y: 10, w: 40, h: 40, imageHandle: 77),
                Self.shape(20, 0, 10, 10),
            ], width: 100, height: 60)
        let plan = Self.plan(
            TextureQuad(
                role: .paint, texture: .init(raw: 4), dst: PlanRect(x: 0, y: 0, w: 100, h: 60),
                src: nil, alpha: 1))
        let draws = try Self.draws(
            plan, paints: [.init(raw: 4): content], missing: [.image(77)]
        ).draws
        #expect(draws.quads.count == 2)
        #expect(draws.batches.map(\.source) == [nil])
    }

    /// Text comes as an image that a painter filled.
    @Test func textIsDrawnFromATexture() throws {
        let label = PaintCommand(kind: .textLayout, w: 40, h: 16, textLayoutHandle: 5)
        let content = PaintContentStore.Content(commands: [label], width: 100, height: 60)
        let plan = Self.plan(
            TextureQuad(
                role: .paint, texture: .init(raw: 4), dst: PlanRect(x: 0, y: 0, w: 100, h: 60),
                src: nil, alpha: 1))
        let draws = try Self.draws(plan, paints: [.init(raw: 4): content]).draws
        #expect(
            draws.batches.map(\.source)
                == [.content(.texture(.init(role: .paint, handle: .init(raw: 4))))])
    }

    // MARK: - Materials

    /// Each step samples the pixels of the last where the pyramid says they
    /// lie, though the images hold only a part of every size.
    @Test func aMaterialGoesDownAndUpThroughImagesOfItsOwn() throws {
        var plan = FramePlan(FrameInfo(outputId: 1, width: 200, height: 120))
        plan.appendTextureQuad(Self.window(1, 0, 0))
        plan.appendBackdropExecSpec(
            ExecSpec(
                layerId: 9, groupId: 9, region: PlanRect(x: 90.5, y: 40, w: 40, h: 30),
                shape: .rrect(rect: (90.5, 40, 40, 30), radii: (4, 5, 6, 7)), mask: .none,
                tintRgba: (1, 0.5, 0, 0.5), tintBlend: 0.5, alpha: 0.75,
                blur: DualKawase(levels: 2, offset: 3), saturation: 1.25, noise: 0.03))
        plan.appendFillQuad(
            FillQuad(dst: PlanRect(x: 95, y: 45, w: 9, h: 9), color: (1, 0, 0, 0.5)))
        let draws = try Self.draws(plan).draws
        let filter = try #require(plan.resourceSummary.backdrops.first)
        let blur = try #require(filter.blur)
        let finish = blur.finish(writing: filter.writes, width: 200, height: 120)
        let pyramid = blur.pyramid(filtering: finish.reads, width: 200, height: 120)

        #expect(
            draws.runs.map(\.image) == [
                .target, .level(1, beneath: 1), .level(2, beneath: 1), .filtered, .target,
            ])
        let steps = draws.batches.filter {
            [.descend, .ascend, .glass].contains($0.program)
        }
        #expect(steps.map(\.program) == [.descend, .descend, .ascend, .glass])
        #expect(steps.map(\.replaces) == [true, true, true, false])
        #expect(
            steps.map(\.source) == [
                .image(.target), .image(.level(1, beneath: 1)), .image(.level(2, beneath: 1)),
                .image(.filtered),
            ])
        // The scene and the half size are whole. The others hold what the
        // steps between them take.
        let below = try [1, 2].map { try #require(pyramid.scratch(at: $0)) }
        let images = [
            (pyramid.grids[0], below[0]), (below[0], below[1]), (below[1], pyramid.grids[1]),
            (pyramid.grids[1], pyramid.grids[0]),
        ]
        for ((step, batch), (source, target)) in zip(
            zip(pyramid.steps + finish.steps, steps), images)
        {
            #expect(batch.count == 1)
            let quad = draws.quads[batch.first]
            let from = SIMD2<Float>(Float(source.x), Float(source.y))
            let left = Float(step.writes.x - target.x)
            let top = Float(step.writes.y - target.y)
            let size = SIMD2<Float>(Float(step.writes.width), Float(step.writes.height))
            #expect(quad.area == SIMD4(left, top, left + size.x, top + size.y))
            let first = Self.texel(quad, left, top) + from
            let center = SIMD2<Float>(Float(step.writes.x) + 0.5, Float(step.writes.y) + 0.5)
            let expected = center * pyramid.ratio(of: step)
            #expect(abs(first.x - expected.x) < 1e-3 && abs(first.y - expected.y) < 1e-3)
            #expect(SIMD2(quad.edges.x, quad.edges.y) == pyramid.reach(of: step))
            #expect(
                quad.texels
                    == SIMD4(0.5, 0.5, Float(source.width) - 0.5, Float(source.height) - 0.5))
        }

        let glass = draws.quads[steps[3].first]
        #expect(glass.color == SIMD4(0.25, 0.125, 0, 0.25))
        #expect(glass.edges.z == 1.25 && glass.edges.w == 0.75 && glass.row.w == 0.03)
        #expect(glass.mask == SIMD4(90.5, 40, 130.5, 70))
        #expect(glass.radii == SIMD4(4, 5, 6, 7))
        #expect(glass.features.contains(.limited))
    }

    /// A clear blur takes its steps through images that hold only what each
    /// draws, and is cut and faded where it is laid over the scene. A narrow one
    /// is not halved, and shows the last image pixel for pixel.
    @Test func aClearBlurGoesThroughImagesOfItsOwn() throws {
        for (sigma, programs) in [
            (2, [.gaussian, .gaussian, .quad]),
            (10, [.halve, .halve, .gaussian, .gaussian, .enlarge]),
        ] as [(Float, [FrameDraws.Program])] {
            var plan = FramePlan(FrameInfo(outputId: 1, width: 200, height: 120))
            plan.appendTextureQuad(Self.window(1, 0, 0))
            plan.appendBackdropExecSpec(
                ExecSpec(
                    clearBlurSigma: sigma, layerId: 9, groupId: 9,
                    region: PlanRect(x: 90.5, y: 40, w: 40, h: 30),
                    shape: .rrect(rect: (90.5, 40, 40, 30), radii: (4, 5, 6, 7)), mask: .none,
                    alpha: 0.75))
            plan.appendFillQuad(
                FillQuad(dst: PlanRect(x: 95, y: 45, w: 9, h: 9), color: (1, 0, 0, 0.5)))
            let draws = try Self.draws(plan).draws
            let filter = try #require(plan.resourceSummary.backdrops.first)
            let blur = try #require(filter.clear)
            let steps = blur.steps(drawing: filter.writes, of: Self.output)
            let levels = steps.indices.map { FrameGraph.Resource.level($0 + 1, beneath: 1) }
            #expect(draws.runs.map(\.image) == [.target] + levels + [.target])
            let made = draws.runs.dropFirst().prefix(steps.count).map {
                draws.batches[$0.batches]
            }
            #expect(made.allSatisfy { $0.count == 1 && $0.first?.replaces == true })
            // It begins what is drawn over the scene once more.
            let above = try #require(draws.runs.last)
            let end = try #require(draws.batches[above.batches].first)
            #expect(!end.replaces)
            let batches = made.compactMap(\.first) + [end]
            #expect(batches.map(\.program) == programs)
            #expect(batches.map(\.source) == ([.target] + levels).map { .image($0) })

            var held = Self.output
            for (step, batch) in zip(steps, batches) {
                let quad = draws.quads[batch.first]
                #expect(
                    quad.area
                        == SIMD4(0, 0, Float(step.writes.width), Float(step.writes.height)))
                let ratio: Float = step.kind == .halve ? 2 : 1
                let first = Self.texel(quad, 0, 0)
                #expect(first.x == (Float(step.writes.x) + 0.5) * ratio - Float(held.x))
                #expect(first.y == (Float(step.writes.y) + 0.5) * ratio - Float(held.y))
                #expect(
                    quad.texels
                        == SIMD4(0.5, 0.5, Float(held.width) - 0.5, Float(held.height) - 0.5))
                switch step.kind {
                case .halve: #expect(quad.edges == SIMD4(0.75, 0.75, 0, 0))
                case .alongRows, .alongColumns:
                    let along = step.kind == .alongRows ? SIMD2<Float>(1, 0) : SIMD2(0, 1)
                    #expect(quad.edges.lowHalf == along)
                    let pairs = [
                        quad.edges.highHalf, quad.mask.lowHalf, quad.mask.highHalf,
                        quad.radii.lowHalf, quad.radii.highHalf, quad.color.lowHalf,
                        quad.color.highHalf,
                    ]
                    #expect(quad.row.w == blur.samples.center)
                    #expect(Array(pairs.prefix { $0.y > 0 }) == blur.samples.pairs)
                }
                held = step.writes
            }
            let last = draws.quads[end.first]
            #expect(last.area == FrameDraws.edges(filter.writes))
            #expect(last.mask == SIMD4(90.5, 40, 130.5, 70))
            #expect(last.radii == SIMD4(4, 5, 6, 7))
            #expect(last.color == SIMD4(repeating: 0.75))
            #expect(last.features.contains(.exact) == (sigma == 2))
            #expect(last.features.isSuperset(of: [.image, .mask]))
            let ratio = Float(1 << blur.levels)
            let first = Self.texel(last, 0, 0)
            #expect(first == SIMD2(0.5 / ratio - Float(held.x), 0.5 / ratio - Float(held.y)))
        }
    }

    /// A material that finds all it samples filtered is drawn with the rest of
    /// the scene, beneath what follows. Its middle replaces what is there, and
    /// its rounded rim blends over the background.
    @Test func aKeptMaterialIsDrawnInItsPlace() throws {
        var plan = FramePlan(FrameInfo(outputId: 1, width: 200, height: 120))
        plan.appendBackdropExecSpec(
            ExecSpec(
                layerId: 9, groupId: 9, region: PlanRect(x: 20, y: 20, w: 100, h: 60),
                shape: .rrect(rect: (20, 20, 100, 60), radii: (8, 8, 8, 8)), mask: .none,
                blur: DualKawase(levels: 2, offset: 3)))
        plan.appendTextureQuad(Self.window(1, 30, 30))
        let islands = Region(rectangles: [
            RegionRect(x: 40, y: 40, width: 10, height: 10),
            RegionRect(x: 105, y: 60, width: 10, height: 10),
        ])
        let whole = FrameComposition(plan, output: Self.output, repair: nil, paints: [:])
        let composition = FrameComposition(
            plan, output: Self.output, repair: islands,
            usable: whole.filtered.held.mapValues(\.valid), paints: [:])
        let graph = FrameGraph(
            .init(.replayed(composition), range: .standard, route: .direct, target: Self.output),
            of: plan)
        #expect(graph.violation == nil)
        var draws = FrameDraws()
        try draws.draw(graph, of: plan, paints: [:], scale: 1, over: Self.ground) { _ in
            Self.image
        }
        #expect(draws.runs.map(\.image) == [.target])
        #expect(draws.batches.map(\.program) == [.glass, .quad, .glass, .quad])
        #expect(draws.batches.map(\.count) == [2, 1, 1, 1])
        #expect(draws.batches.map(\.replaces) == [true, true, false, false])
        #expect(
            draws.batches.map(\.source) == [
                .image(.filtered), nil, .image(.filtered), .content(Self.client(1)),
            ])
        #expect(
            draws.quads.map(\.area) == [
                SIMD4(40, 40, 50, 50), SIMD4(105, 60, 111, 70), SIMD4(111, 60, 115, 70),
                SIMD4(111, 60, 115, 70), SIMD4(40, 40, 50, 50),
            ])
    }

    // MARK: - What it refuses

    @Test func workItCannotDrawIsRefusedByName() {
        var replacement = Self.plan()
        replacement.appendFillQuad(
            FillQuad(
                dst: PlanRect(x: 0.5, y: 0, w: 10, h: 10), color: (1, 1, 1, 0.5), blendMode: .src))
        #expect(throws: FrameDraws.Refusal.partialReplacement) {
            try Self.draws(replacement)
        }
    }
}
