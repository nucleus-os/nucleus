import Bitmeadow

@main
struct WorkerApplication: App {
    var body: some Scene {
        WindowGroup("Worker check") { panel() }
    }

    private func panel() -> View {
        if inputTime != nil { return MotionPanel() }
        return InteractionPanel()
    }
}

// The harness stamps the next DOM press in the document's clock domain.
@MainActor private var inputTime: UInt64?
@MainActor private var destination = 0
@MainActor private var completions: Int32 = 0

@MainActor @c(motionCompletions)
func motionCompletions() -> Int32 { completions }

@MainActor @c(motionInput)
func motionInput(_ milliseconds: Double, _ x: Int32) {
    inputTime = UInt64(milliseconds * 1_000_000)
    destination = Int(x)
}

@MainActor
private final class Stripes: View {
    override func draw(in context: GraphicsContext) {
        // A quiet ramp. A narrow readback can distinguish adjacent bands.
        for row in 0..<512 {
            let step = Float(abs(row % 48 - 24)) / 160
            context.fillColor = Color(0.25 + step, 0.48 - step * 0.35, 0.54, 1)
            context.fill(Rect(y: Double(row * 8), width: 324, height: 8))
        }
    }
}

@MainActor
private final class MotionPanel: View {
    let card = View()
    let scroll = ScrollView()
    var spring: AnimationHandle?

    override init() {
        super.init()
        backgroundColor = Color(0.24, 0.39, 0.47, 1)
        card.backgroundColor = Color(0.59, 0.35, 0.28, 1)
        card.frame = Rect(x: 16, y: 14, width: 40, height: 36)
        scroll.frame = Rect(x: 18, y: 62, width: 324, height: 50)
        scroll.indicators = []
        let document = Stripes()
        document.frame = Rect(width: 324, height: 4096)
        scroll.documentView = document
        let button = Button(title: "Move")
        button.frame = Rect(x: 18, y: 118, width: 100, height: 32)
        button.onPress { [weak self] _ in self?.move() }
        addSubview(card)
        addSubview(scroll)
        addSubview(button)
    }

    private func move() {
        spring?.cancel()
        scroll.setContentOffset(.zero, animated: false)
        if destination != 0 {
            card.frame = Rect(x: Double(destination), y: 14, width: 40, height: 36)
            return
        }
        spring = card.animate(
            .positionX, from: 16, to: 280,
            timing: .spring(duration: 1.6, .init(stiffness: 42, damping: 12))
        ) { if $0 == .completed { completions += 1 } }
        // Use the same release sequence as the native ScrollMotionTests.
        guard let end = inputTime else { return }
        for step in 1...4 as ClosedRange<UInt64> {
            _ = scroll.handleEvent(
                Event(
                    type: .scrollWheel, timestampNanoseconds: end - 33_000_000 + step * 8_000_000,
                    scrollDeltaY: 30, scrollSource: .finger,
                    scrollPhase: step == 1 ? .began : .changed))
        }
        _ = scroll.handleEvent(
            Event(type: .scrollWheel, timestampNanoseconds: end, scrollPhase: .ended))
    }
}
