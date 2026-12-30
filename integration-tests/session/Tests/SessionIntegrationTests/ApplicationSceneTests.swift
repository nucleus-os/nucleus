import ControlProtocol
import Foundation
import SessionTestSupport
import Testing

extension SessionTests {
    /// An application that fills the display shows a scene, changes one part of
    /// it at every frame, and shows the right step on the way and at the end.
    /// On the machine's own display it also shows every step, and a trace says
    /// what each frame between the times reported here cost.
    @MainActor
    @Suite
    struct ApplicationSceneTests {
        /// What changes in a frame, as the fixture names it.
        enum Part: String { case card, all, shadows, glass, signs, beneath, labels, charts, table }

        // Each is a test of its own, so that a filter can trace one.
        @Test func aCardMoves() async throws { try await show(.card) }
        @Test func everythingMoves() async throws { try await show(.all) }
        @Test func shadowsResize() async throws { try await show(.shadows) }
        @Test func glassMoves() async throws { try await show(.glass) }
        @Test func textChangesOverGlass() async throws { try await show(.signs) }
        @Test func aCardMovesBeneathGlass() async throws { try await show(.beneath) }
        @Test func labelsChange() async throws { try await show(.labels) }
        @Test func chartsChange() async throws { try await show(.charts) }
        @Test func aTableChanges() async throws { try await show(.table) }

        @Test(.seatTier)
        func windowFrameTiming() async throws { try await show(.card, timing: true) }

        @Test(.seatTier)
        func mutationToPresentation() async throws {
            try await measure([
                "mutation-small", "mutation-large", "mutation-rows", "mutation-plain",
                "mutation-motion",
            ])
        }

        @Test(.seatTier)
        func scrollAfterIdle() async throws {
            try await measure(["mutation-scroll"])
        }

        private func measure(_ variants: [String]) async throws {
            let outputs = SeatTests.connectedConnectors().map {
                #"{"name":"\#($0)","adaptive_sync":false}"#
            }
            let fixed = #"{"outputs":[\#(outputs.joined(separator: ","))]}"#
            try await TestSession.run(configuration: fixed) { session in
                for variant in variants {
                    try await mutations(variant, in: session, structural: false)
                }
            }
        }

        @Test(.kmsTier)
        func mutationStaysOnOneOutput() async throws {
            try await TestSession.run(connectors: 2) { session in
                try await mutations("mutation-small", in: session, structural: true)
            }
        }

