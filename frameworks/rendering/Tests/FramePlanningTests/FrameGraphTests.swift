import RenderModel
import Testing

@testable import FramePlanning

@Suite struct FrameGraphTests {
    private static let output = RegionRect(x: 0, y: 0, width: 100, height: 80)
    private static let pointer = RegionRect(x: 40, y: 30, width: 16, height: 16)

    private static func graph(
        repair: Region? = nil, converts: Bool = false, pointer: RegionRect? = nil,
        servesCopies: Bool = false, isDirect: Bool = false
    ) -> FrameGraph {
        FrameGraph(
            .init(
                output: output, repair: repair, converts: converts, pointer: pointer,
                servesCopies: servesCopies, isDirect: isDirect))
    }

    /// Every pass reads only what was written before it and the target ends
    /// whole, whatever the frame asks for.
    @Test func everyGraphIsValid() {
        let repairs: [Region?] = [
            nil, Region(RegionRect(x: 45, y: 0, width: 4, height: 80)),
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
                let direct = Self.graph(repair: repair, pointer: pointer, isDirect: true)
                #expect(direct.violation(repairing: repair) == nil, "\(direct)")
                #expect(direct.passes.allSatisfy { $0.write.resource == .target })
                for converts in [false, true] {
                    for copies in [false, true] {
                        let graph = Self.graph(
                            repair: repair, converts: converts, pointer: pointer,
                            servesCopies: copies)
                        #expect(graph.violation(repairing: repair) == nil, "\(graph)")
                    }
                }
            }
        }
    }

    @Test func aFrameWithoutAPointerIsOnePass() {
        #expect(Self.graph().passes.map(\.work) == [.copy])
        #expect(Self.graph(converts: true).passes.map(\.work) == [.convert])
        // A pointer that only moves elsewhere costs this repair nothing.
        let corner = Region(RegionRect(x: 0, y: 0, width: 10, height: 10))
        #expect(
            Self.graph(repair: corner, converts: true, pointer: Self.pointer).passes.map(\.work)
                == [.convert])
    }

    /// The pointer is blended aside only where it shows, and the rest of the
    /// frame converts straight from the composition.
    @Test func aConvertedPointerBlendsOnlyWhereItShows() {
        let graph = Self.graph(converts: true, pointer: Self.pointer)
        #expect(graph.intermediatePixelCount == 16 * 16)
        #expect(Self.graph(pointer: Self.pointer).intermediatePixelCount == 0)
        let passes = graph.passes
        #expect(passes.map(\.work) == [.copy, .blendPointer, .convert, .convert])
        #expect(passes[0].write.region == Region(Self.pointer))
        #expect(passes[2].reads.map(\.resource) == [.composition])
        #expect(passes[2].write.region.intersection(passes[3].write.region).isEmpty)
    }

    @Test func brokenGraphsAreNamed() {
        let whole = Region(Self.output)
        let pointer = Region(Self.pointer)
        func use(_ resource: FrameGraph.Resource, _ region: Region) -> FrameGraph.Use {
            .init(resource: resource, region: region)
        }
        func violation(_ passes: [FrameGraph.Pass]) -> FrameGraph.Violation? {
            FrameGraph(output: Self.output, passes: passes).violation(repairing: nil)
        }
        let write = FrameGraph.Pass(
            work: .copy, reads: [use(.composition, whole)], write: use(.target, whole))
        #expect(violation([]) == .incompleteTarget)
        #expect(violation([write]) == nil)
        #expect(
            violation([
                .init(
                    work: .convert, reads: [use(.pointerBlend, pointer)],
                    write: use(.target, whole))
            ]) == .unwrittenRead(pass: 0, .pointerBlend))
        // Blending over a target reads what it holds.
        #expect(
            violation([
                .init(
                    work: .blendPointer, reads: [use(.target, pointer)],
                    write: use(.target, pointer)), write,
            ]) == .unwrittenRead(pass: 0, .target))
        #expect(
            violation([
                write,
                .init(
                    work: .copy, reads: [use(.composition, pointer)],
                    write: use(.pointerBlend, pointer)),
            ]) == .unusedWrite(pass: 1))
        #expect(
            violation([
                .init(
                    work: .blendPointer, reads: [use(.composition, pointer)],
                    write: use(.composition, pointer)), write,
            ]) == .compositionWritten(pass: 0))
    }
}
