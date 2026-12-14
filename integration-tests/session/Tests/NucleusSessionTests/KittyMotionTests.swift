import Foundation
import NucleusConfig
import NucleusControlProtocol
import NucleusPresentation
import NucleusSessionTestSupport
import Testing

extension SessionTests {
    /// Window motion with kitty in the shipped session on the test seat's vkms
    /// display: through tiles that move it at its size and tiles that resize it,
    /// its output presents at every refresh but at most one a motion, compiles
    /// no pipeline, and kitty's
    /// content travels with its frame, its tab bar on the content's bottom edge,
    /// instead of jumping to where the motion ends.
    @MainActor
    @Suite
    struct KittyMotionTests {
        private static let title = "kitty-motion"

        /// From where kitty opens: a resize, a move at its size, two resizes
        /// that also move it, a move at its size, and a return.
        private static let tiles: [TileDirection] = [.left, .right, .top, .left, .bottom, .top]

        /// Both tiers: on the machine's own seat it paces to the display's
        /// real refresh. It reads frame reports only, so measuring it costs
        /// the compositor nothing.
        @Test func theOutputPresentsAtEveryRefreshThroughMovesAndResizes() async throws {
            try await TestSession.run { session in
                var window = try await Self.openKitty(in: session)
                let output = try #require(window.output)
                for direction in Self.tiles {
                    window = try await tile(session, window: window, output: output, to: direction)
                    {}
                }
            }
        }

        /// Both tiers: blurring what is behind a translucent kitty costs no
        /// frames as it tiles, at the machine's own resolution and refresh
        /// on the seat tier.
        @Test func aBlurredKittyPresentsAtEveryRefreshThroughMovesAndResizes() async throws {
            try await TestSession.run { session in
                var window = try await Self.openKitty(
                    in: session, options: ["background_opacity=0.5", "background_blur=1"])
                let output = try #require(window.output)
                for direction in Self.tiles {
                    window = try await tile(session, window: window, output: output, to: direction)
                    {}
                }
            }
        }

        /// Seat tier: a tile by key chord after the session sat idle long
        /// enough for the GPU to fall to its idle clocks presents at every
        /// refresh, as the compositor's performance lease raises them from
        /// the chord's first key, held a moment before the arrow as a hand
        /// holds it, at the display's own resolution and refresh.
        @Test(.seatTier) func aKeyChordTileAfterIdlePresentsAtEveryRefresh() async throws {
            try await TestSession.run { session in
                var window = try await Self.openKitty(in: session)
                let output = try #require(window.output)
                for direction in [TileDirection.left, .right] {
                    // Longer than the lease's hold and the driver's decay.
                    try await Task.sleep(for: .seconds(10))
                    window = try await tile(
                        session, window: window, output: output, to: direction,
                        trigger: {
                            session.keyboard.press(Key.leftControl)
                            session.keyboard.press(Key.leftAlt)
                            try await Task.sleep(for: .milliseconds(150))
                            session.keyboard.strike(direction == .left ? Key.left : Key.right)
                            session.keyboard.release(Key.leftAlt)
                            session.keyboard.release(Key.leftControl)
                        }
                    ) {}
                }
            }
        }

        /// Linux evdev key codes of the tile chords.
        private enum Key {
            static let leftControl: UInt16 = 29
            static let leftAlt: UInt16 = 56
            static let left: UInt16 = 105
            static let right: UInt16 = 106
        }

