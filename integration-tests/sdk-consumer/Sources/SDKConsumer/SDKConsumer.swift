import GPUViewConsumer
import Nucleus
import Renderer

@main
struct SDKConsumer: App {
    private let title = TextRun(text: "Nucleus SDK Consumer", font: .systemFont(ofSize: 14))

    init() {
        precondition(FrameDriver(frames: 3).frames == 3)
    }

    var body: some Scene {
        WindowGroup(title.text) {
            ConsumerView()
        }
    }
}

@MainActor
private final class ShaderView: View {
    private let glass = BackdropView(effect: .gaussianBlur(sigma: 3))

    override init() {
        super.init()
        layoutStyle.padding = LayoutInsets(top: 4, right: 4, bottom: 4, left: 4)
        glass.layoutStyle.width = .points(20)
        glass.layoutStyle.height = .points(20)
        addArrangedSubview(glass)
    }

    override func draw(in context: GraphicsContext) {
        let shader = Shader(
            sksl: "uniform float4 c; half4 main(float2 p) { return half4(c); }",
            arguments: [.color(Color(0.12, 0.48, 0.70, 1))])
        context.fill(bounds, with: .shader(shader, bounds: bounds))
    }
}

/// GPU content over painted content. A press makes the disc swell.
@MainActor
private final class ConsumerView: View {
    private let pulse = PulseView()

    override init() {
        super.init()
        backgroundColor = Color(0.12, 0.48, 0.70, 1)
        let shader = ShaderView()
        shader.frame = Rect(x: 0, y: 0, width: 32, height: 32)
        addSubview(shader)
        addSubview(pulse)
    }

    override func layout() { pulse.frame = bounds }

    override func handleEvent(_ event: Event) -> EventHandling {
        guard event.type == .pointerDown else { return super.handleEvent(event) }
        pulse.pulse()
        return .handled
    }
}
