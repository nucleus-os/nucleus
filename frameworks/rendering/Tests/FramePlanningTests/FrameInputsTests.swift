import NucleusGraphics
import RenderModel
import Testing

@testable import FramePlanning

// Snapshot inputs and the changes that reach each target.
@Suite struct FrameInputsTests {
    @Test func renderInputsSnapshotCarriage() {
        let inputs = RenderInputsSnapshot(
            backgroundAnimationActive: true, layerShellActiveOnOutput: false,
            overlayTarget: true, overlayOutputId: 3, keyWindowId: 42,
            systemAppearance: .dark, sessionLocked: false, lockLayerIds: [])
        #expect(inputs.overlayTarget && inputs.overlayOutputId == 3, "inputs-overlay")
        #expect(
            inputs.keyWindowId == 42 && inputs.systemAppearance == .dark, "inputs-key-appearance")
        #expect(inputs.lockLayerIds.isEmpty, "inputs-no-lock")
    }

    @MainActor
    @Test func aShadowReachesTheOutputBeforeItsWindowAndLeavesWithIt() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        let target = RenderTargetAssembly.make(
            .init(
                outputId: 2, logicalRect: .init(x: 800, y: 0, width: 800, height: 600),
                pixelSize: .init(width: 1000, height: 750), fractionalScale: 1.25))
        var demand = FrameDemand()
        demand.update(store.tree, revision: store.revision, target: target)
        var insert = Transaction(contextId: compositorContextId)
        var layer = LayerCreated(
            nodeId: 7, kind: .container, position: .init(x: 500, y: 20),
            anchorPoint: .init(), bounds: .init(w: 64, h: 64))
        layer.visualStyle = VisualStyle(
            shadow: LayerShadow(
                offsetX: 12, offsetY: 4, blurRadius: 30, color: Color(r: 0, g: 0, b: 0, a: 1)))
        insert.created = [layer]
        insert.inserted = [LayerInserted(nodeId: 7, parentId: 0, index: 0)]
        try store.ingest(insert).get()
        demand.update(store.tree, revision: store.revision, target: target)
        #expect(demand.lastChange == 0)
        _ = try #require(store.publish())

        store.addAnimation(
            layerId: 7,
            AnimationRecord(
                id: .init(raw: 1), layerId: 7,
                animation: .basic(
                    .init(keyPath: .positionX, fromValue: 500, toValue: 704, duration: 1))))
        demand.update(store.tree, revision: store.revision, target: target)
        #expect(demand.animating && demand.lastChange == store.revision)
        let model = try #require(store.publish())
        let end = try #require(model.samplingAnimations(at: 1_000_000_000))
        let plan = PresentationWalk.buildFramePlan(
            tree: end.tree, target: target, frame: .init(outputId: 2, width: 1000, height: 750))
        #expect(plan.drawn.values.contains { $0.coverage.x + $0.coverage.width > 0 })
        var remove = Transaction(contextId: compositorContextId)
        remove.removed = [LayerRemoved(nodeId: 7)]
        try store.ingest(remove).get()
        demand.update(store.tree, revision: store.revision, target: target)
        #expect(!demand.animating && demand.lastChange == store.revision)
    }
}
