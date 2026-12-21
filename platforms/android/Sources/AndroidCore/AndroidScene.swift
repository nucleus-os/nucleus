internal import NucleusPresentation
internal import NucleusRendering
internal import RenderModel

/// UI-looper state outlives the window. Each publication is a complete
/// snapshot, so replacing an unclaimed revision never loses a delta.
final class AndroidScene {
    private var revision: UInt64 = 0
    private var selected = false
    private(set) var dirty = false

    func receiveTouch(_ event: TouchEvent) {
        // ACTION_UP commits the reference scene's selection on the next UI frame.
        guard event.action == 1 else { return }
        selected.toggle()
        dirty = true
    }

    func publish(width: Int32, height: Int32, reference: Bool, target: FrameTarget? = nil)
        -> ScenePublication
    {
        var tree = LayerTree()
        if reference {
            var transaction = Transaction(contextId: compositorContextId)
            transaction.created = [
                LayerCreated(
                    nodeId: 1, kind: .container,
                    anchorPoint: Point2D(x: 0, y: 0),
                    bounds: Bounds(w: Float(width), h: Float(height)),
                    visualStyle: VisualStyle(
                        backgroundColor: selected ? .init(0, 0, 1, 1) : .init(0, 1, 0, 1)))
            ]
            transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
            guard case .success = TransactionApplier.apply(transaction, to: &tree) else {
                preconditionFailure("Invalid Android reference scene")
            }
        }
        var source = RenderPublication()
        revision += 1
        dirty = false
        return ScenePublication(
            scene: source.publish(
                &tree, revision: revision, presentationNs: target?.presentationNanoseconds),
            elapsedNs: 0)
    }
}
