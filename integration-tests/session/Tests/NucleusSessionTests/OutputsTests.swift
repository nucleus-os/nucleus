import Foundation
import NucleusControlProtocol
import NucleusPresentation
import NucleusSessionTestSupport
import Testing

extension SessionTests {
    /// Two vkms connectors side by side at different refresh rates and
    /// scales: each output paces to its own refresh, a window takes the scale
    /// and the frame callbacks of the output it moves to, and a connector
    /// that goes away hands its windows to the one that stays.
    @MainActor
    @Suite(.kmsTier)
    struct OutputsTests {
        /// The first connector at its listed 60 Hz and scale 1; the second
        /// beside it at a generated 75 Hz and scale 2. The pointer moves one
        /// logical pixel per device unit.
        private static let configuration = """
            {"config_version": 1,
             "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}},
             "outputs": [
                {"name": "@CONNECTOR-1@", "position": {"x": 0, "y": 0}},
                {"name": "@CONNECTOR-2@", "position": {"x": 1024, "y": 0}, "scale": 2,
                 "mode": {"width": 1024, "height": 768, "refresh": 75, "custom": true}}
             ]}
            """

        /// kitty, redrawing all the time: its shell prints in the body color,
        /// so the window changes at every frame callback it is given and
        /// looks the same.
        private static let busyShell = ["sh", "-c", "while :; do printf .; sleep 0.002; done"]

        /// kitty drawing at every frame callback, without its own repaint
        /// and input delays.
        private static let everyFrame = ["repaint_delay=0", "input_delay=0", "sync_to_monitor=yes"]

        @Test func eachOutputRunsItsModeAndPacesToItsRefresh() async throws {
            try await TestSession.run(connectors: 2, configuration: Self.configuration) { session in
                let (slow, fast) = try Self.outputs(of: session)
                #expect(!slow.customMode)
                #expect(abs(Int(slow.mode.refreshMillihertz) - 60_000) <= 100)
                #expect(fast.customMode, "\(fast.name) runs \(fast.mode), not a custom mode")
                #expect(fast.mode.width == 1024 && fast.mode.height == 768)
                #expect(fast.mode.refreshMillihertz == 74_900)
                #expect(fast.modeError == nil, "\(fast.modeError ?? "")")
                #expect(fast.scale == 2 && fast.x == 1024)

                // A kitty on each output, redrawing.
                _ = try Kitty.launch(
                    in: session, title: "outputs-slow", command: Self.busyShell,
                    options: Self.everyFrame)
                _ = try await session.awaitWindow {
                    $0.title == "outputs-slow" && $0.output == slow.id && !$0.animating
                }
                _ = try Kitty.launch(
                    in: session, title: "outputs-fast", command: Self.busyShell,
                    options: Self.everyFrame)
                let right = try await session.awaitWindow {
                    $0.title == "outputs-fast" && !$0.animating
                }
                try await Self.drag(right, onto: fast, in: session)
                _ = try await session.awaitWindow {
                    $0.id == right.id && $0.output == fast.id && !$0.animating
                }

                let presented = try await Self.presentations(in: session, seconds: 1.5)
                for output in [slow, fast] {
                    let refresh = 1e12 / Double(output.mode.refreshMillihertz)
                    let times = presented[output.id] ?? []
                    Self.expectPacing(times, refreshNs: refresh, name: output.name)
                    // A window redrawing at every callback keeps its output
                    // presenting at nearly every refresh.
                    #expect(
                        Double(times.count) >= 1.5e9 / refresh * 0.8,
                        "\(output.name) presented \(times.count) frames in 1.5 s")
                }
            }
        }

        @Test func aWindowMovingBetweenOutputsTakesTheirScaleAndFrameCallbacks() async throws {
            try await TestSession.run(connectors: 2, configuration: Self.configuration) { session in
                let (slow, fast) = try Self.outputs(of: session)
                _ = try Kitty.launch(
                    in: session, title: "outputs-move", command: Self.busyShell,
                    options: Self.everyFrame)
                let window = try await session.awaitWindow {
                    $0.title == "outputs-move" && !$0.animating
                }
                #expect(window.output == slow.id)
                let onSlow = try await Self.awaitDrawn(window, at: 1, in: session)
                #expect(onSlow.preferredScale == 1)
                let before = try await Self.presentations(in: session, seconds: 1)
                // Callbacks at 60 Hz: the fast output, showing nothing new,
                // stays still.
                #expect((before[fast.id] ?? []).count <= 3)
                let slowTimes = before[slow.id] ?? []
                #expect(
                    slowTimes.count >= 45, "the slow output presented \(Self.summary(slowTimes))")

                try await Self.drag(window, onto: fast, in: session)
                let moved = try await session.awaitWindow {
                    $0.id == window.id && $0.output == fast.id && !$0.animating
                }
                #expect(
                    moved.frame.x >= Double(fast.x),
                    "the window rests at \(moved.frame), not inside \(fast.name)")
                #expect(moved.preferredScale == 2)
                _ = try await Self.awaitDrawn(window, at: 2, in: session)

