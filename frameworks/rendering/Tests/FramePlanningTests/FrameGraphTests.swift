import NucleusGraphics
import RenderModel
import Testing

@testable import FramePlanning

@Suite struct FrameGraphTests {
    private typealias Version = FrameGraph.Version

    private static let output = RegionRect(x: 0, y: 0, width: 100, height: 80)
    private static let pointer = RegionRect(x: 40, y: 30, width: 16, height: 16)
    /// Holds all the painting and everything the glass samples.
    private static let inner = Region(RegionRect(x: 10, y: 10, width: 60, height: 60))

    private static func show(
        _ role: TextureQuadRole, _ raw: UInt64, _ x: Float, _ y: Float, _ w: Float, _ h: Float,
        in plan: inout FramePlan
    ) {
        let area = PlanRect(x: x, y: y, w: w, h: h)
        plan.beginAppearance(of: UInt64(plan.ops.count) + 1)
        plan.appendTextureQuad(
            TextureQuad(
                layerId: raw, role: role, texture: PlanTextureHandle(raw: raw), dst: area,
                src: area, alpha: 1, opaqueRect: nil))
    }

    private static func appendGlass(to plan: inout FramePlan) {
        plan.beginAppearance(of: UInt64(plan.ops.count) + 1)
        plan.appendBackdropExecSpec(
            ExecSpec(
                clearBlurSigma: 2, layerId: 90, groupId: 90,
                region: PlanRect(x: 40, y: 20, w: 20, h: 20), shape: .rect((40, 20, 20, 20)),
                mask: .none, enabled: true))
    }

    /// The pixels its blur goes through: 20 columns with seven more pixels at
    /// both ends, then those it shows.
    private static let blurred: UInt64 = 20 * 34 + 20 * 20

    /// Client 1 everywhere, painting 2 over it, and with `glass` a backdrop
    /// that samples both under the client shown once more.
    private static func plan(glass: Bool = true) -> FramePlan {
        var plan = FramePlan(FrameInfo(width: 100, height: 80))
        show(.content, 1, 0, 0, 100, 80, in: &plan)
        show(.paint, 2, 10, 10, 60, 60, in: &plan)
        if glass {
            appendGlass(to: &plan)
            show(.content, 1, 45, 25, 10, 10, in: &plan)
        }
        return plan
    }

    /// The graph of a frame whose composition lacks `repair`, and whose
    /// target lacks `lacking`.
    private static func graph(
        _ plan: FramePlan = plan(), repair: Region? = nil, lacking: Region? = nil,
        converts: Bool = false, pointer: RegionRect? = nil, copies: [FrameGraph.Copy] = [],
        isCover: Bool = false
    ) -> FrameGraph {
        FrameGraph(
            .init(
                .replayed(FrameComposition(plan, output: output, repair: repair)),
                range: converts ? .extended : .standard,
                route: .composed(repair: lacking, converts: converts, copies: copies),
                target: output, pointer: pointer, isCover: isCover),
            of: plan)
    }

    /// One copy into a buffer that lacks a corner and the pointer, one
    /// shrunk and read back, and one of a part, enlarged, with the pointer.
    private static let copies = [
        FrameGraph.Copy(
            id: 7, source: output, width: 100, height: 80,
            repair: Region(rectangles: [RegionRect(x: 0, y: 0, width: 10, height: 10), pointer]),
            pointer: pointer),
        FrameGraph.Copy(id: 8, source: output, width: 50, height: 40, readsBack: true),
        FrameGraph.Copy(
            id: 9, source: RegionRect(x: 30, y: 20, width: 20, height: 20), width: 60, height: 60,
            pointer: pointer),
    ]

    private static func direct(
        repair: Region? = nil, pointer: RegionRect? = nil, isCover: Bool = false
    ) -> FrameGraph {
        let plan = plan(glass: false)
        return FrameGraph(
            .init(
                .replayed(FrameComposition(plan, output: output, repair: repair)),
                range: .standard, route: .direct, target: output, pointer: pointer,
                isCover: isCover),
            of: plan)
    }

    private static func texture(_ role: TextureQuadRole, _ raw: UInt64) -> FrameComposition.Content
    {
        .texture(PlanTextureReference(role: role, handle: PlanTextureHandle(raw: raw)))
    }

    /// The passes after the scene's.
    private static func output(of graph: FrameGraph) -> [FrameGraph.Pass] {
        graph.passes.filter {
            switch $0.work {
            case .scene, .blur, .spread: false
            case .copy, .scale, .blendPointer, .convert: true
            }
        }
    }

