import NucleusUI

@MainActor
final class Terrain: View {
    private let effect: String
    private let preview: Bool
    var sceneIndex = 0 { didSet { if oldValue != sceneIndex { setNeedsDisplay() } } }
    var phase: Float = 0 { didSet { if oldValue != phase { setNeedsDisplay() } } }
    var relief: Float = 0.6 { didSet { if oldValue != relief { setNeedsDisplay() } } }

    init(_ effect: String, preview: Bool = false) {
        self.effect = effect
        self.preview = preview
        super.init()
        isHitTestingEnabled = false
    }
    isolated deinit {}

    override func draw(in context: GraphicsContext) {
        var path = Path()
        path.addRoundedRect(bounds, radius: preview ? 9 : 22)
        let shader = Shader(
            sksl: effect,
            arguments: [
                .float2(Float(bounds.size.width), Float(bounds.size.height)),
                .float(phase), .float(Float(sceneIndex)), .float(relief),
            ])
        context.fill(path, with: .shader(shader, bounds: bounds))
    }
}
