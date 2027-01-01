@testable import RenderModel
import Testing

// per-layer geometry (world matrix / clip / visible rect / combined opacity),
// remote-host inline resolution + damage fact, the damage-fact lowering family,
// native/external tracking gates, and the visual-state signatures.
// Hardware-independent.
@Suite struct PresentationSceneTests {
    static func approxD(_ a: Double, _ b: Double, _ eps: Double = 1e-4) -> Bool {
        abs(a - b) <= eps
    }

    static func target() -> RenderTarget {
        RenderTarget(
            outputId: 1, logicalRect: LogicalRect(x: 0, y: 0, width: 200, height: 200),
            pixelSize: PixelSize(width: 400, height: 400), scale: 1, fractionalScale: 2,
            overlayUsableArea: UsableArea(x: 0, y: 0, w: 200, h: 200))
    }

    static func dockLayer() -> Layer {
        var layer = Layer(id: 1, kind: .container)
        layer.role = .dock
        layer.model.properties.bounds = Bounds(w: 100, h: 50)
        return layer
    }

    @Test func lowerLayerInputGeometry() {
        // world geometry + combined opacity.
        var layer = Layer(id: 1, kind: .container)
        layer.model.properties.position = Point2D(x: 10, y: 20)
        layer.model.properties.bounds = Bounds(w: 100, h: 50)
        layer.model.properties.opacity = 0.5
        let input = lowerLayerInput(
            layerId: 1, model: layer.model.properties, presentation: layer.presentation,
            content: layer.content, parentMatrix: M44.identity,
            parentOpacity: 0.8, parentClip: .none,
            parentFrame: nil, layerOpacity: layer.effectiveOpacity())!
        #expect(
            Self.approxD(input.layerRect.x, 10) && Self.approxD(input.layerRect.y, 20),
            "input-rect-origin")
        #expect(
            Self.approxD(input.layerRect.width, 100) && Self.approxD(input.layerRect.height, 50),
            "input-rect-size")
        #expect(abs(input.combinedOpacity - 0.4) < 1e-5, "input-combined-opacity")
        #expect(input.visibleRect != nil, "input-visible")
    }

    @Test func fullyClippedLayerNil() {
        let layer = Layer(id: 1, kind: .container)
        #expect(
            lowerLayerInput(
                layerId: 1, model: layer.model.properties, presentation: layer.presentation,
                content: layer.content, parentMatrix: M44.identity,
                parentOpacity: 1, parentClip: .empty, parentFrame: nil, layerOpacity: 1) == nil,
            "input-clipped-nil")
    }

    @Test func backdropIdsAreDistinct() {
        let id1 = surfaceBackdropLayerId(5, .waylandSurface, 0)
        let id2 = surfaceBackdropLayerId(5, .kdeSurface, 0)
        #expect(id1 != 0 && id2 != 0 && id1 != id2, "backdrop-id-distinct")
    }
}
