import NucleusUI

typealias StudioView = Pelagia

// Use the same unit circle as the drawing transforms. The trial's C++
// importer cannot deserialize the EmscriptenLibc sinf overlay.
private func sine(_ angle: Double) -> Double {
    AffineTransform.rotation(degrees: angle * 180 / .pi).b
}
private func cosine(_ angle: Double) -> Double {
    AffineTransform.rotation(degrees: angle * 180 / .pi).a
}

private func tint(_ rgb: UInt32, _ opacity: Float = 1) -> Color {
    Color(Float(rgb >> 16) / 255, Float(rgb >> 8 & 255) / 255, Float(rgb & 255) / 255, opacity)
}

private func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> Path {
    var path = Path()
    path.addEllipse(in: Rect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry))
    return path
}

// Cache spatial phases. Advancing the whole school needs only a few
// rotations per bell, independent of the number of vertices on a strand.
private struct Strand {
    let anchor: Double
    let length: Double
    let ribbon: Bool
    let waves: [Point]

    init(_ index: Int) {
        let n = Double(index)
        let a = sine(n * 13.47)
        anchor = a
        let extent = 170 + 105 * cosine(n * 4.7) + 46 * (1 - abs(a))
        length = extent
        ribbon = index % 4 == 0
        waves = (1...48).map { step in
            let angle = extent * (Double(step) / 48) * 0.033 + 0.45 * n
            return Point(x: 16 * sine(angle), y: 16 * cosine(angle))
        }
    }
}

private struct Bloom {
    let name: String
    let water, light, shadow: UInt32
    static let all = [
        Bloom(name: "Moon bloom", water: 0x095579, light: 0x66fff1, shadow: 0x956aff),
        Bloom(name: "Solar tide", water: 0x5c235c, light: 0xffdc83, shadow: 0xff497e),
        Bloom(name: "Polar drift", water: 0x213e73, light: 0xf8acff, shadow: 0x519bff),
    ]
}

@MainActor
private final class Dial: Control {
    var symbol = "Next" { didSet { accessibilityLabel = symbol; setNeedsDisplay() } }
    var activate: (() -> Void)?
    override init() {
        super.init()
        accessibilityRole = .button
        accessibilityLabel = symbol
    }
    isolated deinit {}
    override var drawsFocusRing: Bool { false }
    override func performPrimaryAction(event: Event) -> EventHandling {
        activate?()
        return .handled
    }
    override func draw(in c: GraphicsContext) {
        let disc = oval(26, 26, 24, 24)
        c.fill(disc, with: .color(tint(0xc8faff, isPressed ? 0.42 : isHovered ? 0.26 : 0.10)))
        c.lineWidth = 1
        c.stroke(disc, with: .color(tint(0xd5faff, isFocused ? 1 : 0.45)))
        var p = Path()
        switch symbol {
        case "Pause":
            for x in [22.0, 30.0] {
                p.addRoundedRect(Rect(x: x - 2, y: 18, width: 4, height: 16), radius: 1)
            }
        case "Play":
            p.move(to: Point(x: 21, y: 17))
            p.addLine(to: Point(x: 35, y: 26))
            p.addLine(to: Point(x: 21, y: 35))
            p.close()
        default:
            p.move(to: Point(x: 17, y: 26))
            p.addLine(to: Point(x: 35, y: 26))
            p.move(to: Point(x: 27, y: 18))
            p.addLine(to: Point(x: 35, y: 26))
            p.addLine(to: Point(x: 27, y: 34))
            c.lineWidth = 2
            c.stroke(p, with: .color(tint(0xffffff)))
            return
        }
        c.fill(p, with: .color(tint(0xffffff)))
    }
}

