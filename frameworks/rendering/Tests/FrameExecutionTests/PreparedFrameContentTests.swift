import NucleusGraphics
import RenderModel
import Testing

@testable import FrameExecution
@testable import FramePlanning

/// What a prepared frame says of its target before any renderer sees it: how
/// much of an image it repairs, and whether anything shows through it.
@Suite struct PreparedFrameContentTests {
    private static let sRGB8 = OutputColorPipeline(color: .sRGBDefault, targetBits: 8)

    @Test func finalPassRepairsFromEachImagesLastSubmission() {
        final class Slot {}
        let slots = [Slot(), Slot(), Slot()]
        defer { withExtendedLifetime(slots) {} }
        let history = FinalPassHistory()
        let targets = slots.map { history.target(for: $0) }
        let left = RegionRect(x: 5, y: 7, width: 4, height: 6)
        let right = RegionRect(x: 29, y: 11, width: 2, height: 8)
        func draw(_ index: Int, _ damage: Region?, _ pipeline: OutputColorPipeline? = Self.sRGB8)
            -> Region?
        {
            let repair = targets[index].begin(pipeline: pipeline, damage: damage)
            targets[index].submitted()
            return repair
        }
        #expect(draw(0, nil) == nil)
        #expect(draw(1, Region(left)) == nil)
        #expect(draw(2, Region(right)) == nil)
        #expect(draw(0, Region()) == Region(rectangles: [left, right]))
        #expect(draw(1, Region()) == Region(right))
        // A discarded recording cannot establish new contents.
        _ = targets[0].begin(pipeline: Self.sRGB8, damage: Region(left))
        #expect(draw(0, Region()) == nil)
        #expect(draw(1, Region()) == Region(left))
        var warm = Self.sRGB8
        warm.nightLightKelvin = 3400
        #expect(draw(1, Region(), warm) == nil)
        #expect(draw(0, Region(), warm) == nil)
        #expect(draw(0, Region(right), warm) == Region(right))
        #expect(draw(1, nil, warm) == nil)
        #expect(draw(0, Region(), warm) == nil)
        #expect(draw(1, Region(), nil) == nil)
        #expect(draw(0, Region(), warm) == nil)
        #expect(draw(0, Region(), warm) == Region(RegionRect(x: 0, y: 0, width: 1, height: 1)))
        history.invalidate()
        #expect(draw(0, Region(right), warm) == nil)
    }

    @Test func surfaceOpacityFollowsCompositionAndFinalPass() {
        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(x: 0, y: 0, width: 64, height: 64),
            pixelSize: PixelSize(width: 64, height: 64),
            scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())
        var plan = FramePlan()
        let rect = PlanRect(x: 0, y: 0, w: 64, h: 64)
        var tree = LayerTree()
        var publication = RenderPublication()
        let snapshot = publication.publish(&tree, revision: 1)
        func output(_ pipeline: OutputColorPipeline? = nil, _ replacement: FramePlan? = nil)
            -> PreparedFrame
        {
            FrameDraft(
                FramePlanRequest(
                    snapshot: snapshot, target: target, frame: FrameInfo(outputId: 1)),
                plan: replacement ?? plan, content: FrameContent(), planNs: 0
            ).prepared(
                with: FrameDraft.Facts(
                    generations: FrameGenerations(), contentRange: .standard,
                    colorPipeline: pipeline))
        }
        plan.appendTextureQuad(TextureQuad(dst: rect, src: rect, alpha: 0.5))
        #expect(output().isOpaque)
        plan.appendFillQuad(
            FillQuad(dst: rect, color: (0, 0, 0, 0.999), blendMode: .src))
        #expect(!output().isOpaque)
        #expect(output(Self.sRGB8).isOpaque)
        var replacement = FramePlan()
        replacement.appendTextureQuad(
            TextureQuad(dst: rect, src: rect, alpha: 1, blendMode: .src))
        #expect(!output(nil, replacement).isOpaque)
    }
}
