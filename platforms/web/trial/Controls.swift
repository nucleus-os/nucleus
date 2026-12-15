import NucleusUI

typealias StudioView = OrbitStudio

// Retained application views. All geometry, control actions and drawing live here.
@MainActor
final class OrbitStudio: View {
    static let windowTitle = "Orbit studio"
    private let art = OrbitPrint()
    private let title = Label("Orbit studio")
    private let eyebrow = Label("NUCLEUS    /    PRINT LAB")
    private let density = Label()
    private let rings = Label("Guide rings")
    private let status = Label()
    private let slider = Slider()
    private let guides = Toggle(isOn: true)
    private let colors = Button(title: " Next palette")
    private let reset = Button(title: " Reset")
    private let buttons = StackView(axis: .horizontal, spacing: 10, distribution: .fillEqually)

    override init() {
        super.init()
        title.fontSize = 34
        eyebrow.fontSize = 12
        eyebrow.textColor = Color(0.70, 0.65, 1, 1)
        status.textColor = Color(0.68, 0.70, 0.78, 1)
        slider.minimumValue = 6
        slider.maximumValue = 36
        slider.step = 1
        slider.value = 18
        slider.accessibilityLabel = "Petals"
        guides.accessibilityLabel = "Guide rings"
        buttons.addArrangedSubview(colors)
        buttons.addArrangedSubview(reset)
        for view: View in [art, title, eyebrow, density, rings, slider, guides, buttons, status] {
            addSubview(view)
        }
        slider.onChange { [weak self] _ in self?.refresh() }
        guides.onChange { [weak self] _ in self?.refresh() }
        colors.onPress { [weak self] _ in
            guard let self else { return }
            art.inkIndex = (art.inkIndex + 1) % 3
            refresh()
        }
        reset.onPress { [weak self] _ in
            guard let self else { return }
            art.inkIndex = 0
            slider.value = 18
            guides.isOn = true
            refresh()
        }
        refresh()
    }

    isolated deinit {}

    // The probe observes all three controls in a single scalar after frame submission.
    var selection: Int32 {
        Int32(art.inkIndex * 1000 + art.count * 10 + (art.guides ? 1 : 0))
    }

    private func refresh() {
        art.count = Int(slider.value)
        art.guides = guides.isOn
        density.text = "Petals     /     \(art.count)"
        status.text = ["01    ·    Apricot", "02    ·    Lagoon", "03    ·    Iris"][art.inkIndex]
        art.setNeedsDisplay()
    }

    override func layout() {
        let w = bounds.size.width, h = bounds.size.height
        let narrow = w < 750
        let panel = narrow ? min(w - 48, 410) : 290.0
        let side = min(narrow ? w - 48 : w - panel - 104, h - (narrow ? 386 : 80), 620)
        let left = (w - side - (narrow ? 0 : panel + 56)) / 2
        let x = narrow ? (w - panel) / 2 : left + side + 56
        let y = narrow ? 44 + side : (h - 326) / 2
        art.frame = Rect(x: left, y: narrow ? 22 : (h - side) / 2, width: side, height: side)
        eyebrow.frame = Rect(x: x, y: y, width: panel, height: 20)
        title.frame = Rect(x: x, y: y + 25, width: panel, height: 48)
        status.frame = Rect(x: x, y: y + 78, width: panel, height: 24)
        density.frame = Rect(x: x, y: y + 136, width: panel, height: 22)
        slider.frame = Rect(x: x, y: y + 168, width: panel, height: 26)
        rings.frame = Rect(x: x, y: y + 216, width: panel - 46, height: 24)
        guides.frame = Rect(x: x + panel - 38, y: y + 216, width: 38, height: 22)
        buttons.frame = Rect(x: x, y: y + 278, width: panel, height: 46)
    }
}

@MainActor
private final class OrbitPrint: View {
    var count = 18
    var guides = true
    var inkIndex = 0
    isolated deinit {}

    override func draw(in context: GraphicsContext) {
        let inks: [(Color, Color)] = [
            (Color(1, 0.39, 0.24, 1), Color(1, 0.85, 0.53, 1)),
            (Color(0.1, 0.57, 0.85, 1), Color(0.52, 1, 0.8, 1)),
            (Color(0.52, 0.32, 1, 1), Color(1, 0.70, 0.93, 1)),
        ]
        let (first, second) = inks[inkIndex]
        let r = bounds.size.width / 2
        var paper = Path()
        paper.addRoundedRect(bounds, radius: 24)
        context.fillColor = Color(0.12, 0.12, 0.17, 1)
        context.fill(paper)
        context.translateBy(x: r, y: r)
        context.concatenate(.scale(x: r / 300, y: r / 300))
        if guides {
            context.strokeColor = Color(0.66, 0.64, 0.85, 0.34)
            context.lineWidth = 1
            for radius in stride(from: 40.0, through: 280, by: 40) {
                var circle = Path()
                circle.addEllipse(
                    in: Rect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius))
                context.stroke(circle)
            }
        }
        for i in 0..<count {
            context.withGraphicsState {
                context.concatenate(.rotation(degrees: Double(i) * 360 / Double(count)))
                context.concatenate(.translation(x: 0, y: -132))
                context.concatenate(.rotation(degrees: 29))
                var petal = Path()
                petal.addEllipse(in: Rect(x: -48, y: -132, width: 96, height: 264))
                context.fillColor = first
                context.alpha = 0.18
                context.fill(petal)
                context.alpha = 1
                context.lineWidth = 2
                context.strokeColor = second
                context.stroke(petal)
                var dot = Path()
                dot.addEllipse(in: Rect(x: -5, y: -121, width: 10, height: 10))
                context.fillColor = second
                context.fill(dot)
            }
        }
    }
}
