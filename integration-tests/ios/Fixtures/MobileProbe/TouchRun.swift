#if !targetEnvironment(simulator)
import BitmeadowPresentation
import BitmeadowUI
import UIKit
import UIKitHost

/// A touch changes the entire background while a small marker animates.
/// Attribute only the first publication carrying that exact touch.
final class TouchRun: View {
    private static let workload = ProcessInfo.processInfo.environment["MOBILE_WORKLOAD"]
    static var selected: Bool { workload == "touch" || workload == "recovery" }
    private var confirmed = Size.zero

    private let marker = View()
    private var request: FrameRequest?
    private var tick = 0
    private var activation = 0
    private var touches = 0
    private var pending: UInt64?
    private var lastSize = Size.zero
    private var first = true
    private var history = WindowFrameHistory(capacity: 512)

    override init() {
        super.init()
        backgroundColor = Color(0.08, 0.26, 0.65, 1)
        marker.backgroundColor = Color(1, 1, 1, 1)
        addSubview(marker)
    }

    override func handleEvent(_ event: Event) -> EventHandling {
        if event.type == .touchDown {
            touches += 1
            pending = event.timestampNanoseconds
            backgroundColor =
                touches.isMultiple(of: 2)
                ? Color(0.08, 0.26, 0.65, 1) : Color(0.03, 0.48, 0.34, 1)
        }
        return .handled
    }

    func activate(_ connection: UIKitConnection) {
        connection.protectsSnapshot = false
        activation += 1
        confirmed = .zero
        first = true
        pending = nil
        let cycle = UInt64(activation)
        let windowID = connection.id
        WindowFrameProbe.capture = { [weak self] window, input in
            guard let self, window == windowID else { return nil }
            let touch = pending
            pending = nil
            let checking = Self.workload == "recovery" && confirmed != bounds.size
            guard checking || first || lastSize != bounds.size || touch != nil else { return nil }
            let size = bounds.size
            lastSize = size
            first = false
            let stamp = touch.flatMap { input.contains($0) ? $0 : nil } ?? 0
            let published = DispatchTime.now().uptimeNanoseconds
            return WindowFrameProbe { [weak self] id, event in
                Task { @MainActor in
                    guard let self else { return }
                    self.history.record(id, event, run: cycle, effects: [stamp])
                    guard let sample = self.history.samples[id], sample.end != nil,
                        let retirement = sample.retirement, sample.settled
                    else { return }
                    if Self.workload == "recovery" {
                        guard retirement.success else { self.finish("retirement") }
                        if self.activation == cycle, self.bounds.size == size,
                            (sample.shown?.time ?? 0) > published
                        {
                            self.confirmed = size
                        }
                    }
                    print(
                        "response cycle=\(cycle) size=\(size.width)x\(size.height) serial=\(id.serial) input=\(stamp) published=\(published) success=\(retirement.success) shown=\(sample.shown?.time ?? 0)"
                    )
                    unsafe fflush(stdout)
                }
            }
        }
        if request == nil {
            request = requestFrames { [weak self] _ in
                guard let self else { return }
                tick += 1
                let phase = Double(tick % 240) / 120
                marker.frame = Rect(
                    x: 20 + (bounds.width - 60) * abs(phase - 1),
                    y: 84, width: 20, height: 20)
            }
            if Self.workload == "recovery" {
                Task { await self.recover(connection) }
            }
        }
    }

    private func waitForFrame(landscape: Bool) async {
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(50))
            if confirmed == bounds.size, confirmed.width > 0,
                (confirmed.width > confirmed.height) == landscape
            {
                return
            }
        }
        finish("missing geometry or timed frame")
    }

    // UIKit owns rotation. Drive the connection lifecycle explicitly so
    // teardown also runs on the device without terminating the process.
    private func recover(_ connection: UIKitConnection) async {
        guard let scene = connection.windowScene else { finish("missing scene") }
        for landscape in [false, true, false] {
            scene.requestGeometryUpdate(
                .iOS(interfaceOrientations: landscape ? .landscapeRight : .portrait)
            ) {
                print("geometry error \($0)")
            }
            await waitForFrame(landscape: landscape)
            try? await Task.sleep(for: .milliseconds(500))
        }
        connection.transition(to: .inactive)
        connection.transition(to: .background)
        let stopped = tick
        try? await Task.sleep(for: .milliseconds(500))
        guard stopped == tick else { finish("background tick") }
        connection.transition(to: .inactive)
        connection.transition(to: .active)
        await waitForFrame(landscape: false)
        guard activation == 2, tick > stopped else { finish("resume") }
        connection.disconnect()
        connection.transition(to: .active)
        let last = tick
        try? await Task.sleep(for: .milliseconds(500))
        guard connection.scene.activationState == .disconnected, last == tick, activation == 2,
            history.lostEvents == 0
        else { finish("disconnect") }
        finish(nil)
    }

    private func finish(_ failure: String?) -> Never {
        print("MobileProbe recovery \(failure ?? "passed")")
        unsafe fflush(stdout)
        exit(failure == nil ? 0 : 1)
    }
}
#endif
