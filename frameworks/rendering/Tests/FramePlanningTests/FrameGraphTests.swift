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
        converts: Bool = false, pointer: RegionRect? = nil, servesCopies: Bool = false,
        isCover: Bool = false
    ) -> FrameGraph {
        FrameGraph(
            .init(
                .replayed(FrameComposition(plan, output: output, repair: repair)),
                range: converts ? .extended : .standard,
                route: .composed(repair: lacking, converts: converts, servesCopies: servesCopies),
                target: output, pointer: pointer, isCover: isCover),
            of: plan)
    }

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
        graph.passes.filter { if case .scene = $0.work { false } else { true } }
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
                        (false, false), (false, true), (true, false), (true, true),
                    ] {
                        let graph = Self.graph(
                            repair: repair, lacking: lacking, converts: converts, pointer: pointer,
                            servesCopies: copies)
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

    /// Each write makes the image's next version, a filter samples the one
    /// before it, and the display and the copies read the last.
    @Test func eachPassReadsTheVersionBeforeIt() throws {
        let graph = Self.graph(servesCopies: true)
        #expect(
            graph.passes.map(\.write.version) == [
                Version(.composition, 1), Version(.composition, 2), Version(.composition, 3),
                Version(.composition, 4), Version(.target, 1), Version(.copies, 1),
            ])
        #expect(graph.passes[0].reads.isEmpty)
        let whole = Region(Self.output)
        #expect(graph.passes[1].reads == [.init(Version(.composition, 1), whole, .blend)])
        #expect(
            graph.passes[2].reads == [
                .init(
                    Version(.composition, 2),
                    Region(RegionRect(x: 34, y: 14, width: 32, height: 32)), .sample),
                .init(
                    Version(.composition, 2),
                    Region(RegionRect(x: 40, y: 20, width: 20, height: 20)), .blend),
            ])
        for pass in graph.passes[4...] {
            #expect(pass.reads == [.init(Version(.composition, 4), whole, .sample)])
        }

        #expect(graph.lastReader(of: Version(.composition, 2)) == 2)
        #expect(graph.lastReader(of: Version(.composition, 4)) == 5)
        #expect(graph.lastReader(of: Version(.target, 1)) == nil)
        #expect(graph.passes.indices.map(graph.dependencies) == [[], [0], [1], [2], [3], [3]])

        // The client shows under the glass and over it, and is one import.
        let client = Self.texture(.content, 1)
        let painting = Self.texture(.paint, 2)
        #expect(graph.passes[1].contents == [client, painting])
        #expect(graph.passes[3].contents == [client])
        #expect(graph.lastReader(of: client) == 3)
        #expect(graph.lastReader(of: painting) == 1)
        #expect(graph.clientSurfaceIDs == [1])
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
        let composition = FrameComposition(plan, output: Self.output, repair: Self.inner)
        let prefix = try #require(composition.stationaryPrefix(of: plan, since: plan.drawn))
        func graph(holding valid: Region) -> FrameGraph {
            let group = FrameComposition.Group(
                prefix, of: plan, output: Self.output, repair: Self.inner, valid: valid,
                paints: [:])
            return FrameGraph(
                .init(
                    .retained(group), range: .standard,
                    route: .composed(repair: Self.inner, converts: false, servesCopies: false),
                    target: Self.output),
                of: plan)
        }

        let half = Region(RegionRect(x: 0, y: 0, width: 50, height: 80))
        let partial = graph(holding: half)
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

        let hit = graph(holding: half.union(Self.inner))
        #expect(hit.violation == nil)
        #expect(hit.passes.first?.reads == [.init(Version(.retained, 0), Self.inner, .sample)])
        #expect(hit.clientSurfaceIDs == [1, 4])

        // An image that holds less than the frame claims cannot be read.
        var storage = hit.storage
        storage[.retained]?.held = half
        #expect(
            FrameGraph(
                imports: hit.imports, producers: hit.producers, storage: storage,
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
        // A filter's samples count too, in the format of what it samples.
        #expect(Self.graph().intermediateBytes == 32 * 32 * 4)
        #expect(
            Self.graph(converts: true, pointer: Self.pointer).intermediateBytes
                == (32 * 32 + 16 * 16) * 8)
        #expect(graph.storage[.pointerBlend]?.bounds == Self.pointer)
        #expect(graph.storage[.pointerBlend]?.range == .extended)
        let passes = Self.output(of: graph)
        #expect(passes.map(\.work) == [.copy, .blendPointer, .convert, .convert])
        #expect(passes[0].write.region == Region(Self.pointer))
        #expect(passes[2].reads.map(\.version.resource) == [.composition])
        #expect(passes[3].reads.map(\.version) == [Version(.pointerBlend, 2)])
        #expect(passes[2].write.region.intersection(passes[3].write.region).isEmpty)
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
            ]) == .missingContent(pass: 0, .texture(client)))
        #expect(
            violation([present], imports: [client]) == .unusedContent(.texture(client)))
    }
}