                // Now its callbacks come at 75 Hz: more frames than the slow
                // output could pace it to, and the slow output stays still.
                let after = try await Self.presentations(in: session, seconds: 1)
                let fastTimes = after[fast.id] ?? []
                #expect(
                    fastTimes.count >= 66, "the fast output presented \(Self.summary(fastTimes))")
                Self.expectPacing(fastTimes, refreshNs: 1e12 / 74_900, name: fast.name)
                #expect((after[slow.id] ?? []).count <= 3)
            }
        }

        /// Beside a 1024×768 output at 1.5, 682⅔ points wide, the second
        /// output is placed at the whole point 683, as output management
        /// reports it, and a window dragged across the sub-point gap reaches
        /// it.
        @Test func anOutputBesideAFractionalOneSitsAtAWholePoint() async throws {
            let configuration = """
                {"config_version": 1,
                 "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}},
                 "outputs": [
                    {"name": "@CONNECTOR-1@", "position": {"x": 0, "y": 0}, "scale": 1.5},
                    {"name": "@CONNECTOR-2@"}
                 ]}
                """
            try await TestSession.run(connectors: 2, configuration: configuration) { session in
                let (first, second) = try Self.outputs(of: session)
                #expect(first.scale == 1.5)
                #expect(
                    second.x == 683 && second.y == 0,
                    "\(second.name) is at \(second.x), \(second.y)")
                _ = try Kitty.launch(in: session, title: "outputs-cross")
                let window = try await session.awaitWindow {
                    $0.title == "outputs-cross" && !$0.animating
                }
                #expect(window.output == first.id)
                try await Self.drag(window, onto: second, in: session, startScale: first.scale)
            }
        }

        @Test func aConnectorThatGoesAwayHandsItsWindowsToTheOther() async throws {
            try await TestSession.run(connectors: 2, configuration: Self.configuration) { session in
                let (slow, fast) = try Self.outputs(of: session)
                _ = try Kitty.launch(
                    in: session, title: "outputs-unplug", command: Self.busyShell,
                    options: Self.everyFrame)
                let window = try await session.awaitWindow {
                    $0.title == "outputs-unplug" && !$0.animating
                }
                try await Self.drag(window, onto: fast, in: session)
                _ = try await Self.awaitDrawn(window, at: 2, in: session)

                try await session.unplug(connector: Self.connectorIndex(of: fast, in: session))
                let rescued = try await session.awaitWindow(timeoutSeconds: 10) {
                    $0.id == window.id && $0.output == slow.id && !$0.animating
                        && $0.preferredScale == 1
                }
                #expect(try session.outputs().map(\.id) == [slow.id])
                let slowRect = (x: Double(slow.x), width: Double(slow.width))
                #expect(
                    rescued.frame.x >= slowRect.x
                        && rescued.frame.x + rescued.frame.width <= slowRect.x + slowRect.width,
                    "the window rests at \(rescued.frame), outside \(slow.name)")
                _ = try await Self.awaitDrawn(window, at: 1, in: session)

                // It presents there at the slow output's pace.
                let presented = try await Self.presentations(in: session, seconds: 1)
                let times = presented[slow.id] ?? []
                #expect(times.count >= 45, "\(slow.name) presented \(times.count) frames")
                Self.expectPacing(
                    times, refreshNs: 1e12 / Double(slow.mode.refreshMillihertz), name: slow.name)

                try await session.plug(connector: Self.connectorIndex(of: fast, in: session))
                let deadline = Date().addingTimeInterval(10)
                while try session.outputs().count < 2, Date() < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                let returned = try #require(try session.outputs().first { $0.name == fast.name })
                #expect(returned.customMode && returned.x == 1024 && returned.scale == 2)
            }
        }

        // MARK: Helpers

        /// The session's two outputs: its first connector, then its second.
        private static func outputs(
            of session: TestSession
        ) throws -> (slow: ControlOutput, fast: ControlOutput) {
            let outputs = try session.outputs()
            let names = session.connectorNames
            guard names.count == 2,
                let slow = outputs.first(where: { $0.name == names[0] }),
                let fast = outputs.first(where: { $0.name == names[1] })
            else {
                throw TestSessionFailure(
                    "the session's outputs are \(outputs.map(\.name)), not \(names)")
            }
            return (slow, fast)
        }

        /// The vkms connector index showing `output`.
        private static func connectorIndex(
            of output: ControlOutput, in session: TestSession
        ) throws -> Int {
            guard let index = session.connectorNames.firstIndex(of: output.name) else {
                throw TestSessionFailure("\(output.name) names no connector of the session's")
            }
            return index
        }

        /// Drag `window` by its titlebar to the right until it lies wholly on
        /// `output`, and wait for it to rest. The pointer moves by device
        /// units over the scale of the output it is on, `startScale` where
        /// the drag starts, so the drag watches the window rather than
        /// counting units.
        private static func drag(
            _ window: ControlWindow, onto output: ControlOutput, in session: TestSession,
            startScale: Double = 1
        ) async throws {
            let grab = (x: window.frame.x + window.frame.width / 2, y: window.frame.y + 14)
            session.pointer.move(dx: -10_000, dy: -10_000)
            session.pointer.move(
                dx: Int32((grab.x * startScale).rounded()),
                dy: Int32((grab.y * startScale).rounded()))
            try await Task.sleep(for: .milliseconds(30))
            session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
            let target = Double(output.x) + 40
            var arrived = false
            for step in 0..<400 {
                session.pointer.move(dx: 20, dy: 0)
                try await Task.sleep(for: .milliseconds(8))
                if step % 4 == 3,
                    let current = try session.windows().first(where: { $0.id == window.id }),
                    current.frame.x >= target
                {
                    arrived = true
                    break
                }
            }
            session.pointer.release(TestSeatInputDevice.Code.buttonLeft)
            guard arrived else {
                throw TestSessionFailure("dragging \(window.title) never reached \(output.name)")
            }
            _ = try await session.awaitWindow {
                $0.id == window.id && !$0.animating && $0.output == output.id
            }
        }

        /// Wait for `window`'s client to draw at `scale`.
        private static func awaitDrawn(
            _ window: ControlWindow, at scale: Double, in session: TestSession
        ) async throws -> ControlWindow {
            try await session.awaitWindow(timeoutSeconds: 10) {
                $0.id == window.id && $0.drawnScale.map { abs($0 - scale) < 0.01 } == true
            }
        }

        /// Each output's presentation times over the next `seconds`.
        private static func presentations(
            in session: TestSession, seconds: Double
        ) async throws -> [OutputID: [UInt64]] {
            let recorder = TestEventRecorder(session.client)
            try await recorder.awaitWatching()
            try await Task.sleep(for: .seconds(seconds))
            var times: [OutputID: [UInt64]] = [:]
            for event in recorder.stop() where event.kind == .framePresented {
                guard let output = event.output, let presentation = event.presentation else {
                    continue
                }
                times[output, default: []].append(presentation.presentationNanoseconds)
            }
            return times.mapValues { $0.sorted() }
        }

        /// How many frames `times` holds and where its longest pause is, for a
        /// failure to say whether frames were slow throughout or stopped once.
        private static func summary(_ times: [UInt64]) -> String {
            guard let first = times.first,
                let pause = zip(times, times.dropFirst()).max(by: { $0.1 - $0.0 < $1.1 - $1.0 })
            else { return "\(times.count) frames" }
            let length = Double(pause.1 - pause.0) / 1e6
            let start = Double(pause.0 - first) / 1e6
            return String(
                format: "%d frames, the longest pause %.1f ms, %.0f ms after the first",
                times.count, length, start)
        }

        /// Expect every interval between `times` to be a whole number of
        /// `refreshNs` periods: the output flipped only on its own vblanks.
        private static func expectPacing(_ times: [UInt64], refreshNs: Double, name: String) {
            for (earlier, later) in zip(times, times.dropFirst()) {
                let periods = Double(later - earlier) / refreshNs
                #expect(
                    periods >= 0.99 && abs(periods - periods.rounded()) < 0.05,
                    "\(name) flipped \(later - earlier) ns apart: \(periods) refreshes of \(refreshNs) ns"
                )
            }
        }
    }
}