@MainActor
final class Pelagia: View {
    static let windowTitle = "Pelagia"
    private let title = Label("Pelagia")
    private let hint = Label("Drag anywhere to guide the jellyfish")
    private let chapter = Label()
    private let name = Label()
    private let next = Dial(), pause = Dial()
    private var bloomIndex = 0
    private var playing = true
    private var last: UInt64?
    private var time = 0.0
    private var anchor = Point(x: 0.54, y: 0.36)
    private var position = Point(x: 0.54, y: 0.36)
    private var bend = 0.0
    private let strands = (0..<27).map(Strand.init)
    private let speckles = (0..<165).map { i in
        let n = Double((i / 5) * 7 + i % 5)
        let v = 0.09 + 0.84 * abs(sine(n * 4.21))
        return (v, (v * (2 - v)).squareRoot(), 0.38 + 1.12 * v * v)
    }
    private var guided = false
    private var ripple: (origin: Point, start: Double)?
    var selection: Int32 { Int32(bloomIndex * 4 + (guided ? 2 : 0) + (playing ? 1 : 0)) }

    override init() {
        super.init()
        for label in [title, hint, chapter, name] {
            label.isHitTestingEnabled = false
            label.textColor = tint(0xf0fcff)
            addSubview(label)
        }
        title.font = .systemFont(ofSize: 26, weight: .bold)
        chapter.font = .systemFont(ofSize: 12, weight: .bold)
        hint.fontSize = 15
        hint.textColor = tint(0xbce6f1)
        addSubview(next)
        addSubview(pause)
        pause.activate = { [weak self] in
            guard let self else { return }
            playing.toggle()
            last = nil
            refresh()
        }
        next.activate = { [weak self] in
            guard let self else { return }
            bloomIndex = (bloomIndex + 1) % Bloom.all.count
            refresh()
        }
        refresh()
        requestFrames { [weak self] frame in self?.advance(frame.targetPresentationNanoseconds) }
    }
    isolated deinit {}

    private func refresh() {
        pause.symbol = playing ? "Pause" : "Play"
        chapter.text = "0\(bloomIndex+1)    /    03"
        chapter.textColor = tint(Bloom.all[bloomIndex].light)
        name.text = Bloom.all[bloomIndex].name
        setNeedsDisplay()
    }

    override func layout() {
        let w = bounds.size.width, h = bounds.size.height
        let small = w < 640
        let m = small ? 20.0 : 48.0
        title.frame = Rect(x: m + 42, y: m, width: 160, height: 34)
        hint.frame = Rect(x: m, y: m + 40, width: w - 2 * m, height: 24)
        chapter.frame = Rect(x: m, y: h - m - 76, width: 120, height: 22)
        name.font = .systemFont(ofSize: small ? 24 : 44, weight: .bold)
        name.frame = Rect(x: m, y: h - m - 54, width: w - 2 * m - 118, height: 54)
        next.frame = Rect(x: w - m - 52, y: h - m - 55, width: 52, height: 52)
        pause.frame = Rect(x: w - m - 114, y: h - m - 55, width: 52, height: 52)
        setNeedsDisplay()
    }

    override func handleEvent(_ event: Event) -> EventHandling {
        switch event.type {
        case .pointerDown, .pointerDragged:
            let w = bounds.size.width, h = bounds.size.height
            anchor = Point(
                x: min(0.88, max(0.12, event.location.x / w)),
                y: min(0.73, max(0.18, event.location.y / h)))
            if playing && event.type == .pointerDown {
                ripple = (Point(x: event.location.x / w, y: event.location.y / h), time)
            }
            guided = true
            if !playing {
                position = anchor
                bend = 0
                setNeedsDisplay()
            }
            return .handled
        case .pointerUp, .pointerCancelled: return .handled
        default: return super.handleEvent(event)
        }
    }

    private func advance(_ now: UInt64) {
        guard playing else { return }
        defer { last = now }
        guard let last, now > last else { return }
        let dt = min(0.05, Double(now - last) * 1e-9)
        time += dt
        let dx = anchor.x - position.x
        position.x += dx * dt * 7
        position.y += (anchor.y - position.y) * dt * 7
        bend += (min(1, max(-1, dx * 6)) - bend) * dt * 4
        setNeedsDisplay()
    }

