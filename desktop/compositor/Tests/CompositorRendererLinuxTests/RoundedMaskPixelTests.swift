import FrameExecution
import BitmeadowGraphics
internal import BitmeadowRendering
import RenderModel
import Testing

/// How much of a pixel a rounded mask covers depends on where the pixel lies
/// and on the mask alone. No damage, cover or cut of a draw changes it.
@MainActor
@Suite struct RoundedMaskPixelTests {
    enum Cut: CaseIterable {
        /// The frame repairs one corner alone.
        case repair
        /// The frame is whole. A layer above hides the rest of the content.
        case cover
    }

    enum Content: CaseIterable {
        case fill, client
    }

    @Test(arguments: Cut.allCases, Content.allCases)
    func gpuHeadless_aCornerIsTheSameHoweverItsDrawIsCut(_ cut: Cut, _ content: Content) throws {
        try withNativeFrames(Self.scene(cut, content), side: 64) { frames in
            frames.isDirect = true
            try frames.commit(
                [[UInt8]](repeating: [200, 120, 40, 255], count: 16 * 16).flatMap { $0 })
            let image = try frames.makeImage()
            let history = FinalPassHistory()
            _ = try frames.render(frames.prepare(), into: image, history: history)
            frames.answer()
            #expect(try frames.compare(image, frames.redraw(), "whole"))
            if cut == .repair {
                var update = LayerPropertyUpdate(nodeId: 3)
                update.position = Point2D(x: 10, y: 8)
                var change = Transaction(contextId: compositorContextId)
                change.propertyUpdates = [update]
                try frames.edit(change)
                let rendered = try frames.render(frames.prepare(), into: image, history: history)
                #expect(rendered.written != nil)
                #expect(try frames.compare(image, frames.redraw(), "repaired"))
            }
        }
    }

    /// A parent with a rounded mask, content that ends inside the mask's right
    /// corners, and above them a translucent layer at the upper left corner or
    /// an opaque one over all but the left corners. What the content fills of
    /// the mask is no rounded rectangle.
    private static func scene(_ cut: Cut, _ content: Content) -> Transaction {
        let parent = FrameDriverTests.layer(1, x: 8, y: 8, w: 48, h: 48)
        var mask = LayerPropertyUpdate(nodeId: 1)
        mask.clip = .some(
            RenderClip(
                rect: (0, 0, 48, 48), radii: (12, 12, 12, 12), antiAlias: true,
                transform: .identity))
        var child = FrameDriverTests.layer(2, x: 0, y: 0, w: 42, h: 48)
        var sample = LayerPropertyUpdate(nodeId: 2)
        switch content {
        case .fill:
            child.visualStyle = VisualStyle(
                backgroundColor: Color(r: 200 / 255, g: 120 / 255, b: 40 / 255, a: 1))
        case .client:
            child.initialContent = .external(ClientSurfaceID(raw: RepairPixelTests.client))
            sample.contentSample = ContentSample(
                sourceSurfaceId: UInt64(RepairPixelTests.client), srcSize: (16, 16),
                logicalSize: child.bounds, opaqueFullSurface: true)
        }
        var above: LayerCreated
        switch cut {
        case .repair:
            above = FrameDriverTests.layer(3, x: 8, y: 8, w: 16, h: 16)
            above.visualStyle = VisualStyle(
                backgroundColor: Color(r: 0, g: 0, b: 1, a: 51 / 255))
        case .cover:
            above = FrameDriverTests.layer(3, x: 24, y: 4, w: 36, h: 56)
            above.visualStyle = VisualStyle(backgroundColor: Color(r: 0, g: 0, b: 1, a: 1))
        }
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [parent, child, above]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: .max),
            LayerInserted(nodeId: 2, parentId: 1, index: .max),
            LayerInserted(nodeId: 3, parentId: 0, index: .max),
        ]
        transaction.propertyUpdates = content == .client ? [mask, sample] : [mask]
        return transaction
    }
}
