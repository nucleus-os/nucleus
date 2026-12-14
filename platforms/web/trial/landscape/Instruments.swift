import NucleusUI
import NucleusLayers

func ink(_ argb: UInt32) -> Color {
    Color(
        Float(argb >> 16 & 255) / 255, Float(argb >> 8 & 255) / 255, Float(argb & 255) / 255,
        Float(argb >> 24) / 255)
}
let lilac = ink(0xffbba3ff), paper = ink(0xfff7f7fb), muted = ink(0xffaaaab7)
let lineColor = ink(0xff303038), panelColor = ink(0xff19191f)

@MainActor
func caption(_ text: String, _ size: Float, _ color: Color = paper, bold: Bool = false) -> Label {
    let label = Label(text)
    label.font = .systemFont(ofSize: size, weight: bold ? .bold : .regular)
    label.textColor = color
    label.isHitTestingEnabled = false
    return label
}

extension GraphicsContext {
    func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double, _ color: Color) {
        var path = Path()
        path.addRoundedRect(Rect(x: x, y: y, width: w, height: h), radius: radius)
        fill(path, with: .color(color))
    }
}

@MainActor
class ActionControl: Control {
    var activate: (() -> Void)?
    override init() {
        super.init()
        accessibilityRole = .button
    }
    isolated deinit {}
    override var drawsFocusRing: Bool { false }
    override func performPrimaryAction(event: Event) -> EventHandling {
        activate?()
        return .handled
    }
}

@MainActor
final class Glyph: ActionControl {
    enum Symbol { case mark, reset, pause, play, previous, next, expand }
    var symbol: Symbol { didSet { setNeedsDisplay() } }
    init(_ symbol: Symbol, _ name: String) {
        self.symbol = symbol
        super.init()
        accessibilityLabel = name
        if symbol == .mark { isHitTestingEnabled = false; isAccessibilityElement = false }
    }
    isolated deinit {}
    override func draw(in context: GraphicsContext) {
        let hover = isHovered || isPressed
        var size = 16.0, color = paper
        let cx = bounds.size.width / 2, cy = bounds.size.height / 2
        switch symbol {
        case .mark: size = 32; color = lilac
        case .reset: size = 17; color = hover ? paper : muted
        case .expand: size = 18; color = hover ? paper : muted
        case .pause, .play:
            size = 15
            context.box(cx - 21, cy - 21, 42, 42, 21, ink(hover ? 0x99ffffff : 0x38ffffff))
        case .previous, .next:
            context.box(cx - 20, cy - 20, 40, 40, 20, ink(hover ? 0x66ffffff : 0x2affffff))
        }
        context.scaleBy(x: size / 24, y: size / 24)
        context.translateBy(x: cx, y: cy)
        context.lineCap = .round
        context.lineWidth = symbol == .pause ? 5 : 2.4
        func stroke(_ x: Double, _ y: Double, _ u: Double, _ v: Double) {
            var path = Path()
            path.move(to: Point(x: x, y: y))
            path.addLine(to: Point(x: u, y: v))
            context.stroke(path, with: .color(color))
        }
        switch symbol {
        case .mark:
            for _ in 0..<12 {
                stroke(0, 4.6, 0, 10.7)
                context.concatenate(.rotation(degrees: 30))
            }
        case .reset:
            var arc = Path()
            arc.addArc(in: Rect(x: -9, y: -9, width: 18, height: 18), start: -140, sweep: 291)
            context.stroke(arc, with: .color(color))
            stroke(-8, -10, -8, -5)
            stroke(-8, -5, -3, -5)
        case .pause:
            stroke(-5, -8, -5, 8)
            stroke(5, -8, 5, 8)
        case .play:
            var triangle = Path()
            triangle.move(to: Point(x: -6, y: -10))
            triangle.addLine(to: Point(x: 10, y: 0))
            triangle.addLine(to: Point(x: -6, y: 10))
            triangle.close()
            context.fill(triangle, with: .color(color))
        case .previous, .next:
            if symbol == .previous { context.concatenate(.rotation(degrees: 180)) }
            stroke(-9, 0, 9, 0)
            stroke(2, -7, 9, 0)
            stroke(2, 7, 9, 0)
        case .expand:
            for _ in 0..<4 {
                stroke(4, 10, 10, 10)
                stroke(10, 4, 10, 10)
                context.concatenate(.rotation(degrees: 90))
            }
        }
    }
}

@MainActor
final class Swatch: ActionControl {
    let preview: Terrain
    let label: Label
    init(_ effect: RuntimeEffect, index: Int, name: String) {
        preview = Terrain(effect, preview: true)
        label = caption(name, 13, muted, bold: true)
        super.init()
        accessibilityLabel = name
        preview.sceneIndex = index
        addSubview(preview)
        label.alignment = .center
        addSubview(label)
    }
    isolated deinit {}
    override func layout() {
        preview.frame = Rect(x: 3, y: 3, width: bounds.size.width - 6, height: 58)
        label.placeBaseline(at: 81, x: 0, width: bounds.size.width)
    }
    override func controlStateDidChange() {
        super.controlStateDidChange()
        label.textColor = isSelected ? lilac : muted
    }
    override func draw(in context: GraphicsContext) {
        if isSelected { context.box(0, 0, bounds.size.width, 64, 12, lilac) }
        context.box(2, 2, bounds.size.width - 4, 60, 10, panelColor)
    }
}

@MainActor
final class Track: Slider {
    isolated deinit {}
    override var drawsFocusRing: Bool { false }
}

@MainActor
final class GlassSwitch: Toggle {
    let label = caption("Glass lens", 15)
    override init() {
        super.init()
        accessibilityLabel = label.text
        addSubview(label)
    }
    isolated deinit {}
    override var drawsFocusRing: Bool { false }
    override func layout() { label.placeBaseline(at: 25, x: 0, width: bounds.size.width - 50) }
    override func hoverStateDidChange() {
        super.hoverStateDidChange()
        label.textColor = isHovered ? lilac : paper
    }
    override func draw(in context: GraphicsContext) {
        let end = bounds.size.width
        context.box(end - 38, 8, 38, 22, 11, isOn ? lilac : lineColor)
        context.box(end - (isOn ? 19 : 35), 11, 16, 16, 8, isOn ? ink(0xff211b2e) : paper)
    }
}

@MainActor
final class Lens: View {
    let backdrop = VisualEffectView(blendingMode: .withinWindow, state: .active)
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
            let glass = ink(0x9affffff)
            context.stroke(path, with: .color(glass))
            for i in -1...1 {
                for j in -1...1 {
                    context.box(
                        d / 2 + Double(i * 6) - 1.35, d / 2 + Double(j * 6) - 1.35, 2.7, 2.7, 1.35,
                        glass)
                }
            }
        }
    }
}