        private func mutations(_ variant: String, in session: TestSession, structural: Bool)
            async throws
        {
            let executable = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent().appendingPathComponent("LinuxHostFixtureApp").path
            let app = try session.launch(
                executable, arguments: ["--scene", variant] + (structural ? ["--structural"] : []))
            @MainActor func wait(_ prefix: String) async throws {
                let end = ContinuousClock.now + .seconds(90)
                while app.isRunning && !app.log.contains(prefix) && ContinuousClock.now < end {
                    try await Task.sleep(for: .milliseconds(25))
                }
                try #require(app.log.contains(prefix), "\(app.report)")
            }
            try await wait("list ready")
            let window = try await session.awaitWindow {
                $0.processId == app.processID && $0.fullscreen && !$0.animating
            }
            let output = try #require(window.output)
            for display in try session.frames() { try await session.awaitQuiet(display.output) }
            if variant == "mutation-scroll" { try await Task.sleep(for: .seconds(2)) }
            let before = try session.frames()
            try #require(before.contains { $0.output == output })
            if structural { try #require(before.count == 2) }
            try app.signal(SIGUSR1)
            try await wait("valid=")
            for line in app.log.split(separator: "\n")
            where line.hasPrefix("edit ") || line.hasPrefix("mutation ")
                || line.hasPrefix("observation ")
            {
                TestSession.report(String(line))
            }
            #expect(app.log.contains("valid=true"))
            let after = try session.frames()
            for start in before {
                let end = try #require(after.first { $0.output == start.output })
                let wakes = end.repaintWakes - start.repaintWakes
                let shown = end.presentedFrames - start.presentedFrames
                let unchanged = end.unchangedFrames - start.unchangedFrames
                let report =
                    "\(variant) output=\(end.name) repaintWakes=\(wakes) presented=\(shown)"
                    + " unchanged=\(unchanged)"
                if structural { print(report) }
                TestSession.report(
                    "\(report) missedDeadlines=\(end.missedDeadlines - start.missedDeadlines)")
                if start.output == output {
                    #expect(wakes > 0 && shown > 0, "\(report)")
                } else {
                    #expect(wakes == 0 && shown == 0 && unchanged == 0, "\(report)")
                }
            }
            try app.signal(SIGTERM)
            let end = ContinuousClock.now + .seconds(10)
            while app.isRunning, ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(!app.isRunning, "\(app.report)")
        }

        private func show(_ part: Part, timing: Bool = false) async throws {
            let outputs = SeatTests.connectedConnectors().map {
                #"{"name":"\#($0)","adaptive_sync":false}"#
            }
            let fixed = #"{"outputs":[\#(outputs.joined(separator: ","))]}"#
            let report = timing || (part == .table && TestSession.measures)
            try await TestSession.run(configuration: report ? fixed : nil) { session in
                let application = URL(fileURLWithPath: CommandLine.arguments[0])
                    .deletingLastPathComponent().appendingPathComponent("LinuxHostFixtureApp").path
                let arguments = ["--scene", part.rawValue] + (report ? ["--frame-timing"] : [])
                let app = try session.launch(application, arguments: arguments)
                let window = try await session.awaitWindow {
                    $0.processId == app.processID && $0.fullscreen && !$0.animating
                }
                let output = try #require(window.output)
                session.pointer.move(dx: 10_000, dy: 10_000)

                /// `output` shows the step of `event`, where the scene rests.
                @MainActor func check(at event: SceneEvent) async throws {
                    try await session.awaitQuiet(output)
                    let shown = try session.capture(output, source: .composited)
                    #expect(
                        Self.isMarked(shown, step: event.step)
                            && !Self.isMarked(shown, step: event.step - 1),
                        "step \(event.step) is not shown")
                    // Pictures and panels, or text alone, not an empty window.
                    let colors = Self.colors(of: shown)
                    #expect(colors > (part == .table ? 20 : 200), "\(colors) colors")
                }

                let halt = try await Self.event("rests", of: app)
                try await check(at: halt)
                let recorder = TestEventRecorder(session.client)
                try await recorder.awaitWatching()
                try app.signal(SIGUSR1)
                let moves = try await Self.event("moves", of: app)
                let rests = try await Self.event("rests", after: halt.step, of: app)
                try await check(at: rests)

                // Every step changes what is shown, so a renderer that skips
                // some spends less than one that shows them all.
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
                    "Scene \(part) pid=\(app.processID) start=\(moves.time) end=\(rests.time) "
                        + "steps=\(steps) presented=\(shown)")
                if TestSession.measures {
                    #expect(shown * 100 >= steps * 98, "\(shown) of \(steps) steps were shown")
                }

                if report {
                    let deadline = ContinuousClock.now + .seconds(3)
                    while !app.log.contains("budget="), ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    let line = try #require(
                        app.log.split(separator: "\n").first { $0.hasPrefix("timing ") },
                        "\(app.report)")
                    TestSession.report(String(line))
                    let fields = SeatTests.fields(of: String(line))
                    #expect(fields["steps"] == "250")
                    if !timing {
                        #expect(fields["work"] == "250")
                        #expect(fields["rebuilt"] == "0")
                    } else if try SeatTests.completionOnly(session, output) {
                        // The client has no refresh evidence. Compare callback-to-submit
                        // work against the configured fixed mode independently.
                        let display = try #require(
                            try session.frames().first { $0.output == output })
                        try #require(!display.variableRefresh && display.refreshNanoseconds > 0)
                        for key in ["frames", "timed", "retired", "receipts"] {
                            #expect(fields[key] == "250")
                        }
                        #expect(fields["shown"] == "0" && fields["lost"] == "0")
                        #expect(fields["source"] == "receipt" && fields["budget"] == "unknown")
                        #expect(fields["missed"] == "unknown" && fields["unknown_gaps"] == "249")
                        let p99 = try #require(fields["p99_ns"].flatMap { UInt64($0) })
                        #expect(p99 <= display.refreshNanoseconds)
                        TestSession.report("Work budget period_ns=\(display.refreshNanoseconds)")
                    } else {
                        #expect(fields["budget"] == "pass")
                    }
                }
                try app.signal(SIGTERM)
                let end = ContinuousClock.now + .seconds(10)
                while app.isRunning, ContinuousClock.now < end {
                    try await Task.sleep(for: .milliseconds(20))
                }
                try #require(!app.isRunning, "\(app.report)")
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
    }
}