    override func draw(in c: GraphicsContext) {
        let w = bounds.size.width, h = bounds.size.height
        let colors = Bloom.all[bloomIndex]
        let t = time
        c.fill(
            bounds,
            with: .radialGradient(
                center: Point(x: w * 0.43, y: -h * 0.08), radius: max(h * 1.1, w * 0.8),
                stops: [
                    .init(location: 0, color: tint(colors.water)),
                    .init(location: 0.55, color: tint(0x091938)),
                    .init(location: 1, color: tint(0x020819)),
                ]))
        var beams = Path()
        for i in 0..<14 {
            let u = Double(i)
            let x = w * (0.17 + 0.048 * u + 0.012 * sine(u * 7 + t * 0.13))
            beams.move(to: Point(x: x, y: 0))
            beams.addLine(to: Point(x: x + w * (0.018 + 0.015 * cosine(u * 4)), y: 0))
            beams.addLine(to: Point(x: x * 1.32 - w * 0.45, y: h * 0.82))
            beams.addLine(to: Point(x: x * 1.32 - w * 0.49, y: h * 0.82))
            beams.close()
        }
        c.fill(
            beams,
            with: .linearGradient(
                from: Point(x: 0, y: 0), to: Point(x: 0, y: h * 0.8),
                stops: [
                    .init(location: 0, color: tint(colors.light, 0.055)),
                    .init(location: 1, color: tint(colors.light, 0)),
                ]))
        for layer in 1...3 {
            var plankton = Path()
            let d = Double(layer)
            for i in 0..<85 {
                let n = Double(i + layer * 113)
                let x = w * (0.5 + 0.51 * sine(149.7 * n)) + 9 * cosine(t * 0.4 + n)
                let y =
                    h
                    * (1
                        - (0.5 + 0.5 * sine(n * 27.2) + t * d * 0.009).truncatingRemainder(
                            dividingBy: 1))
                let r = 0.45 * d + 0.27 * cosine(n + t)
                plankton.addEllipse(in: Rect(x: x, y: y, width: 2 * r, height: 2 * r))
            }
            c.fill(plankton, with: .color(tint(colors.light, Float(d) * 0.15)))
        }
        let scale = min(w * 0.295, h * 0.245)
        if let ripple, t - ripple.start < 2 {
            let age = (t - ripple.start) / 2
            let x = ripple.origin.x * w, y = ripple.origin.y * h
            var bubbles = Path()
            for i in 1...20 {
                let n = Double(i)
                let radius = 2 + 4 * abs(sine(n * 8))
                let spread = age * scale * (0.5 + 0.35 * cosine(n))
                let dx = spread * sine(n * 2.4) + age * 12 * cosine(9 * age + n)
                let dy = spread * cosine(n * 2.4) - age * age * scale * 1.4
                bubbles.addEllipse(
                    in: Rect(x: x + dx, y: y + dy, width: radius * 2, height: radius * 2))
            }
            c.lineWidth = 1.2
            c.stroke(bubbles, with: .color(tint(colors.light, Float(1 - age) * 0.8)))
        }
        func floatAt(_ x: Double, _ y: Double, _ size: Double, _ angle: Double, _ offset: Double) {
            let hero = offset == 0
            let phase = t + offset
            let r = scale * size
            c.withGraphicsState {
                c.translateBy(
                    x: w * x + sine(phase * 0.54) * r * 0.14,
                    y: h * y + cosine(phase * 0.85) * r * 0.09
                )
                c.concatenate(
                    .rotation(degrees: angle + 7 * sine(phase * 0.51) + (hero ? bend * 24 : 0)))
                c.concatenate(.scale(x: r / 100, y: r / 100))
                jelly(c, colors, phase, hero)
            }
        }
        floatAt(0.86, 0.21, 0.25, 24, 3)
        floatAt(0.13, 0.30, 0.19, -22, 5)
        floatAt(0.80, 0.60, 0.43, -19, 7)
        floatAt(0.22, 0.54, 0.54, 24, 10)
        floatAt(position.x, position.y, 1, 14, 0)
        let m = w < 640 ? 20.0 : 48.0
        for i in 0..<3 {
            let x = m + 5 + Double(i) * 10
            c.fill(oval(x, m + 17, 3, i == 1 ? 15 : 9), with: .color(tint(colors.light)))
        }
    }

