// A window that exercises the AppKit host: text, a scrolling list, a button and
// a slider, an element animated through per-frame callbacks, and trackpad
// magnify/rotate logging. `App.main()` resolves the AppKit host on macOS.

import Foundation
import Nucleus

@main
struct NucleusMacSample: App {
    var body: some Scene {
        WindowGroup("Nucleus on macOS") {
            SampleRootView()
        }
    }
}

@MainActor
final class SampleRootView: View {
    private let title = Label("Nucleus on macOS")
    private let detail = Label(
        "Resize the window, scroll the list with the trackpad, and pinch or rotate anywhere.")
    private let clock = Label("")
    private let gestureLabel = Label("No gesture yet")
    private let button = Button(title: "Press me")
    private let slider = Slider()
    private let sliderLabel = Label("Speed 1.0×")
    private let scrollView = ScrollView()
    private let list = SampleListView(rows: 60)
    private let track = View()
    private let ball = View()
    private var presses = 0
    private var speed = 1.0
    private var phase = 0.0
    private var lastFrameNanoseconds: UInt64?
    private var magnification = 1.0
    private var rotation = 0.0

    override init() {
        super.init()
        title.font = .systemFont(ofSize: 24, weight: .bold)
        detail.numberOfLines = 0
        clock.font = Font(pointSize: 15, tabularDigits: true)

        button.onPress { [weak self] _ in
            guard let self else { return }
            presses += 1
            button.title = "Pressed \(presses)×"
        }
        slider.minimumValue = 0.25
        slider.maximumValue = 4
        slider.value = 1
        slider.onChange { [weak self] value in
            self?.speed = value
            self?.sliderLabel.text = "Speed \(fixed(value, 2))×"
        }

        scrollView.documentView = list
        scrollView.cornerRadius = 8
        track.cornerRadius = 12
        ball.cornerRadius = 12
        track.addSubview(ball)

        for child in [
            title, detail, clock, gestureLabel, button, slider, sliderLabel, track, scrollView,
        ] as [View] {
            addSubview(child)
        }

        requestFrames { [weak self] time in
            self?.advance(to: time)
        }
    }

    /// Move the ball along its track and show the frame clock. Each frame is
    /// timed from its predicted presentation, so motion stays smooth across
    /// refresh rates.
    private func advance(to time: FrameTime) {
        let now = time.predictedPresentationNanoseconds
        if let last = lastFrameNanoseconds, now > last {
            phase += Double(now - last) / 1_000_000_000 * speed
        }
        lastFrameNanoseconds = now
        let seconds = Double(now) / 1_000_000_000
        clock.text = "Frame time \(fixed(seconds, 3)) s"
        setNeedsLayout()
    }

    override func handleEvent(_ event: Event) -> EventHandling {
        switch event.type {
        case .magnify:
            magnification *= 1 + event.magnification
            gestureLabel.text =
                "Magnify \(event.scrollPhase) ×\(fixed(magnification, 3))"
                + " (delta \(fixed(event.magnification, 3)))"
            print("magnify phase=\(event.scrollPhase) delta=\(event.magnification)")
            return .handled
        case .rotate:
            rotation += event.rotation
            gestureLabel.text =
                "Rotate \(event.scrollPhase) \(fixed(rotation, 1))°"
                + " (delta \(fixed(event.rotation, 2))°)"
            print("rotate phase=\(event.scrollPhase) delta=\(event.rotation)")
            return .handled
        default:
            return super.handleEvent(event)
        }
    }

    override func layout() {
        // Colours come from the scene palette, which follows the system
        // appearance and accent colour; layout runs every animated frame.
        let palette = effectivePalette
        backgroundColor = palette.surface
        scrollView.backgroundColor = palette.surfaceVariant
        track.backgroundColor = palette.surfaceVariant
        ball.backgroundColor = palette.primary
        for label in [title, detail, clock, gestureLabel, sliderLabel] {
            label.textColor = palette.onSurface
        }

        let margin = 24.0
        let width = max(0, bounds.size.width - margin * 2)
        var y = margin
        func place(_ view: View, height: Double, width placedWidth: Double? = nil) {
            view.frame = Rect(x: margin, y: y, width: placedWidth ?? width, height: height)
            y += height + 12
        }
        place(title, height: 32)
        place(detail, height: 44)
        place(clock, height: 22)
        place(gestureLabel, height: 22)
        place(button, height: 32, width: 160)
        place(slider, height: 24, width: min(width, 320))
        place(sliderLabel, height: 22)
        place(track, height: 24)
        let travel = max(0, width - 24)
        let position = (sin(phase * .pi) + 1) / 2 * travel
        ball.frame = Rect(x: position, y: 0, width: 24, height: 24)
        place(scrollView, height: max(120, bounds.size.height - y - margin))
        list.frame = Rect(x: 0, y: 0, width: width, height: list.contentHeight)
    }
}

/// `value` with `digits` fraction digits.
private func fixed(_ value: Double, _ digits: Int) -> String {
    value.formatted(.number.precision(.fractionLength(digits)).grouping(.never))
}

/// Rows, enough of them to scroll.
@MainActor
final class SampleListView: View {
    private let rows: [Label]
    private let rowHeight = 32.0

    init(rows count: Int) {
        rows = (1...count).map { Label("Row \($0)") }
        super.init()
        for row in rows { addSubview(row) }
    }

    var contentHeight: Double { Double(rows.count) * rowHeight }

    override func layout() {
        for (index, row) in rows.enumerated() {
            row.frame = Rect(
                x: 12, y: Double(index) * rowHeight, width: max(0, bounds.size.width - 24),
                height: rowHeight)
        }
    }
}
