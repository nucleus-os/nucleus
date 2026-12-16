import NucleusUI

// Keep the original fault replay's input positions and shader geometry.
// The application chrome and responsive layout belong to the SDK consumer.
@MainActor
final class EffectsProbe: View {
    private let terrain: Terrain
    private let sliders = [Slider(), Slider(), Slider()]
    private let pause = Button(title: "II")
    private let reset = Button(title: "Reset")
    private let expand = Button(title: "F")
    private let previous = Button(title: "<")
    private let next = Button(title: ">")
    private let palettes = (0..<3).map { Button(title: String($0)) }
    private let glass = Toggle()
    private let lens = Lens()
    private var u = 0.29, v = 0.49
    private var last: UInt64?
    private(set) var playing = true
    var fullscreen: (() -> Void)?
    var selection: Int32 {
        Int32(terrain.sceneIndex * 4 + (playing ? 0 : 2) + (glass.isOn ? 1 : 0))
    }

    init(effect: String) {
        terrain = Terrain(effect)
        super.init()
        addSubview(terrain)
        addSubview(lens)
        for slider in sliders {
            addSubview(slider)
            slider.onChange { [weak self] _ in self?.refresh() }
        }
        for button in [pause, reset, expand, previous, next] + palettes { addSubview(button) }
        pause.onPress { [weak self] _ in self?.toggleMotion() }
        reset.onPress { [weak self] _ in self?.restore() }
        expand.onPress { [weak self] _ in self?.fullscreen?() }
        previous.onPress { [weak self] _ in self?.cycle(-1) }
        next.onPress { [weak self] _ in self?.cycle(1) }
        for (index, button) in palettes.enumerated() {
            button.onPress { [weak self] _ in self?.terrain.sceneIndex = index }
        }
        addSubview(glass)
        glass.onChange { [weak self] _ in self?.refresh() }
        lens.move = { [weak self] point in
            guard let self else { return }
            let rect = terrain.frame
            u = min(0.83, max(0.17, (point.x - rect.origin.x) / rect.size.width))
            v = min(0.68, max(0.25, (point.y - rect.origin.y) / rect.size.height))
            setNeedsLayout()
        }
        restore()
        requestFrames { [weak self] frame in self?.tick(frame.targetPresentationNanoseconds) }
    }
    isolated deinit {}

    private func tick(_ time: UInt64) {
        defer { last = time }
        guard playing, let last, time > last else { return }
        terrain.phase += Float(min(0.08, Double(time - last) / 1e9) * sliders[0].value * 2)
    }

    override func handleEvent(_ event: Event) -> EventHandling {
        guard event.type == .keyDown else { return super.handleEvent(event) }
        switch event.keyCode {
        case .leftArrow: cycle(-1)
        case .rightArrow: cycle(1)
        case .space: toggleMotion()
        case .letterG: glass.isOn.toggle()
        case .letterR: restore()
        case .letterF: fullscreen?()
        default: return super.handleEvent(event)
        }
        return .handled
    }

    private func restore() {
        u = 0.29
        v = 0.49
        playing = true
        last = nil
        terrain.phase = 0
        glass.isOn = true
        sliders[0].value = 0.5
        sliders[1].value = 0.6
        sliders[2].value = 0.35
        terrain.sceneIndex = 0
        refresh()
        setNeedsLayout()
    }

    private func cycle(_ offset: Int) { terrain.sceneIndex = (terrain.sceneIndex + offset + 3) % 3 }
    private func toggleMotion() {
        playing.toggle()
        last = nil
    }

    private func refresh() {
        lens.isHidden = !glass.isOn
        lens.backdrop.effect = .gaussianBlur(sigma: sliders[2].value * 22)
        sliders[2].isEnabled = glass.isOn
        sliders[2].isHitTestingEnabled = glass.isOn
        terrain.relief = Float(sliders[1].value)
    }

    override func layout() {
        let compact = bounds.size.width < 860
        let pad = compact ? 16.0 : 34.0
        let top = compact ? 74.0 : 94.0
        let width = bounds.size.width - 2 * pad - (compact ? 0 : 332)
        let height = compact ? min(490, width * 1.05) : bounds.size.height - 224
        terrain.frame = Rect(x: pad, y: top, width: width, height: height)
        let r = min(width, height) * 0.145
        lens.frame = Rect(
            x: pad + width * u - r, y: top + height * v - r, width: 2 * r, height: 2 * r)
        let left = compact ? 40.0 : bounds.size.width - 320
        let base = compact ? top + height + 268 : top + height - 218
        pause.frame = Rect(x: pad + 16, y: top + 16, width: 44, height: 44)
        expand.frame = Rect(x: bounds.size.width - pad - 37, y: top / 2 - 20, width: 40, height: 40)
        reset.frame = Rect(x: left + 190, y: base - (compact ? 235 : 360), width: 80, height: 36)
        for (index, button) in palettes.enumerated() {
            button.frame = Rect(
                x: left + Double(index) * 90 + (compact ? 30 : 0),
                y: compact ? top + height + 135 : top + 116, width: 84, height: 46)
        }
        previous.frame = Rect(x: pad + width - 118, y: top + height - 73, width: 42, height: 42)
        next.frame = Rect(x: pad + width - 68, y: top + height - 73, width: 42, height: 42)
        glass.frame = Rect(x: left, y: base + 88, width: 262, height: 42)
        for i in sliders.indices {
            sliders[i].frame = Rect(x: left, y: base + Double(i) * 69 - 1, width: 262, height: 32)
        }
    }
}