    /// Every pass reads the newest version of pixels that show the frame, and
    /// every image ends whole where something needs it, whatever the frame
    /// asks for and whichever pixels its two images lack.
    @Test func everyGraphIsValid() {
        let repairs: [Region?] = [
            nil, Region(), Region(RegionRect(x: 45, y: 0, width: 4, height: 80)),
            Region(RegionRect(x: 0, y: 0, width: 10, height: 10)),
            Region(rectangles: [
                RegionRect(x: 0, y: 0, width: 50, height: 40),
                RegionRect(x: 90, y: 70, width: 50, height: 40),
            ]),
        ]
        let pointers: [RegionRect?] = [
            nil, Self.pointer, RegionRect(x: 95, y: 75, width: 16, height: 16),
            RegionRect(x: 200, y: 0, width: 16, height: 16),
        ]
        for repair in repairs {
            for pointer in pointers {
                let direct = Self.direct(repair: repair, pointer: pointer)
                #expect(direct.violation == nil, "\(direct)")
                #expect(direct.passes.allSatisfy { $0.write.version.resource == .target })
                #expect(direct.storage[.composition] == nil)
                for lacking in repairs {
                    for (converts, copies) in [
                        (false, []), (false, Self.copies), (true, []), (true, Self.copies),
                    ] {
                        let graph = Self.graph(
                            repair: repair, lacking: lacking, converts: converts, pointer: pointer,
                            copies: copies)
                        #expect(graph.violation == nil, "\(graph)")
                    }
                }
            }
        }
    }

    /// Over a client the display shows by itself, neither image is asked for
    /// what it held, and only what the frame writes has to be right.
    @Test func aFrameOverAScannedOutClientKeepsNothing() {
        for converts in [false, true] {
            let graph = Self.graph(
                repair: Self.inner, lacking: Self.inner, converts: converts,
                pointer: Self.pointer, isCover: true)
            #expect(graph.violation == nil)
            #expect(graph.storage[.composition]?.root == nil)
            #expect(graph.storage[.composition]?.held.isEmpty == true)
            #expect(graph.storage[.target]?.root == Self.inner)
        }
        let direct = Self.direct(repair: Self.inner, pointer: Self.pointer, isCover: true)
        #expect(direct.violation == nil)
        #expect(direct.storage[.target]?.root == Self.inner)
    }

    /// Materials over the client and the painting, by default two that overlap.
    private static func materials(at lefts: [Float] = [40, 44]) -> FramePlan {
        var plan = plan(glass: false)
        for (layer, x) in zip(UInt64(90)..., lefts) {
            plan.beginAppearance(of: UInt64(plan.ops.count) + 1)
            plan.appendBackdropExecSpec(
                ExecSpec(
                    layerId: layer, groupId: layer, region: PlanRect(x: x, y: 20, w: 20, h: 20),
                    shape: .rect((x, 20, 20, 20)), mask: .none,
                    blur: DualKawase(levels: 2, offset: 1)))
        }
        plan.cullOccludedOps()
        return plan
    }

