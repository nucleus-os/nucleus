import ControlProtocol
import Foundation
import SessionTestSupport
import Testing

extension SessionTests {
    /// Each renderer draws the same scene of an application that fills the
    /// display. They show the same picture, on the way and at the end. On the
    /// machine's own display both also show every step, a trace says what each
    /// frame cost, and the processes reported here say which renderer drew it.
    @MainActor
    @Suite
    struct RendererComparisonTests {
        /// What changes in a frame, as the fixture names it.
        enum Part: String { case card, all, shadows, glass, signs, beneath, labels, charts, table }

        /// Each renderer goes first once and last once, so that whatever drifts
        /// meanwhile favors neither.
        private static let order = ["graphite", "native", "native", "graphite"]

        // Each is a test of its own, so that a filter can trace one.
        @Test func aCardMoves() async throws { try await compare(.card) }
        @Test func everythingMoves() async throws { try await compare(.all) }
        @Test func shadowsResize() async throws { try await compare(.shadows) }
        @Test func glassMoves() async throws { try await compare(.glass) }
        @Test func textChangesOverGlass() async throws { try await compare(.signs) }
        @Test func aCardMovesBeneathGlass() async throws { try await compare(.beneath) }
        @Test func labelsChange() async throws { try await compare(.labels) }
        @Test func chartsChange() async throws { try await compare(.charts) }
        @Test func aTableChanges() async throws { try await compare(.table) }

        private func compare(_ part: Part) async throws {
            try await TestSession.run { session in
                let application = URL(fileURLWithPath: CommandLine.arguments[0])
                    .deletingLastPathComponent().appendingPathComponent("LinuxHostFixtureApp").path
                /// What the first renderer showed at each step the scene rests at.
                var references: [Int: TestCapture] = [:]
                for renderer in Self.order {
                    let app = try session.launch(
                        application, arguments: ["--scene", part.rawValue],
                        environment: ["NUCLEUS_FIXTURE_RENDERER": renderer])
                    let window = try await session.awaitWindow {
                        $0.processId == app.processID && $0.fullscreen && !$0.animating
                    }
                    let output = try #require(window.output)
                    session.pointer.move(dx: 10_000, dy: 10_000)

                    /// What `output` shows at `event`, where the scene rests, is
                    /// that step, as the first renderer drew it.
                    @MainActor func compare(at event: SceneEvent) async throws {
                        try await session.awaitQuiet(output)
                        let shown = try session.capture(output, source: .composited)
                        #expect(
                            Self.isMarked(shown, step: event.step)
                                && !Self.isMarked(shown, step: event.step - 1),
                            "\(renderer) does not show step \(event.step) of \(part)")
                        guard let reference = references[event.step] else {
                            // Pictures and panels, or text alone, not an empty
                            // window.
                            let colors = Self.colors(of: shown)
                            #expect(colors > (part == .table ? 20 : 200), "\(colors) colors")
                            references[event.step] = shown
                            return
                        }
                        let difference = Self.difference(reference, shown, beyond: 3)
                        #expect(
                            difference.count == 0,
                            """
                            \(difference.count) pixels of \(part) at step \(event.step) from \
                            \(renderer) differ, by \(difference.largest) at most, first at \
                            \(difference.first): \
                            \(reference.keep(named: "\(part)-\(event.step)-graphite")), \
                            \(shown.keep(named: "\(part)-\(event.step)-\(renderer)"))
                            """)
                    }

                    let halt = try await Self.event("rests", of: app)
                    #expect(app.log.contains("native renderer") == (renderer == "native"))
                    try await compare(at: halt)
                    let recorder = TestEventRecorder(session.client)
                    try await recorder.awaitWatching()
                    try app.signal(SIGUSR1)
                    let moves = try await Self.event("moves", of: app)
                    let rests = try await Self.event("rests", after: halt.step, of: app)
                    try await compare(at: rests)

                    // Every step changes what is shown, so a renderer that
                    // skips some spends less than one that shows them all.
                    let steps = rests.step - moves.step
                    let shown = Set(
                        recorder.stop().compactMap { event -> UInt64? in
                            guard event.kind == .framePresented, event.output == output,
                                let presentation = event.presentation,
                                presentation.composition != nil,
                                presentation.presentationNanoseconds > moves.time
                            else { return nil }
                            return presentation.sequence
                        }
                    ).count
                    TestSession.report(
                        "Scene \(part) renderer=\(renderer) pid=\(app.processID) "
                            + "start=\(moves.time) end=\(rests.time) steps=\(steps) "
                            + "presented=\(shown)")
                    if TestSession.measures {
                        #expect(
                            shown * 100 >= steps * 98,
                            "\(renderer) showed \(shown) of \(steps) steps of \(part)")
                    }

                    try app.signal(SIGTERM)
                    let end = ContinuousClock.now + .seconds(10)
                    while app.isRunning, ContinuousClock.now < end {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    try #require(!app.isRunning, "\(app.report)")
                }
            }
        }

        /// Something the scene says it does, at which of its steps, and when.
        private struct SceneEvent {
            let step: Int
            let time: UInt64
        }

        /// The first event of that name past `step`.
        private static func event(
            _ name: String, after step: Int = 0, of app: TestClient
        ) async throws -> SceneEvent {
            let deadline = ContinuousClock.now + .seconds(30)
            while ContinuousClock.now < deadline, app.isRunning {
                for line in app.log.split(separator: "\n") where line.hasPrefix("scene \(name) ") {
                    let words = line.split(separator: " ")
                    guard words.count == 4, let reached = Int(words[2]), reached > step,
                        let time = UInt64(words[3])
                    else { continue }
                    return SceneEvent(step: reached, time: time)
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw TestSessionFailure("the scene says no \"\(name)\": \(app.report)")
        }

        /// Whether the mark at the scene's lower edge is at `step`, one of the
        /// 360 places it can be.
        private static func isMarked(_ capture: TestCapture, step: Int) -> Bool {
            capture.color(
                x: (2 * step + 1) * capture.width / 720, y: capture.height - 2
            ).isNear(TestColor(red: 107, green: 110, blue: 117), tolerance: 4)
        }

        private static func colors(of capture: TestCapture) -> Int {
            Set(
                stride(from: 0, to: capture.height, by: 3).flatMap { y in
                    stride(from: 0, to: capture.width, by: 3).map { x in
                        capture.color(x: x, y: y).description
                    }
                }
            ).count
        }

        /// How many pixels of two captures differ by more than `tolerance`, by
        /// how much at most, and where the first is.
        private static func difference(
            _ one: TestCapture, _ other: TestCapture, beyond tolerance: Int
        ) -> (count: Int, largest: Int, first: String) {
            guard (one.width, one.height) == (other.width, other.height) else {
                return (one.width * one.height, 255, "sizes")
            }
            var (count, largest, first) = (0, 0, "")
            for y in 0..<one.height {
                for x in 0..<one.width {
                    let (a, b) = (one.color(x: x, y: y), other.color(x: x, y: y))
                    guard !a.isNear(b, tolerance: tolerance) else { continue }
                    if count == 0 { first = "(\(x), \(y)) \(a) and \(b)" }
                    count += 1
                    for (left, right) in [(a.red, b.red), (a.green, b.green), (a.blue, b.blue)] {
                        largest = max(largest, abs(Int(left) - Int(right)))
                    }
                }
            }
            return (count, largest, first)
        }
    }
}
