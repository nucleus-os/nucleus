import NucleusRenderModel
import NucleusTypes
import Testing

@testable import NucleusRenderer

/// A frame samples only the client surfaces that reach its output, so a
/// window wholly on one output never reads as presented by another.
@Suite struct FrameSamplingTests {
    private func tree(surfaces: [(id: UInt32, x: Float)]) -> LayerTree? {
        var tree = LayerTree()
        var transaction = Transaction(contextId: compositorContextId)
        for (index, surface) in surfaces.enumerated() {
            let node = UInt64(index + 1)
            var layer = LayerCreated(
                nodeId: node, kind: .container, position: Point2D(x: surface.x, y: 0),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 200, h: 200))
            layer.initialContent = .external(ClientSurfaceID(raw: surface.id))
            transaction.created.append(layer)
            transaction.inserted.append(
                LayerInserted(nodeId: node, parentId: 0, index: UInt32(index)))
        }
        guard case .success = TransactionApplier.apply(transaction, to: &tree) else {
            return nil
        }
        return tree
    }

    private func sampled(_ tree: LayerTree, outputAtX x: Double) -> [UInt64] {
        FrameSampling.clientSurfaceIDs(
            tree: tree, outputID: 1,
            logicalRect: GlobalLogicalRect(x: x, y: 0, width: 1000, height: 800),
            pixelSize: OutputPixelSize(width: 2000, height: 1600), fractionalScale: 2,
            lockContexts: nil)
    }

    @Test func aFrameSamplesOnlyTheSurfacesThatReachItsOutput() throws {
        // One window on the left output, one straddling the edge, one on the
        // right output.
        let tree = try #require(
            tree(surfaces: [(id: 7, x: 100), (id: 8, x: 900), (id: 9, x: 1500)]))
        #expect(sampled(tree, outputAtX: 0) == [7, 8])
        #expect(sampled(tree, outputAtX: 1000) == [8, 9])
    }
}
