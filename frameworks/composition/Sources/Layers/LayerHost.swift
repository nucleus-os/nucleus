internal import BitmeadowGeometry

@MainActor
package final class LayerHost: Layer, ~Sendable {
    package init(context: Context, targetContextID: ContextID, frame: GeometryRect = .zero) {
        super.init(
            context: context,
            id: context.allocateLayerID(),
            descriptor: LayerDescriptor(kind: .host, frame: frame, targetContextID: targetContextID)
        )
        context.layers[id] = self
    }
}
