import Foundation
import Bitmeadow

/// A click springs a block across the window, and 50 ms later the application
/// stops for half a second. The block is muted and nearly as bright as what
/// it crosses, so nothing flashes on a display someone watches.
@MainActor
final class SpringView: View {
    private let block = View()
    private var isRight = false

    override init() {
        super.init()
        backgroundColor = Color(0.20, 0.21, 0.24, 1)
        block.backgroundColor = Color(0.28, 0.29, 0.32, 1)
        addSubview(block)
    }

    override func layout() {
        super.layout()
        guard block.frame.size.width == 0 else { return }
        block.frame = Rect(x: 20, y: bounds.size.height / 2 - 60, width: 120, height: 120)
    }

    override func handleEvent(_ event: Event) -> EventHandling {
        guard event.type == .pointerDown else { return super.handleEvent(event) }
        let from = isRight ? 420.0 : 80.0
        isRight.toggle()
        block.animate(
            .positionX, from: from, to: 500 - from,
            timing: .spring(duration: 1.5, SpringCurve(stiffness: 40, damping: 9)))
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            Self.stall()
        }
        return .handled
    }

    private static func stall() {
        report("stalled")
        Thread.sleep(forTimeInterval: 0.5)
        report("resumed")
    }

    private static func report(_ event: String) {
        let now = DispatchTime.now().uptimeNanoseconds
        FileHandle.standardOutput.write(Data("\(event) \(now)\n".utf8))
    }
}
