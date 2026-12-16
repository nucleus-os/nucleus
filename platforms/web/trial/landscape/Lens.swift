import NucleusUI

@MainActor
final class Lens: View {
    let backdrop = BackdropView(effect: .gaussianBlur(sigma: 0))
    var move: ((Point) -> Void)?
    override init() {
        super.init()
        addTracking()
        backdrop.isHitTestingEnabled = false
        addSubview(backdrop)
        let finish = Finish()
        finish.isHitTestingEnabled = false
        addSubview(finish)
    }
    isolated deinit {}
    override func layout() {
        for child in subviews { child.frame = bounds }
        backdrop.cornerRadius = CornerRadius(bounds.size.width / 2)
    }
    override func handleEvent(_ event: Event) -> EventHandling {
        switch event.type {
        case .pointerDown, .pointerDragged, .touchDown, .touchMoved:
            move?(convert(event.location, to: superview))
            return .handled
        case .pointerUp, .pointerCancelled, .touchUp, .touchCancelled: return .handled
        default: return super.handleEvent(event)
        }
    }
    private final class Finish: View {
        isolated deinit {}
        override func draw(in context: GraphicsContext) {
            var path = Path()
            path.addEllipse(in: bounds)
            let d = bounds.size.width
            context.fill(
                path,
                with: .linearGradient(
                    from: .zero, to: Point(x: d, y: d),
                    stops: [
                        .init(location: 0, color: Color(1, 1, 1, 0.32)),
                        .init(location: 1, color: Color(0.78, 0.79, 1, 0.045)),
                    ]))
            context.lineWidth = 1.4
            let glass = Color(1, 1, 1, 154.0 / 255.0)
            context.stroke(path, with: .color(glass))
            for i in -1...1 {
                for j in -1...1 {
                    var dot = Path()
                    dot.addEllipse(
                        in: Rect(
                            x: d / 2 + Double(i * 6) - 1.35, y: d / 2 + Double(j * 6) - 1.35,
                            width: 2.7, height: 2.7))
                    context.fill(dot, with: .color(glass))
                }
            }
        }
    }
}