        /// Both tiers: a recording of the output holds every frame it shows
        /// while kitty tiles, and costs the output no refresh: at 4K and
        /// 120 Hz on the seat tier.
        @Test func aRecordingHoldsEveryFrameKittyTilesThrough() async throws {
            try await TestSession.run { session in
                var window = try await Self.openKitty(in: session)
                let output = try #require(window.output)
                let recorder = TestRecorder(session.client, output: output)
                try await recorder.awaitRecording()
                for direction in Self.tiles {
                    window = try await tile(session, window: window, output: output, to: direction)
                    {}
                }
                let frames = try recorder.stop()
                #expect(frames.count >= Self.tiles.count * 2, "\(frames.count) frames recorded")
                let numbers = frames.map(\.frame)
                let lost = zip(numbers.dropFirst(), numbers).filter { $0 != $1 + 1 }
                #expect(
                    lost.isEmpty,
                    "the recording lost frames between \(lost.map { "\($0.1)→\($0.0)" })")
                let sequences = frames.compactMap(\.presentation?.sequence)
                #expect(
                    sequences.count == frames.count,
                    "\(frames.count - sequences.count) recorded frames have no presentation")
                #expect(
                    zip(sequences.dropFirst(), sequences).allSatisfy { $0 > $1 },
                    "recorded presentations run backwards: \(sequences)")
                // The recording holds what the output showed: kitty at rest,
                // where its window is.
                let last = try #require(frames.last).capture
                let shown = try #require(try session.outputs().first { $0.id == output })
                let scale = Double(last.width) / Double(shown.width)
                let rested = try contentRect(last, label: "the recording's last frame")
                let expected = (window.frame.x - Double(shown.x)) * scale
                #expect(
                    abs(Double(rested.minX) - expected) <= 3,
                    "kitty shows at \(rested) in the recording, its frame is \(window.frame)")
            }
        }

        /// Both tiers: every frame of every tile, recorded and judged. A
        /// failing tile keeps its recording under the temporary directory's
        /// `nucleus-session-recordings`.
        @Test func kittyTravelsWithItsFrameThroughMovesAndResizes() async throws {
            try await TestSession.run { session in
                var window = try await Self.openKitty(in: session)
                let output = try #require(window.output)
                for direction in Self.tiles {
                    let label = "tile \(direction.rawValue)"
                    let recorder = TestRecorder(session.client, output: output)
                    try await recorder.awaitRecording()
                    // The recording's first frame shows kitty before the tile.
                    try await recorder.awaitFrame { _ in true }
                    var motion: (started: UInt64, settled: UInt64, events: [ControlEvent])?
                    // This test judges what each frame shows. Its recordings
                    // start with each tile, after the judging of the last
                    // let the GPU clock down, so their copies land on a cold
                    // GPU: the recording gate and the pacing tests, which
                    // tile back to back, judge pacing.
                    window = try await tile(
                        session, window: window, output: output, to: direction,
                        judgesPacing: false, onMotion: { motion = ($0, $1, $2) }
                    ) {}
                    let (startedAt, settledAt, events) = try #require(motion)
                    try await recorder.awaitFrame {
                        ($0.presentation?.presentationNanoseconds ?? 0) >= settledAt
                    }
                    let frames = try recorder.stop()
                    try await judge(
                        frames, from: startedAt, to: settledAt, events: events, label: label)
                }
            }
        }

        /// Judge the frames of one motion, presented from `startedAt` to
        /// `settledAt`, against the content before and after it; keep the
        /// recording when they fail.
        private func judge(
            _ recorded: [TestRecordedFrame], from startedAt: UInt64, to settledAt: UInt64,
            events: [ControlEvent], label: String
        ) async throws {
            let first = try #require(recorded.first, "\(label): nothing recorded")
            let start = try contentRect(first.capture, label: "\(label) start")
            let during = recorded.enumerated().filter {
                guard let presented = $0.element.presentation?.presentationNanoseconds else {
                    return false
                }
                return presented >= startedAt && presented <= settledAt
            }
            let last = try #require(during.last, "\(label): no frame during the motion")
            let end = try contentRect(last.element.capture, label: "\(label) end")
            let frames = try during.map {
                MotionJudge.Frame(
                    number: $0.element.frame,
                    content: try contentRectIfShown(
                        $0.element.capture, label: "\(label) frame \($0.offset)"))
            }
            let judge = MotionJudge(start: start, end: end)
            var problems = judge.judge(frames)
            let between = frames.compactMap(judge.progress).filter { $0 > 0.1 && $0 < 0.9 }
            if start.differs(from: end, by: 4) && between.isEmpty {
                problems.append(
                    MotionJudge.Problem(
                        index: 0,
                        message:
                            "no frame of \(frames.count) showed kitty between \(start) and \(end)"
                    ))
            }
            guard !problems.isEmpty else { return }
            let offset = during.first?.offset ?? 0
            var notes: [Int: String] = [:]
            for problem in problems {
                notes[offset + problem.index, default: ""] += problem.message + "; "
            }
            let kept = await TestRecordingArchive.keep(
                recorded, events: events, named: label, notes: notes)
            Issue.record(
                "\(label): \(problems.count) problems over \(frames.count) frames, recording kept at \(kept): \(problems.prefix(6).map(\.description).joined(separator: "; "))"
            )
        }

        @Test(.kmsTier) func minimizeAndRestorePresentAtEveryRefresh() async throws {
            try await TestSession.run { session in
                let window = try await Self.openKitty(in: session)
                let output = try #require(window.output)
                let shown = try contentRect(
                    try session.capture(output, source: .composited), label: "before minimize")

                try await session.expectPacing(output: output, label: "minimize") {
                    try session.perform(.minimizeWindow)
                }
                let minimized = try await session.awaitWindow { $0.id == window.id }
                #expect(minimized.minimized && !minimized.focused)
                let hidden = try contentRectIfShown(
                    try session.capture(output, source: .composited), label: "minimized")
                #expect(hidden == nil, "kitty still shows at \(hidden.map { "\($0)" } ?? "")")

                try await session.expectPacing(output: output, label: "restore") {
                    guard case .completed = try session.client.send(.activateWindow(window.id))
                    else { throw TestSessionFailure("activating kitty was refused") }
                }
                let restored = try await session.awaitWindow { $0.id == window.id }
                #expect(!restored.minimized && restored.focused)
                let back = try contentRect(
                    try session.capture(output, source: .composited), label: "restored")
                #expect(
                    !back.differs(from: shown, by: 1), "kitty came back at \(back), not \(shown)")
            }
        }

        @Test(.kmsTier) func closingFadesAtEveryRefresh() async throws {
            try await TestSession.run { session in
                let window = try await Self.openKitty(in: session)
                let output = try #require(window.output)
                try await session.expectPacing(output: output, label: "close") {
                    try session.perform(.closeWindow)
                }
                #expect(try session.windows().allSatisfy { $0.id != window.id })
                let gone = try contentRectIfShown(
                    try session.capture(output, source: .composited), label: "closed")
                #expect(gone == nil, "kitty still shows at \(gone.map { "\($0)" } ?? "")")
            }
        }

        @Test(.kmsTier) func draggingMidSlideStopsTheSlideAndFollowsThePointer() async throws {
            // The pointer moves one logical pixel per device unit.
            let flatPointer = """
                {"config_version": 1, "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
                """
            try await TestSession.run(configuration: flatPointer) { session in
                var window = try await Self.openKitty(in: session)
                let output = try #require(window.output)
                window = try await tile(session, window: window, output: output, to: .top) {}
                let start = window.frame
                // Input hits a sliding window where it is going: its
                // titlebar on the bottom half.
                let grab = (x: start.x + start.width / 2, y: start.y + start.height + 14)
                session.pointer.move(dx: -10_000, dy: -10_000)
                session.pointer.move(dx: Int32(grab.x.rounded()), dy: Int32(grab.y.rounded()))
                try await Task.sleep(for: .milliseconds(50))

                let dx: Int32 = 60
                try await session.expectPacing(output: output, label: "drag mid-slide") {
                    let recorder = TestEventRecorder(session.client)
                    try await recorder.awaitWatching()
                    try session.perform(.tile(.bottom))
                    _ = try await recorder.awaitEvent {
                        $0.kind == .motionStarted && $0.window?.id == window.id
                    }
                    _ = recorder.stop()
                    try await Task.sleep(for: .milliseconds(40))
                    session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
                    for _ in 0..<6 {
                        session.pointer.move(dx: dx / 6, dy: 0)
                        try await Task.sleep(for: .milliseconds(16))
                    }
                    session.pointer.release(TestSeatInputDevice.Code.buttonLeft)
                }
                let rested = try await session.awaitWindow { $0.id == window.id && !$0.animating }
                // The slide stopped where the press found it, between the two
                // halves, and the window followed the pointer from there.
                #expect(
                    rested.frame.y > start.y + 4 && rested.frame.y < start.y + start.height - 4,
                    "the window rests at \(rested.frame), not between y \(start.y) and \(start.y + start.height)"
                )
                #expect(
                    abs(rested.frame.x - (start.x + Double(dx))) <= 2,
                    "the drag by \(dx) moved the window from x \(start.x) to \(rested.frame.x)")
                let content = try contentRect(
                    try session.capture(output, source: .composited), label: "dragged")
                #expect(
                    abs(Double(content.minX) - rested.frame.x) <= 2,
                    "kitty shows at \(content), its frame is \(rested.frame)")
            }
        }

        /// kitty's window once it is open, focused, and at rest.
        private static func openKitty(
            in session: TestSession, options: [String] = []
        ) async throws -> ControlWindow {
            _ = try Kitty.launch(in: session, title: title, options: options)
            return try await session.awaitWindow {
                $0.title == title && $0.focused && !$0.animating
            }
        }

        /// Tile kitty to `direction`, calling `during` until the motion
        /// settles, and check that the output presented at every refresh of
        /// the motion but at most one, and waited on no pipeline compile; the
        /// window at rest after it.
        private func tile(
            _ session: TestSession, window: ControlWindow, output: OutputID,
            to direction: TileDirection, judgesPacing: Bool = true,
            trigger: (() async throws -> Void)? = nil,
            onMotion: (
                (_ startedNs: UInt64, _ settledNs: UInt64, _ events: [ControlEvent]) -> Void
            )? =
                nil,
            during: () throws -> Void
        ) async throws -> ControlWindow {
            let label = "tile \(direction.rawValue)"
            let missedBefore = try session.missedDeadlines(output)
            let recorder = TestEventRecorder(session.client)
            try await recorder.awaitWatching()
            if let trigger {
                try await trigger()
            } else {
                try session.perform(.tile(direction))
            }
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                try during()
                if Self.motion(of: window, in: recorder.events).settled != nil { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let events = recorder.stop()
            let (started, settled) = Self.motion(of: window, in: events)
            let startedAt = try #require(
                started?.presentation?.presentationNanoseconds, "\(label): motion started")
            let settledAt = try #require(
                settled?.presentation?.presentationNanoseconds, "\(label): motion settled")
            onMotion?(startedAt, settledAt, events)
            let refresh = try #require(
                try session.frames().first { $0.output == output }?.refreshNanoseconds)
            let presentationsDuringMotion = events.compactMap { event -> ControlPresentation? in
                guard event.kind == .framePresented, event.output == output,
                    let presentation = event.presentation,
                    presentation.presentationNanoseconds >= startedAt,
                    presentation.presentationNanoseconds <= settledAt
                else { return nil }
                return presentation
            }
            let presented = presentationsDuringMotion.map(\.presentationNanoseconds).sorted()
            let timeline = SessionTests.timeline(events, from: startedAt)
            #expect(
                presented.count >= 2,
                "\(label): frames during the motion: \(presented.count); \(timeline)")
            // The clock leads each vblank by the slowest composition of the
            // last second; a frame whose CPU and GPU time both spike past it
            // misses one vblank, which no reactive schedule prevents on a GPU
            // whose completion varies by milliseconds between frames. Stutter
            // is what the motion must not show: two refreshes skipped at
            // once, or more than one skip in a motion.
            let gaps = zip(presented.dropFirst(), presented).map { $0 - $1 }
            let longest = gaps.max() ?? 0
            let skips = gaps.filter { $0 > refresh * 3 / 2 }.count
            if judgesPacing {
                #expect(
                    longest <= refresh * 5 / 2 && skips <= 1,
                    "\(label): the output skipped refreshes \(skips) times, longest gap \(longest / 1_000) µs at a \(refresh / 1_000) µs refresh over \(presented.count) frames; motion started at \(String(format: "%.1f", Double(startedAt) / 1e6)) ms; \(timeline)"
                )
                let missed = try session.missedDeadlines(output) - missedBefore
                #expect(missed <= 1, "\(label): \(missed) missed deadlines; \(timeline)")
            }
            let compiled = presentationsDuringMotion.reduce(0) {
                $0 + ($1.composition?.compiledPipelines ?? 0)
            }
            #expect(
                compiled == 0,
                "\(label): frames waited on \(compiled) pipeline compiles; \(timeline)")
            return try await session.awaitWindow { $0.id == window.id && !$0.animating }
        }

        /// The window's first motion in `events`: its start, and the settle
        /// that follows it.
        private static func motion(
            of window: ControlWindow, in events: [ControlEvent]
        ) -> (started: ControlEvent?, settled: ControlEvent?) {
            guard
                let start = events.firstIndex(where: {
                    $0.kind == .motionStarted && $0.window?.id == window.id
                })
            else { return (nil, nil) }
            let settled = events[start...].first {
                $0.kind == .motionSettled && $0.window?.id == window.id
            }
            return (events[start], settled)
        }

        /// Where kitty's content is in `capture`: every pixel that is its body
        /// color, its tab bar color, or a blend of the two, as a crossfade
        /// from its content before a resize draws. Outside a crossfade its
        /// tab bar runs along the content's whole bottom edge.
        private func contentRect(_ capture: TestCapture, label: String) throws -> PixelRect {
            guard let rect = try contentRectIfShown(capture, label: label) else {
                let kept = capture.keep(named: label)
                throw TestSessionFailure(
                    "\(label): no kitty content in the capture, kept at \(kept)")
            }
            return rect
        }

        /// Where kitty's content is in `capture`, as `contentRect` finds it,
        /// or nil when no pixel is kitty's.
        private func contentRectIfShown(
            _ capture: TestCapture, label: String
        ) throws -> PixelRect? {
            var minX = Int.max
            var minY = Int.max
            var maxX = -1
            var maxY = -1
            var blended = 0
            var barRows: [Int: (minX: Int, maxX: Int)] = [:]
            for y in 0..<capture.height {
                for x in 0..<capture.width {
                    guard let weight = Kitty.tabBarWeight(capture.color(x: x, y: y)) else {
                        continue
                    }
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                    if weight > 0.05 && weight < 0.95 { blended += 1 }
                    if weight >= 0.95 {
                        let row = barRows[y] ?? (x, x)
                        barRows[y] = (min(row.minX, x), max(row.maxX, x))
                    }
                }
            }
            guard maxX >= 0 else { return nil }
            let rect = PixelRect(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
            if blended < rect.width {
                // The window's rounded corners cut the last rows short: the
                // bar's widest row near the bottom spans the content.
                let spans = (max(minY, maxY - 16)...maxY).contains { y in
                    barRows[y].map { abs($0.minX - minX) <= 1 && abs($0.maxX - maxX) <= 1 } ?? false
                }
                if !spans {
                    let kept = capture.keep(named: label)
                    Issue.record(
                        "\(label): kitty's tab bar does not run along its content's bottom edge \(rect), kept at \(kept)"
                    )
                }
            }
            return rect
        }
    }
}

/// A rectangle of pixels, inclusive.
struct PixelRect: CustomStringConvertible {
    let minX: Int
    let minY: Int
    let maxX: Int
    let maxY: Int

    var description: String { "(\(minX),\(minY))–(\(maxX),\(maxY))" }

    var width: Int { maxX - minX + 1 }

    func differs(from other: PixelRect, by tolerance: Int) -> Bool {
        abs(minX - other.minX) > tolerance || abs(minY - other.minY) > tolerance
            || abs(maxX - other.maxX) > tolerance || abs(maxY - other.maxY) > tolerance
    }
}
