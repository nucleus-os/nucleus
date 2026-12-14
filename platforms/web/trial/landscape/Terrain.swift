import NucleusUI
import NucleusLayers

@MainActor
final class Terrain: View {
    private let effect: RuntimeEffect
    private let preview: Bool
    var sceneIndex = 0 { didSet { if oldValue != sceneIndex { setNeedsDisplay() } } }
    var phase: Float = 0 { didSet { if oldValue != phase { setNeedsDisplay() } } }
    var relief: Float = 0.6 { didSet { if oldValue != relief { setNeedsDisplay() } } }

    init(_ effect: RuntimeEffect, preview: Bool = false) {
        self.effect = effect
        self.preview = preview
        super.init()
        isHitTestingEnabled = false
    }
    isolated deinit {}

    override func draw(in context: GraphicsContext) {
        var path = Path()
        path.addRoundedRect(bounds, radius: preview ? 9 : 22)
        context.fill(
            path, effect: effect,
            uniforms: [
                Float(bounds.size.width), Float(bounds.size.height), phase, Float(sceneIndex),
                relief,
            ])
    }
}