    private func jelly(
        _ c: GraphicsContext, _ b: Bloom, _ phase: Double, _ hero: Bool
    ) {
        let t = phase * 1.65
        let pulse = sine(t)
        let r = 94 + 6 * pulse
        let h = 76 - 6 * pulse
        let white: UInt32 = 0xf7ffff
        let glow = hero ? b.light : b.shadow
        c.fill(
            oval(0, 0, 210, 210),
            with: .radialGradient(
                center: Point(x: 0, y: 0), radius: 210,
                stops: [
                    .init(location: 0, color: tint(glow, 0.41)),
                    .init(location: 0.55, color: tint(glow, 0.10)),
                    .init(location: 1, color: tint(glow, 0)),
                ]))
        let cosineTime = cosine(t)
        let offsets: [Point] = (1...48).map { step in
            let f = Double(step) / 48
            let drift = 47 * sine(t * 0.31 + f * 2) - (hero ? bend * 100 : 0)
            let sway = 10 * cosine(f * 8 - t * 0.72) * min(1, 5 * f)
            return Point(x: f * drift + sway, y: 6 * sine(f * 38 + t) * (1 - f))
        }
        for i in 0..<(hero ? 27 : 13) {
            let strand = strands[i]
            let a = strand.anchor
            let length = strand.length
            let ribbon = strand.ribbon
            var path = Path()
            path.move(to: Point(x: a * r * 0.83, y: 0))
            for j in 1...48 {
                let f = Double(j) / 48
                let offset = offsets[j - 1]
                let phase = strand.waves[j - 1]
                let wave = phase.x * cosineTime - phase.y * pulse
                let x = a * (r * 0.83 + f * 32) + offset.x + wave * min(1, 5 * f)
                path.addLine(to: Point(x: x + (ribbon ? offset.y : 0), y: length * f))
            }
            let color = i % 3 == 0 ? b.shadow : glow
            c.lineWidth = ribbon ? 3.5 : 0.82
            c.stroke(
                path,
                with: .linearGradient(
                    from: Point(x: 0, y: 0), to: Point(x: 0, y: length),
                    stops: [
                        .init(location: 0, color: tint(color, 0.86)),
                        .init(location: 0.45, color: tint(color, ribbon ? 0.34 : 0.69)),
                        .init(location: 1, color: tint(color, 0)),
                    ]))
        }
        let rim = oval(0, 0, r, 18)
        c.fill(rim, with: .color(tint(b.shadow, 0.44)))
        var hood = Path()
        hood.move(to: Point(x: -r, y: 0))
        hood.addCurve(
            to: Point(x: r, y: 0), control1: Point(x: -r, y: -h * 1.37),
            control2: Point(x: r, y: -h * 1.37))
        hood.addCurve(
            to: Point(x: -r, y: 0), control1: Point(x: r, y: 24), control2: Point(x: -r, y: 24))
        c.fill(
            hood,
            with: .linearGradient(
                from: Point(x: 0, y: -h), to: Point(x: 0, y: 19),
                stops: [
                    .init(location: 0, color: tint(white, 0.95)),
                    .init(location: 0.22, color: tint(glow, 0.77)),
                    .init(location: 0.72, color: tint(b.shadow, 0.43)),
                    .init(location: 1, color: tint(glow, 0.79)),
                ]))
        var ribs = Path(), spots = Path()
        for i in 0...32 {
            let a = (Double(i) - 16) * 0.095
            let x = r * sine(a)
            let y = 18 * cosine(a)
            ribs.move(to: Point(x: 0, y: -h))
            ribs.addCurve(
                to: Point(x: x, y: y), control1: Point(x: x * 0.64, y: -h * 0.97),
                control2: Point(x: x, y: -h * 0.44))
            for j in 0..<5 {
                let (v, horizontal, radius) = speckles[i * 5 + j]
                spots.addEllipse(
                    in: Rect(
                        x: x * horizontal, y: -h + v * (h + y), width: 2 * radius,
                        height: 2 * radius))
            }
        }
        c.lineWidth = 0.72
        c.stroke(ribs, with: .color(tint(white, 0.37)))
        c.fill(spots, with: .color(tint(white, 0.80)))
        c.lineWidth = 1.6
        c.stroke(hood, with: .color(tint(white, 0.89)))
        c.lineWidth = 1
        c.stroke(rim, with: .color(tint(glow, 0.92)))
    }
}
