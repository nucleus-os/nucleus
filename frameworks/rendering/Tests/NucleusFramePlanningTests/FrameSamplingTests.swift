import NucleusRenderModel
import NucleusPresentation
import NucleusWindowing
import Testing

@testable import NucleusFramePlanning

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
        FrameSampling.contributions(
            tree: tree, outputID: 1,
            logicalRect: GlobalLogicalRect(x: x, y: 0, width: 1000, height: 800),
            pixelSize: OutputPixelSize(width: 2000, height: 1600), fractionalScale: 2,
            lockContexts: nil
        ).map(\.clientSurfaceID)
    }

    @Test func aFrameSamplesOnlyTheSurfacesThatReachItsOutput() throws {
        // One window on the left output, one straddling the edge, one on the
        // right output.
        let tree = try #require(
            tree(surfaces: [(id: 7, x: 100), (id: 8, x: 900), (id: 9, x: 1500)]))
        #expect(sampled(tree, outputAtX: 0) == [7, 8])
        #expect(sampled(tree, outputAtX: 1000) == [8, 9])
    }

    @Test func repeatedViewsPreserveEachTransformAndOnlyVisibleArea() throws {
        let tree = try #require(tree(surfaces: [(id: 7, x: 100), (id: 7, x: 900)]))
        let views = FrameSampling.contributions(
            tree: tree, outputID: 1,
            logicalRect: GlobalLogicalRect(x: 0, y: 0, width: 1000, height: 800),
            pixelSize: OutputPixelSize(width: 2000, height: 1600), fractionalScale: 2,
            lockContexts: nil)
        #expect(views.map(\.clientSurfaceID) == [7, 7])
        #expect(views.map(\.layerID) == [1, 2])
        #expect(views.map(\.destination.x) == [200, 1800])
        #expect(views.map { $0.visible.bounds?.width } == [400, 200])
    }

    @Test func opaqueCoverageCanHideAViewStillNeededByABackdrop() throws {
        let plan = FramePlan()
        plan.reset(FrameInfo(outputId: 1, width: 100, height: 80))
        let bounds = PlanRect(x: 0, y: 0, w: 100, h: 80)
        plan.appendTextureQuad(
            TextureQuad(
                layerId: 1, role: .content, texture: PlanTextureHandle(raw: 17),
                dst: bounds, src: bounds, alpha: 1))
        let covered = PlanRect(x: 45, y: 0, w: 5, h: 80)
        plan.appendTextureQuad(
            TextureQuad(
                layerId: 3, role: .content, texture: PlanTextureHandle(raw: 18),
                dst: covered, src: covered, alpha: 1))
        plan.appendBackdropExecSpec(
            ExecSpec(
                layerId: 2, groupId: 1, region: bounds, shape: .rect((0, 0, 100, 80)), mask: .none))
        plan.appendFillQuad(
            FillQuad(
                dst: PlanRect(x: 0, y: 0, w: 50, h: 80), color: (0, 0, 0, 1), blendMode: .src))
        plan.cullOccludedOps()
        let view = try #require(plan.contributions.first)
        #expect(view.backdropInput)
        #expect(view.visible == Region(RegionRect(x: 50, y: 0, width: 50, height: 80)))
        #expect(view.source == RenderRect(x: 0, y: 0, w: 100, h: 80))
        let hidden = try #require(plan.contributions.last)
        #expect(hidden.clientSurfaceID == 18)
        #expect(hidden.visible.isEmpty && hidden.backdropInput)
    }
}