    /// A material goes down through its sizes and back up through the same
    /// images into the half size that all of them share, which its last step
    /// samples. Only that one writes the composition.
    @Test func aMaterialGoesThroughImagesOfItsOwn() throws {
        let plan = Self.materials()
        for converts in [false, true] {
            let graph = Self.graph(plan, converts: converts, pointer: Self.pointer)
            #expect(graph.violation == nil)
            func versions(beneath operation: Int, filtered: Int) -> [Version] {
                [
                    Version(.level(1, beneath: operation), 1),
                    Version(.level(2, beneath: operation), 1), Version(.filtered, filtered),
                ]
            }
            // The second material reads what the first left.
            #expect(
                graph.passes.prefix(10).map(\.write.version)
                    == [Version(.composition, 1), Version(.composition, 2)]
                    + versions(beneath: 2, filtered: 1) + [Version(.composition, 3)]
                    + versions(beneath: 3, filtered: 2) + [Version(.composition, 4)])
            #expect(graph.passes[6].reads.map(\.version) == [Version(.composition, 3)])
            #expect(
                graph.passes[5].reads.map(\.version)
                    == [Version(.filtered, 1), Version(.composition, 2)])
            // The second overlaps the first, and leaves it only what it does
            // not show itself.
            let kept = try #require(graph.storage[.filtered])
            #expect(!kept.isTransient && kept.held.isEmpty)
            #expect(kept.bounds == RegionRect(x: 0, y: 0, width: 50, height: 40))
            #expect(kept.root?.isEmpty == false)
            // Both go through the same images, one for each size.
            let levels = graph.levels
            #expect(
                levels.map(\.resources) == [
                    [.level(1, beneath: 2), .level(1, beneath: 3)],
                    [.level(2, beneath: 2), .level(2, beneath: 3)],
                ])
            var bytes: UInt64 = 0
            for level in levels {
                for resource in level.resources {
                    let held = try #require(graph.storage[resource])
                    #expect(held.isTransient && held.root == nil && held.held.isEmpty)
                    #expect(held.bounds.width <= level.storage.bounds.width)
                    #expect(held.bounds.height <= level.storage.bounds.height)
                }
                bytes += level.storage.bounds.pixelCount * (converts ? 8 : 4)
            }
            #expect(graph.intermediateBytes == bytes + (converts ? 16 * 16 * 8 : 0))
        }
        // A frame that repairs elsewhere leaves both out.
        let elsewhere = Self.graph(
            plan, repair: Region(RegionRect(x: 0, y: 70, width: 10, height: 10)))
        #expect(elsewhere.violation == nil)
        #expect(elsewhere.intermediateBytes == 0)
        // A scene drawn only for copies keeps nothing of what it filters.
        let scene = FrameGraph(
            FrameComposition(plan, output: Self.output, repair: nil), of: plan, for: Self.copies)
        #expect(scene.violation == nil)
        #expect(scene.storage[.filtered]?.isTransient == true)
        #expect(scene.storage[.filtered]?.root == nil)
        #expect(scene.levels.map(\.resources).first == [.filtered])
    }

    /// Panes of one window show the same scene, so what is filtered for one is
    /// there for the others: once where one covers another, and each pixel of
    /// the rest for whichever lacks it.
    @Test func panesOfAWindowShareWhatIsFiltered() {
        /// What is filtered to draw panes at `areas` of a window that has drawn
        /// the painting first.
        func filtered(_ areas: [PlanRect]) -> [RegionRect] {
            var plan = FramePlan(FrameInfo(width: 100, height: 80))
            Self.show(.content, 1, 0, 0, 100, 80, in: &plan)
            plan.beginWindow(of: UInt64(plan.ops.count) + 1)
            Self.show(.paint, 2, 5, 5, 90, 70, in: &plan)
            for (layer, area) in zip(UInt64(90)..., areas) {
                plan.beginAppearance(of: layer)
                plan.appendBackdropExecSpec(
                    ExecSpec(
                        layerId: layer, groupId: layer, region: area,
                        shape: .rect((area.x, area.y, area.w, area.h)), mask: .none,
                        blur: DualKawase(levels: 2, offset: 1)))
            }
            plan.cullOccludedOps()
            let composition = FrameComposition(plan, output: Self.output, repair: nil)
            #expect(composition.violation(in: plan) == nil)
            #expect(Self.graph(plan).violation == nil)
            // All of them have what any of them filtered.
            let held = composition.filtered.held.values
            #expect(held.count == areas.count && held.allSatisfy { $0.valid == held.first?.valid })
            return composition.passes.compactMap {
                if case .filter(let filtering) = $0 { filtering.writes } else { nil }
            }
        }
        let large = PlanRect(x: 20, y: 20, w: 50, h: 40)
        let small = PlanRect(x: 30, y: 30, w: 10, h: 10)
        let alone = filtered([large])
        #expect(alone.count == 1)
        #expect(filtered([large, small]) == alone)
        #expect(filtered([small, large]) == alone)
        #expect(filtered([large, large]) == alone)
        // Apart, each takes its own.
        #expect(
            filtered([
                PlanRect(x: 6, y: 6, w: 10, h: 10), PlanRect(x: 80, y: 60, w: 10, h: 10),
            ]).count == 2)
    }

    /// Where the output still has all that a material shows, nothing is
    /// filtered. Where it lacks a part, that alone is.
    @Test func aMaterialFiltersOnlyWhatIsNotKept() throws {
        /// The graph of a frame of `plan` that changes `area` in the layer at
        /// `order`, after one that drew everything.
        func graph(_ plan: FramePlan, changing area: RegionRect, at order: Int) -> FrameGraph {
            let whole = FrameComposition(plan, output: Self.output, repair: nil)
            let repair = BackdropRepair(
                changes: [PlacedChange(area, order: order)], backdrops: plan.placedBackdrops,
                kept: whole.filtered, output: Self.output)
            let composition = FrameComposition(
                plan, output: Self.output, repair: repair.repair, usable: repair.usable)
            #expect(composition.violation(in: plan) == nil)
            return FrameGraph(
                .init(
                    .replayed(composition), range: .standard,
                    route: .composed(repair: repair.presented, converts: false, copies: []),
                    target: Self.output),
                of: plan)
        }
        /// What a graph writes of the half size, and what its materials draw.
        func work(_ graph: FrameGraph) -> (filtered: UInt64, drawn: [Region]) {
            graph.passes.reduce(into: (0, [])) { work, pass in
                if pass.write.version.resource == .filtered {
                    work.filtered += pass.write.region.pixelCount
                }
                if case .scene(.backdrop(let backdrop)) = pass.work {
                    #expect(pass.write.region == backdrop.draws)
                    work.drawn.append(backdrop.draws)
                }
            }
        }

        // Something moves over the second of two, which has all of its own.
        let above = RegionRect(x: 62, y: 22, width: 2, height: 10)
        let resident = graph(Self.materials(), changing: above, at: 9)
        #expect(resident.violation == nil)
        #expect(work(resident) == (0, [Region(above)]))
        #expect(resident.storage[.filtered]?.root == resident.storage[.filtered]?.held)
        #expect(resident.intermediateBytes == 0)

        // Something moves beneath the corner of one, and shows in a part of it.
        let one = Self.materials(at: [40])
        let beneath = graph(
            one, changing: RegionRect(x: 62, y: 42, width: 2, height: 2), at: 0)
        #expect(beneath.violation == nil)
        let partial = work(beneath)
        let all = work(graph(one, changing: Self.output, at: 0))
        #expect(partial.filtered > 0 && partial.filtered < all.filtered * 3 / 4)
        #expect(partial.drawn.count == 1 && all.drawn.count == 1)
    }

    /// Each write makes the image's next version, a clear blur starts from the
    /// one before it, and the display and the copies read the last.
    @Test func eachPassReadsTheVersionBeforeIt() throws {
        let graph = Self.graph(
            copies: [FrameGraph.Copy(id: 7, source: Self.output, width: 100, height: 80)])
        let first = FrameGraph.Resource.level(1, beneath: 2)
        let second = FrameGraph.Resource.level(2, beneath: 2)
        #expect(
            graph.passes.map(\.write.version) == [
                Version(.composition, 1), Version(.composition, 2), Version(first, 1),
                Version(second, 1), Version(.composition, 3), Version(.composition, 4),
                Version(.target, 1), Version(.copy(7), 1),
            ])
        #expect(graph.passes[0].reads.isEmpty)
        let whole = Region(Self.output)
        #expect(graph.passes[1].reads == [.init(Version(.composition, 1), whole, .blend)])
        // Along the rows, then the columns, and over the scene.
        let shown = Region(RegionRect(x: 40, y: 20, width: 20, height: 20))
        let rows = Region(RegionRect(x: 40, y: 13, width: 20, height: 34))
        #expect(
            graph.passes[2].reads == [
                .init(
                    Version(.composition, 2),
                    Region(RegionRect(x: 33, y: 13, width: 34, height: 34)), .sample)
            ])
        #expect(graph.passes[2].write.region == rows)
        #expect(graph.passes[3].reads == [.init(Version(first, 1), rows, .sample)])
        #expect(graph.passes[3].write.region == shown)
        #expect(
            graph.passes[4].reads == [
                .init(Version(second, 1), shown, .sample),
                .init(Version(.composition, 2), shown, .blend),
            ])
        for pass in graph.passes[6...] {
            #expect(pass.reads == [.init(Version(.composition, 4), whole, .sample)])
        }

        #expect(graph.lastReader(of: Version(.composition, 2)) == 4)
        #expect(graph.lastReader(of: Version(.composition, 4)) == 7)
        #expect(graph.lastReader(of: Version(.target, 1)) == nil)
        #expect(
            graph.passes.indices.map(graph.dependencies)
                == [[], [0], [1], [2], [1, 2, 3], [4], [5], [5]])
        // They are the native renderers' own, which Graphite makes no image for.
        #expect(graph.levels.map(\.resources) == [[first], [second]])
        #expect(graph.materialLevels.isEmpty)

        // The client shows under the glass and over it, and is one import.
        let client = Self.texture(.content, 1)
        let painting = Self.texture(.paint, 2)
        #expect(graph.passes[1].contents == [client, painting])
        #expect(graph.passes[5].contents == [client])
        #expect(graph.lastReader(of: client) == .pass(5))
        #expect(graph.lastReader(of: painting) == .pass(1))
        #expect(graph.clientSurfaceIDs == [1])
    }

    /// Each copy is its own image, with what it lacks, what it samples of the
    /// composition and the pointer it shows.
    @Test func eachCopyNamesWhatItTakes() throws {
        let graph = Self.graph(converts: true, copies: Self.copies)
        #expect(graph.violation == nil)
        let composed = Version(.composition, 4)
        func passes(_ copy: UInt64) -> [FrameGraph.Pass] {
            graph.passes.filter { $0.write.version.resource == .copy(copy) }
        }
        func rect(_ x: Int32, _ y: Int32, _ width: Int32, _ height: Int32) -> Region {
            Region(RegionRect(x: x, y: y, width: width, height: height))
        }

        // The first draws only what it lacks, pixel for pixel.
        let lacking = try #require(Self.copies[0].repair)
        let pointer = Region(Self.pointer)
        #expect(passes(7).map(\.work) == [.copy, .blendPointer])
        #expect(passes(7)[0].reads == [.init(composed, lacking, .sample)])
        #expect(passes(7)[0].write.region == lacking)
        #expect(
            passes(7)[1].reads == [
                .init(Version(.copyPointer(7), 0), pointer, .sample),
                .init(Version(.copy(7), 1), pointer, .blend),
            ])
        #expect(
            graph.storage[.copy(7)]?.held
                == Region(Self.copies[0].bounds).subtracting(lacking))

        // The second is shrunk, into an image made for its readback.
        #expect(passes(8).map(\.work) == [.scale])
        #expect(passes(8)[0].reads == [.init(composed, Region(Self.output), .sample)])
        #expect(passes(8)[0].write.region == rect(0, 0, 50, 40))
        #expect(graph.storage[.copy(8)]?.isTransient == true)
        #expect(graph.storage[.copy(8)]?.range == .standard)

        // The third shows a fifth of the width, with the part of the pointer
        // that lies there. The composition is sampled inside its source alone.
        #expect(passes(9).map(\.work) == [.scale, .blendPointer])
        #expect(passes(9)[0].reads == [.init(composed, rect(30, 20, 20, 20), .sample)])
        #expect(passes(9)[1].write.region == rect(30, 30, 30, 30))
        #expect(
            passes(9)[1].reads == [
                .init(Version(.copyPointer(9), 0), rect(40, 30, 10, 10), .sample),
                .init(Version(.copy(9), 1), rect(30, 30, 30, 30), .blend),
            ])
        #expect(graph.storage[.copy(9)]?.range == nil)
        #expect(graph.storage[.copy(9)]?.isTransient == false)

        // What the blur goes through and the image to read back, in their
        // formats.
        #expect(graph.intermediateBytes == Self.blurred * 8 + 50 * 40 * 4)
        #expect(graph.lastReader(of: composed) == graph.passes.count - 2)
    }

    /// Copies outside a frame read what the output shows, or a client's own
    /// buffer, and a scene drawn only for them ends with them.
    @Test func copiesNeedNoFrame() {
        let shown = FrameGraph(Self.copies, of: .composition(Self.output, .extended))
        #expect(shown.violation == nil)
        #expect(shown.passes.count == 5)
        #expect(shown.lastReader(of: Version(.composition, 0)) == 3)

        let buffer = PlanTextureReference(role: .content, handle: PlanTextureHandle(raw: 3))
        let client = FrameGraph(Self.copies, of: .client(buffer))
        #expect(client.violation == nil)
        #expect(client.clientSurfaceIDs == [3])
        #expect(client.storage[.composition] == nil)
        #expect(client.lastReader(of: .texture(buffer)) == .pass(3))
        #expect(FrameGraph([], of: .client(buffer)).violation == nil)

        let plan = Self.plan()
        let scene = FrameGraph(
            FrameComposition(plan, output: Self.output, repair: nil), of: plan, for: Self.copies)
        #expect(scene.violation == nil)
        #expect(scene.storage[.composition]?.root == nil)
        #expect(scene.storage[.target] == nil)
        #expect(scene.intermediateBytes == (100 * 80 + Self.blurred + 50 * 40) * 4)
    }

    /// What a copy samples holds every pixel that bilinear filtering takes
    /// for it, and what shows a rectangle holds every pixel that does.
    @Test func aCopySamplesWithinItsSource() {
        let sizes: [Int32] = [1, 2, 3, 7, 10, 23]
        for from in sizes {
            for to in sizes {
                let copy = FrameGraph.Copy(
                    id: 1, source: RegionRect(x: 5, y: 0, width: from, height: 1), width: to,
                    height: 1)
                /// The texels under pixel `x` of the copy.
                func texels(_ x: Int32) -> ClosedRange<Int32> {
                    let center = (Double(x) + 0.5) * Double(from) / Double(to) - 0.5
                    let first = Int32(center.rounded(.down))
                    let last = Int32(center.rounded(.up))
                    return min(max(first, 0), from - 1)...min(max(last, 0), from - 1)
                }
                for start in 0..<to {
                    for end in (start + 1)...to {
                        let area = RegionRect(x: start, y: 0, width: end - start, height: 1)
                        let samples = copy.samples(for: Region(area))
                        #expect(samples.subtracting(Region(copy.source)).isEmpty)
                        for texel in texels(start).lowerBound...texels(end - 1).upperBound {
                            #expect(
                                samples.contains(x: Double(5 + texel) + 0.5, y: 0.5),
                                "\(start)..<\(end) of \(to) from \(from) misses \(texel)")
                        }
                    }
                }
                for start in 0..<from {
                    let texel = RegionRect(x: 5 + start, y: 0, width: 1, height: 1)
                    let shown = copy.pixels(showing: texel).map { Region($0) } ?? Region()
                    for x in 0..<to {
                        let left = Double(x) * Double(from) / Double(to)
                        let right = Double(x + 1) * Double(from) / Double(to)
                        guard left < Double(start + 1), right > Double(start) else { continue }
                        #expect(shown.contains(x: Double(x) + 0.5, y: 0.5))
                    }
                }
            }
        }
        let copy = FrameGraph.Copy(id: 1, source: Self.pointer, width: 16, height: 16)
        #expect(copy.pixels(showing: RegionRect(x: 0, y: 0, width: 40, height: 30)) == nil)
    }

    @Test func repairOrdersPaintingReadsWithinEachDraw() throws {
        var plan = FramePlan(FrameInfo(width: 100, height: 80))
        plan.beginAppearance(of: 1)
        plan.appendFillQuad(
            .init(dst: PlanRect(x: 0, y: 0, w: 100, h: 80), color: (0, 0, 0, 1)))
        Self.show(.paint, 9, 10, 10, 60, 60, in: &plan)
        Self.show(.paint, 6, 85, 10, 10, 10, in: &plan)
        Self.show(.paint, 3, 20, 20, 40, 10, in: &plan)
        Self.show(.paint, 9, 30, 30, 10, 10, in: &plan)
        let nine = Self.texture(.paint, 9)
        let three = Self.texture(.paint, 3)
        let partial = Self.graph(plan, repair: Self.inner)
        #expect(partial.violation == nil)
        #expect(partial.passes[0].contents == [nine, three])
        let full = Self.graph(plan)
        #expect(full.violation == nil)
        #expect(full.passes[0].contents == [nine, Self.texture(.paint, 6), three])

        Self.appendGlass(to: &plan)
        Self.show(.paint, 9, 30, 30, 10, 10, in: &plan)
        let split = Self.graph(plan, repair: Self.inner)
        #expect(split.violation == nil)
        let draws = split.passes.filter { if case .scene(.draw) = $0.work { true } else { false } }
        #expect(draws.map(\.contents) == [[nine, three], [nine]])
    }

    /// A painting's images are read where its commands are drawn: by the pass
    /// that draws it in place, or by what makes its texture.
    @Test func paintingsNameTheImagesTheyDraw() throws {
        func painting(_ images: [UInt64], size: Float) -> PaintContentStore.Content {
            .init(
                commands: images.enumerated().map {
                    PaintCommand(
                        kind: .image, x: Float($0) * 10, w: 10, h: 10, imageHandle: $1)
                }, width: size, height: 10)
        }
        let paints: FramePaints = [
            PaintContentHandle(raw: 2): painting([31, 30], size: 40),
            PaintContentHandle(raw: 3): painting([32, 30], size: 40),
        ]
        var plan = FramePlan(FrameInfo(width: 100, height: 80))
        for (index, paint) in [UInt64(2), 3, 2].enumerated() {
            plan.appendTextureQuad(
                TextureQuad(
                    layerId: paint, role: .paint, texture: PlanTextureHandle(raw: paint),
                    dst: PlanRect(x: 10, y: Float(index) * 20, w: 40, h: 10),
                    // A painting that names a source is drawn from a texture.
                    src: paint == 3 ? PlanRect(x: 0, y: 0, w: 40, h: 10) : nil, alpha: 1))
        }
        let composition = FrameComposition(
            plan, output: Self.output, repair: nil, paints: paints)
        #expect(composition.violation(in: plan) == nil)
        let graph = FrameGraph(
            .init(
                .replayed(composition), range: .standard, route: .direct, target: Self.output),
            of: plan)
        #expect(graph.violation == nil)
        #expect(graph.images == [30, 31, 32])
        #expect(graph.imagesInPlace == [30, 31])
        let texture = Self.texture(.paint, 3)
        #expect(graph.passes[1].contents == [.image(30), .image(31), texture])
        #expect(graph.paintings.map(\.samples) == [[.image(30), .image(32)]])
        #expect(graph.lastReader(of: .image(30)) == .pass(1))
        #expect(graph.lastReader(of: .image(31)) == .pass(1))
        // Its texture outlives it; the image is done with once that is made.
        #expect(graph.lastReader(of: .image(32)) == .painting(0))
        #expect(graph.lastReader(of: texture) == .pass(1))

        // An image that nothing imports is missed wherever it is read.
        func violation(images: [UInt64]) -> FrameGraph.Violation? {
            FrameGraph(
                imports: graph.imports, images: images, paintings: graph.paintings,
                storage: graph.storage, passes: graph.passes
            ).violation
        }
        #expect(violation(images: [30, 31]) == .missingContent(.painting(0), .image(32)))
        #expect(violation(images: [30, 32]) == .missingContent(.pass(1), .image(31)))
        #expect(violation(images: [30, 31, 32, 33]) == .unusedContent(.image(33)))
    }

    /// The stationary stack is rebuilt only where its image lacks it, before
    /// the foreground's passes start from it.
    @Test func aForegroundStartsFromTheNewestStack() throws {
        var plan = FramePlan(FrameInfo(width: 100, height: 80))
        Self.show(.content, 1, 0, 0, 100, 80, in: &plan)
        plan.beginAppearance(of: 2)
        plan.appendFillQuad(
            FillQuad(dst: PlanRect(x: 0, y: 0, w: 100, h: 80), color: (1, 0, 0, 0.5)))
        Self.appendGlass(to: &plan)
        Self.show(.content, 1, 45, 25, 10, 10, in: &plan)
        Self.show(.content, 4, 15, 15, 10, 10, in: &plan)
        plan.cullOccludedOps()
        // The glass is new, and so is what lies over it.
        let prefix = try #require(
            plan.stationaryPrefix(since: plan.drawn.filter { $0.key.layer < 3 }))
        func graph(holding valid: Region) throws -> FrameGraph {
            let group = try #require(
                FrameComposition.Group(
                    prefix, of: plan, output: Self.output, repair: Self.inner, valid: valid,
                    paints: [:]))
            return FrameGraph(
                .init(
                    .retained(group), range: .standard,
                    route: .composed(repair: Self.inner, converts: false, copies: []),
                    target: Self.output),
                of: plan)
        }

        let half = Region(RegionRect(x: 0, y: 0, width: 50, height: 80))
        let partial = try graph(holding: half)
        #expect(partial.violation == nil)
        let built = partial.passes.filter { $0.write.version.resource == .retained }
        #expect(!built.isEmpty)
        #expect(built.allSatisfy { $0.write.region == Self.inner.subtracting(half) })
        let restore = FrameGraph.Work.scene(.restore(Self.inner))
        let start = try #require(partial.passes.firstIndex { $0.work == restore })
        let stack = Version(.retained, built.count)
        #expect(partial.passes[start].reads == [.init(stack, Self.inner, .sample)])
        #expect(partial.dependencies(of: start) == [built.count - 1])
        #expect(partial.lastReader(of: stack) == start)
        // Both parts show client 1, which the submission waits for once.
        #expect(partial.clientSurfaceIDs == [1, 4])
        #expect(partial.storage[.retained]?.root == half.union(Self.inner))

        let hit = try graph(holding: half.union(Self.inner))
        #expect(hit.violation == nil)
        #expect(hit.passes.first?.reads == [.init(Version(.retained, 0), Self.inner, .sample)])
        #expect(hit.clientSurfaceIDs == [1, 4])

        // An image that holds less than the frame claims cannot be read.
        var storage = hit.storage
        storage[.retained]?.held = half
        #expect(
            FrameGraph(
                imports: hit.imports, paintings: hit.paintings, storage: storage,
                passes: hit.passes
            ).violation == .unwrittenRead(pass: 0, .retained))
    }

    @Test func aFrameWithoutAPointerTakesOnePassToItsTarget() {
        #expect(Self.output(of: Self.graph()).map(\.work) == [.copy])
        #expect(Self.output(of: Self.graph(converts: true)).map(\.work) == [.convert])
        #expect(Self.output(of: Self.direct()).isEmpty)
        // A pointer that only moves elsewhere costs this repair nothing.
        let corner = Region(RegionRect(x: 0, y: 0, width: 10, height: 10))
        let elsewhere = Self.graph(
            repair: corner, lacking: corner, converts: true, pointer: Self.pointer)
        #expect(Self.output(of: elsewhere).map(\.work) == [.convert])
        #expect(elsewhere.storage[.pointerBlend] == nil)
    }

    /// The pointer is blended aside only where it shows, and the rest of the
    /// frame converts straight from the composition.
    @Test func aConvertedPointerBlendsOnlyWhereItShows() {
        let plan = Self.plan(glass: false)
        let graph = Self.graph(plan, converts: true, pointer: Self.pointer)
        #expect(graph.intermediateBytes == 16 * 16 * 8)
        #expect(Self.graph(plan, pointer: Self.pointer).intermediateBytes == 0)
        // What a blur goes through counts too, in the format of what it samples.
        #expect(Self.graph().intermediateBytes == Self.blurred * 4)
        #expect(
            Self.graph(converts: true, pointer: Self.pointer).intermediateBytes
                == (Self.blurred + 16 * 16) * 8)
        #expect(graph.storage[.pointerBlend]?.bounds == Self.pointer)
        #expect(graph.storage[.pointerBlend]?.range == .extended)
        let passes = Self.output(of: graph)
        #expect(passes.map(\.work) == [.copy, .blendPointer, .convert, .convert])
        #expect(passes[0].write.region == Region(Self.pointer))
        #expect(passes[2].reads.map(\.version.resource) == [.composition])
        #expect(passes[3].reads.map(\.version) == [Version(.pointerBlend, 2)])
        #expect(passes[2].write.region.intersection(passes[3].write.region).isEmpty)
    }

    /// A repair can touch the pointer in places far apart. The passes keep to
    /// those, and the image they blend in still spans them.
    @Test func aFragmentedPointerRepairCountsItsWholeImage() {
        let large = RegionRect(x: 20, y: 10, width: 64, height: 64)
        let corners = Region(rectangles: [
            RegionRect(x: 20, y: 10, width: 1, height: 1),
            RegionRect(x: 83, y: 73, width: 1, height: 1),
        ])
        let graph = Self.graph(
            Self.plan(glass: false), repair: corners, lacking: corners, converts: true,
            pointer: large)
        #expect(graph.violation == nil)
        #expect(graph.storage[.pointerBlend]?.bounds == large)
        #expect(graph.intermediateBytes == 64 * 64 * 8)
        let passes = Self.output(of: graph)
        #expect(passes.map(\.work) == [.copy, .blendPointer, .convert])
        #expect(passes.allSatisfy { $0.write.region == corners })
        #expect(passes.allSatisfy { $0.reads.allSatisfy { $0.region == corners } })
    }

    /// A write counts only where its own pixels reach a display, a copy or a
    /// later frame, not where a later write replaces them first.
    @Test func overwrittenPixelsAreNotLive() {
        let whole = Region(Self.output)
        let left = Region(RegionRect(x: 0, y: 0, width: 50, height: 80))
        let right = whole.subtracting(left)
        let pointer = Region(Self.pointer)
        func graph(
            _ writes: [(image: FrameGraph.Resource, region: Region, blends: Bool)],
            shown: Region? = nil
        ) -> FrameGraph {
            var numbers: [FrameGraph.Resource: Int] = [:]
            var passes = writes.map { write in
                let made = numbers[write.image, default: 0]
                numbers[write.image] = made + 1
                return FrameGraph.Pass(
                    .scene(.clear(write.region)),
                    reads: write.blends
                        ? [.init(Version(write.image, made), write.region, .blend)] : [],
                    write: .init(Version(write.image, made + 1), write.region))
            }
            if let made = numbers[.composition] {
                passes.append(
                    .init(
                        .copy,
                        reads: [.init(Version(.composition, made), shown ?? whole, .sample)],
                        write: .init(Version(.target, 1), shown ?? whole)))
            }
            return FrameGraph(
                storage: [
                    .composition: .init(bounds: Self.output),
                    .target: .init(bounds: Self.output, root: shown ?? whole),
                ], passes: passes)
        }
        // The same image twice, whole: only its last version is read.
        let twice = graph([(.composition, whole, false), (.composition, whole, false)])
        #expect(twice.live == [Region(), whole, whole])
        #expect(twice.violation == .unusedWrite(pass: 0))
        // A root is no excuse for a write that never reaches it.
        let rooted = graph([(.target, whole, false), (.target, whole, false)])
        #expect(rooted.live == [Region(), whole])
        #expect(rooted.violation == .unusedWrite(pass: 0))

        // What a later write leaves alone, or blends over, still counts.
        let partly = graph([(.composition, whole, false), (.composition, left, false)])
        #expect(partly.live == [right, left, whole])
        #expect(partly.violation == nil)
        let under = graph([(.composition, whole, false), (.composition, whole, true)])
        #expect(under.live == [whole, whole, whole])
        #expect(under.violation == nil)

        // A pass that only a dead one reads is dead too, and the first named.
        let chain = graph(
            [
                (.composition, left, false), (.composition, left, true),
                (.composition, whole, false),
            ])
        #expect(chain.live == [Region(), Region(), whole, whole])
        #expect(chain.violation == .unusedWrite(pass: 0))
        // Nothing asks for the rest of an image shown in part.
        let shown = graph([(.composition, whole, false)], shown: pointer)
        #expect(shown.live == [pointer, pointer])
        #expect(shown.violation == nil)
    }

    /// A pass that replaces pixels waits for those still reading them.
    @Test func aWriteWaitsForTheReadersOfWhatItReplaces() {
        let whole = Region(Self.output)
        let graph = FrameGraph(
            storage: [
                .composition: .init(bounds: Self.output, held: whole, root: whole),
                .target: .init(bounds: Self.output, root: whole),
            ],
            passes: [
                .init(
                    .copy, reads: [.init(Version(.composition, 0), whole, .sample)],
                    write: .init(Version(.target, 1), whole)),
                .init(
                    .scene(.clear(whole)), reads: [],
                    write: .init(Version(.composition, 1), whole)),
            ])
        #expect(graph.violation == nil)
        #expect(graph.dependencies(of: 1) == [0])
    }

    @Test func brokenGraphsAreNamed() {
        let whole = Region(Self.output)
        let pointer = Region(Self.pointer)
        let client = PlanTextureReference(role: .content, handle: PlanTextureHandle(raw: 1))
        func read(_ resource: FrameGraph.Resource, _ number: Int, _ region: Region)
            -> FrameGraph.Read
        {
            .init(Version(resource, number), region, .sample)
        }
        func pass(
            _ work: FrameGraph.Work, _ reads: [FrameGraph.Read], _ resource: FrameGraph.Resource,
            _ number: Int, _ region: Region, contents: [FrameComposition.Content] = []
        ) -> FrameGraph.Pass {
            .init(
                work, contents: contents, reads: reads,
                write: .init(Version(resource, number), region))
        }
        func violation(
            _ passes: [FrameGraph.Pass], imports: [PlanTextureReference] = []
        ) -> FrameGraph.Violation? {
            FrameGraph(
                imports: imports,
                storage: [
                    .composition: .init(bounds: Self.output, held: whole, root: whole),
                    .pointerBlend: .init(bounds: Self.pointer),
                    .target: .init(bounds: Self.output, root: whole),
                ], passes: passes
            ).violation
        }
        let present = pass(.copy, [read(.composition, 0, whole)], .target, 1, whole)
        let clear = pass(.scene(.clear(whole)), [], .composition, 1, whole)
        #expect(violation([present]) == nil)
        #expect(violation([]) == .incompleteRoot(.target))
        #expect(
            violation([pass(.copy, [read(.composition, 0, pointer)], .target, 1, pointer)])
                == .incompleteRoot(.target))
        #expect(
            violation([pass(.convert, [read(.pointerBlend, 0, pointer)], .target, 1, whole)])
                == .unwrittenRead(pass: 0, .pointerBlend))
        // Blending over a target reads what it holds.
        #expect(
            violation([pass(.blendPointer, [read(.target, 0, pointer)], .target, 1, pointer)])
                == .unwrittenRead(pass: 0, .target))
        #expect(
            violation([
                present, pass(.copy, [read(.composition, 0, pointer)], .pointerBlend, 1, pointer),
            ]) == .unusedWrite(pass: 1))
        #expect(
            violation([
                pass(.blendPointer, [read(.composition, 0, pointer)], .composition, 1, pointer),
                present,
            ]) == .foreignWrite(pass: 0, .composition))
        // What was there before the scene drew is not the scene.
        #expect(
            violation([clear, present]) == .staleRead(pass: 1, Version(.composition, 0)))
        #expect(
            violation([pass(.copy, [read(.composition, 0, whole)], .target, 2, whole)])
                == .unorderedWrite(pass: 0, Version(.target, 2)))
        #expect(
            violation([pass(.copy, [read(.composition, 0, whole)], .pointerBlend, 1, whole)])
                == .outsideWrite(pass: 0, .pointerBlend))
        #expect(
            violation([pass(.copy, [read(.retained, 0, whole)], .target, 1, whole)])
                == .unknownResource(pass: 0, .retained))
        #expect(
            violation([
                pass(.scene(.draw([])), [], .composition, 1, whole, contents: [.texture(client)])
            ]) == .missingContent(.pass(0), .texture(client)))
        #expect(
            violation([present], imports: [client]) == .unusedContent(.texture(client)))
    }
}
