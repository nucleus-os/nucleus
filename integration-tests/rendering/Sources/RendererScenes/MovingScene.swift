import Foundation
package import Nucleus
#if os(macOS)
internal import AppKit
#endif

/// Pictures, text, charts and translucent panels that fill the display, one
/// part of which changes each frame. It shows what a renderer spends on one
/// kind of change. It takes the same steps in every run, one in each frame, and
/// a mark at its lower edge shows how many it took. After some it rests until
/// it is sent `SIGUSR1`, and at the end it rests for good, so that every run
/// can be seen at the same steps. It says when it rests, and when the steps to
/// be measured begin. All of it is dark, and changes little from one frame to
/// the next.
@MainActor
package final class MovingScene: View {
    package enum Part: String, Sendable {
        /// A small card with round corners moves over the rest.
        case card
        /// Everything moves, and nothing is painted again.
        case all
        /// The panels are opaque, like windows, and each casts a wide shadow.
        /// They grow and shrink, so that no shadow keeps its size.
        case shadows
        /// The panels blur what lies beneath them, one through another, and
        /// move by parts of a pixel. Nothing beneath them changes.
        case glass
        /// The panels blur as well, and nothing moves. A line of text on each
        /// says something else.
        case signs
        /// The card moves beneath the panels, which blur it and stand still.
        case beneath
        /// One label in eight says something else.
        case labels
        /// Each chart shows another curve.
        case charts
        /// Nothing but a table of 1,920 numbers, some of which change in every
        /// frame, some in every fourth or sixteenth, and most never.
        case table

        /// Whether the panels blur what lies beneath them.
        fileprivate var hasGlass: Bool { [.glass, .signs, .beneath].contains(self) }
    }

    /// Where it rests on the way, the last step before those to be measured, and
    /// the last of all. Before the second, the renderer makes what it then
    /// keeps. Nothing is in the same place at any two of them.
    private static let halt = 37
    private static let first = 97
    private static let last = 347
    /// The marks that fit side by side along the lower edge.
    private static let marks = 360.0

    private let part: Part
    private let content = View()
    private let pictures: [ImageView]
    private let captions: [Label]
    private let panels: [View]
    private let labels: [Label]
    /// One on each panel.
    private let signs: [Label]
    private let charts: [Chart]
    private let card = View()
    private let name = Label()
    private let mark = View()
    private let resumption = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
    private var movement: FrameRequest?
    private var step = 0
    private let timing = WindowTimingFixture()
    private var frames = 0
    private var loaded = 0
    /// How long the window has had its size, in frames.
    private var settled = 0
    private var size = Size.zero

    package init(part: Part) {
        self.part = part
        let files = RowImage.write(count: 8)
        let isTable = part == .table
        pictures = (0..<(isTable ? 0 : 32)).map { _ in ImageView() }
        captions = pictures.map { _ in Label() }
        charts = (0..<(isTable ? 0 : 4)).map { Chart($0) }
        panels = (0..<(isTable ? 0 : 3)).map { _ in
            part.hasGlass
                ? VisualEffectView(
                    material: .popover, blendingMode: .withinWindow, state: .active)
                : View()
        }
        labels = (0..<(isTable ? 1920 : 64)).map { _ in Label() }
        signs = (part == .signs ? panels : []).map { _ in Label() }
        super.init()
        backgroundColor = Color(0.09, 0.09, 0.10, 1)
        addSubview(content)
        for (index, picture) in pictures.enumerated() {
            picture.cornerRadius = 12
            picture.onLoadStateChange = { [weak self] state in
                if case .loaded = state { self?.loaded += 1 }
            }
            picture.source = .resource(files[index % files.count])
            captions[index].text = "Harbor \(index)"
            content.addSubview(picture)
            content.addSubview(captions[index])
        }
        for chart in charts { content.addSubview(chart) }
        for (index, label) in labels.enumerated() {
            label.text = isTable ? Self.number(of: index, at: 0) : Self.reading(of: index, at: 0)
            content.addSubview(label)
        }
        for (index, sign) in signs.enumerated() { sign.text = Self.reading(of: index, at: 0) }
        for label in captions + labels + signs + [name] {
            label.fontSize = 13
            label.textColor = Color(0.42, 0.43, 0.46, 1)
        }
        if part == .beneath { content.addSubview(card) }
        // They overlap, so that what is drawn alternates between plain color
        // and the pictures below.
        for (index, panel) in panels.enumerated() {
            if !part.hasGlass {
                panel.backgroundColor = Color(
                    0.12 + Float(index) * 0.02, 0.13, 0.15, part == .shadows ? 1 : 0.4)
            }
            panel.cornerRadius = 20
            if part == .shadows {
                panel.shadow = Shadow(offsetY: 18, blurRadius: 40, cornerRadius: 20, opacity: 0.5)
            }
            content.addSubview(panel)
        }
        for sign in signs { content.addSubview(sign) }
        card.backgroundColor = Color(0.16, 0.18, 0.21, 0.9)
        card.cornerRadius = 14
        name.text = "Filed with the spring collection"
        card.addSubview(name)
        if !isTable, part != .beneath { addSubview(card) }
        mark.backgroundColor = Color(0.42, 0.43, 0.46, 1)
        addSubview(mark)
        signal(SIGUSR1, SIG_IGN)
        resumption.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.move() }
        }
        resumption.resume()
        move()
    }

    private func move() {
        movement = movement ?? requestFrames { [weak self] _ in self?.frameDidArrive() }
    }

    private func rest() {
        report("rests")
        movement?.cancel()
        movement = nil
        #if os(macOS)
        if timing != nil, step == Self.halt {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                // Deliver only to this fixture. No global event injection.
                guard let window = NSApplication.shared.keyWindow else {
                    FileHandle.standardOutput.write(Data("no key window\n".utf8))
                    return
                }
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let point = NSPoint(x: 6, y: 30)
                    if let event = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                        clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
                    {
                        window.sendEvent(event)
                    }
                }
            }
        }
        #endif
    }

    package override func handleEvent(_ event: Event) -> EventHandling {
        guard let timing, step == Self.halt, event.type == .pointerDown else {
            return super.handleEvent(event)
        }
        timing.changed(1, at: event.timestampNanoseconds)
        mark.backgroundColor = Color(0.48, 0.43, 0.40, 1)
        return .handled
    }

    private static func reading(of label: Int, at step: Int) -> String {
        "Mark \(label) at \(label * 37 % 100 + step)"
    }

    private static func number(of label: Int, at step: Int) -> String {
        "\(label * 37 % 900 + 100).\((label + step) % 10)"
    }

    /// Every how many frames a number of the table changes; nil for one that
    /// stands still. Those that change together lie apart.
    private static func interval(of label: Int) -> Int? {
        switch label * 7 % 16 {
        case 0: 1
        case 1, 2: 4
        case 3...6: 16
        default: nil
        }
    }

    /// There and back, by `distance` a step, so that it turns every 60 steps.
    private func travel(_ distance: Double) -> Double {
        let phase = step % 120
        return Double(min(phase, 120 - phase)) * distance
    }

    package override func layout() {
        super.layout()
        let (width, height) = (bounds.size.width, bounds.size.height)
        placeMark()
        let drift = part == .all ? travel(1) : 0
        content.frame = Rect(x: drift, y: drift / 2, width: width, height: height)
        let (column, row) = (width / 8, height / 8)
        for (index, picture) in pictures.enumerated() {
            let (x, y) = (Double(index % 8) * column, Double(index / 8) * row)
            picture.frame = Rect(x: x + 12, y: y + 12, width: column - 24, height: row - 40)
            captions[index].frame = Rect(x: x + 12, y: y + row - 24, width: column - 24, height: 18)
        }
        for (index, chart) in charts.enumerated() {
            chart.frame = Rect(
                x: Double(index) * width / 4 + 12, y: 4 * row + 12, width: width / 4 - 24,
                height: 2 * row - 24)
        }
        for (index, label) in labels.enumerated() {
            label.frame =
                part == .table
                ? Rect(
                    x: Double(index % 32) * width / 32 + 8, y: Double(index / 32) * height / 60 + 2,
                    width: width / 32 - 12, height: 18)
                : Rect(
                    x: Double(index % 8) * column + 12,
                    y: 6 * row + Double(index / 8) * row / 4 + 4, width: column - 24, height: 18)
        }
        let growth = part == .shadows ? travel(1) : 0
        let shift = part == .glass ? travel(0.35) : 0
        for (index, panel) in panels.enumerated() {
            panel.frame = Rect(
                x: width * (0.1 + Double(index) * 0.2) + shift,
                y: height * (0.1 + Double(index) * 0.1) + shift / 2,
                width: width * 0.4 + growth, height: height * 0.4 + growth / 2)
        }
        // Each in the corner that no other panel covers.
        for (sign, panel) in zip(signs, panels) {
            sign.frame = Rect(
                x: panel.frame.origin.x + 24, y: panel.frame.origin.y + 24, width: column,
                height: 18)
        }
        let way = part == .card || part == .beneath ? travel(1.25) : 0
        card.frame = Rect(x: width * 0.3 + way, y: height * 0.3 + way / 3, width: 240, height: 150)
        name.frame = Rect(x: 14, y: 14, width: 212, height: 18)
    }

    private func placeMark() {
        let width = bounds.size.width / Self.marks
        mark.frame = Rect(
            x: Double(step) * width, y: bounds.size.height - 4, width: width, height: 4)
    }

    private func frameDidArrive() {
        guard step > 0 || isReady() else { return }
        step += 1
        timing?.moving(step, during: (Self.first + 1)...Self.last)
        placeMark()
        switch part {
        case .card, .all, .shadows, .glass, .beneath: setNeedsLayout()
        case .signs:
            for (index, sign) in signs.enumerated() {
                sign.text = Self.reading(of: index, at: step)
            }
        case .labels:
            for index in stride(from: step % 8, to: labels.count, by: 8) {
                labels[index].text = Self.reading(of: index, at: step)
            }
        case .charts: for chart in charts { chart.step = step }
        case .table:
            for (index, label) in labels.enumerated() {
                guard let interval = Self.interval(of: index),
                    (step + index).isMultiple(of: interval)
                else { continue }
                label.text = Self.number(of: index, at: step)
            }
        }
        if step == Self.first { report("moves") }
        if step == Self.halt || step == Self.last { rest() }
    }

    /// Whether the scene fills the display and has its pictures.
    private func isReady() -> Bool {
        frames += 1
        if frames == 30 { window?.toggleFullScreen() }
        settled = bounds.size == size ? settled + 1 : 0
        size = bounds.size
        return frames > 90 && settled > 60 && loaded >= pictures.count
    }

    private func report(_ event: String) {
        FileHandle.standardOutput.write(
            Data("scene \(event) \(step) \(DispatchTime.now().uptimeNanoseconds)\n".utf8))
    }

    /// A curve over a plate and two rules.
    private final class Chart: View {
        private let index: Int
        var step = 0 { didSet { setNeedsDisplay() } }

        init(_ index: Int) {
            self.index = index
            super.init()
        }

        override func draw(in context: GraphicsContext) {
            let (width, height) = (bounds.size.width, bounds.size.height)
            var plate = Path()
            plate.addRoundedRect(bounds, radius: 10)
            context.fill(plate, with: .color(Color(0.11, 0.12, 0.14, 1)))
            for part in [0.33, 0.66] {
                context.fill(
                    Rect(x: 12, y: (height * part).rounded(), width: width - 24, height: 1),
                    with: .color(Color(0.16, 0.17, 0.19, 1)))
            }
            var curve = Path()
            for point in 0...24 {
                let angle = Double(point) * 0.5 + Double(index) + Double(step) * 0.02
                let place = Point(
                    x: 12 + (width - 24) * Double(point) / 24,
                    y: height * (0.5 + 0.3 * sin(angle)))
                if point == 0 { curve.move(to: place) } else { curve.addLine(to: place) }
            }
            context.lineWidth = 2
            context.stroke(curve, with: .color(Color(0.30, 0.33, 0.36, 1)))
        }
    }
}
