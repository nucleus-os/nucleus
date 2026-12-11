import Foundation
import NucleusConfig
import NucleusControlProtocol
import NucleusFoundation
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

        @Test func kittyTravelsWithItsFrameThroughMovesAndResizes() async throws {
            try await TestSession.run { session in
                var window = try await Self.openKitty(in: session)
                let output = try #require(window.output)
                for direction in Self.tiles {
                    let label = "tile \(direction.rawValue)"
                    let start = try contentRect(
                        try session.capture(output, source: .composited), label: label)
                    var captures: [TestCapture] = []
                    window = try await tile(session, window: window, output: output, to: direction)
                    {
                        captures.append(try session.capture(output, source: .composited))
                    }
                    let end = try contentRect(
                        try session.capture(output, source: .composited), label: label)
                    var intermediate = 0
                    for (index, capture) in captures.enumerated() {
                        let rect = try contentRect(capture, label: "\(label) capture \(index)")
                        // The content lies between where it started and where it
                        // ends, with room for the spring's overshoot.
                        let slack = 24
                        let inside =
                            rect.minX >= min(start.minX, end.minX) - slack
                            && rect.maxX <= max(start.maxX, end.maxX) + slack
                            && rect.minY >= min(start.minY, end.minY) - slack
                            && rect.maxY <= max(start.maxY, end.maxY) + slack
                        #expect(
                            inside,
                            "\(label) capture \(index): content \(rect) outside \(start) to \(end)")
                        if rect.differs(from: start, by: 4) && rect.differs(from: end, by: 4) {
                            intermediate += 1
                        }
                    }
                    #expect(
                        intermediate > 0,
                        "\(label): no capture of \(captures.count) showed kitty between \(start) and \(end)"
                    )
                }
            }
        }

        /// kitty's window once it is open, focused, and at rest.
        private static func openKitty(in session: TestSession) async throws -> ControlWindow {
            _ = try Kitty.launch(in: session, title: title)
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
            to direction: TileDirection, during: () throws -> Void
        ) async throws -> ControlWindow {
            let label = "tile \(direction.rawValue)"
            let missedBefore = try missedDeadlines(session, output)
            let recorder = TestEventRecorder(session.client)
            try await recorder.awaitWatching()
            try session.perform(.tile(direction))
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
            // Each event at its presentation, from the motion's first frame;
            // a frame also with its deadline on the same scale, how late its
            // composition started after it, and how long it took, in
            // milliseconds.
            let timeline = events.map { event -> String in
                guard let presentation = event.presentation else {
                    return "\(event.kind.rawValue)@-"
                }
                let ms = { (from: UInt64, to: UInt64) in
                    String(format: "%.1f", (Double(to) - Double(from)) / 1e6)
                }
                var text =
                    "\(event.kind.rawValue)@\(ms(startedAt, presentation.presentationNanoseconds))"
                if let composition = presentation.composition {
                    text += "[due \(ms(startedAt, composition.scheduledNanoseconds))"
                    text +=
                        " late \(ms(composition.scheduledNanoseconds, composition.startNanoseconds))"
                    if composition.compiledPipelines > 0 {
                        text += " compiled \(composition.compiledPipelines)"
                    }
                    if let scene = composition.sceneNanoseconds {
                        text += " scene \(ms(composition.startNanoseconds, scene))"
                        if let commit = composition.commitNanoseconds {
                            text += " render \(ms(scene, commit))"
                            if let ready = composition.readyNanoseconds, ready > commit {
                                text += " gpu \(ms(commit, ready))"
                            }
                        }
                    }
                    text += "]"
                }
                return text
            }.joined(separator: " ")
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
            #expect(
                longest <= refresh * 5 / 2 && skips <= 1,
                "\(label): the output skipped refreshes \(skips) times, longest gap \(longest / 1_000) µs at a \(refresh / 1_000) µs refresh over \(presented.count) frames; \(timeline)"
            )
            let missed = try missedDeadlines(session, output) - missedBefore
            #expect(missed <= 1, "\(label): \(missed) missed deadlines; \(timeline)")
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

        private func missedDeadlines(_ session: TestSession, _ output: OutputID) throws -> UInt64 {
            try #require(try session.frames().first { $0.output == output }?.missedDeadlines)
        }

        /// Where kitty's content is in `capture`: every pixel that is its body
        /// color, its tab bar color, or a blend of the two, as a crossfade
        /// from its content before a resize draws. Outside a crossfade its
        /// tab bar runs along the content's whole bottom edge.
        private func contentRect(_ capture: TestCapture, label: String) throws -> PixelRect {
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
            guard maxX >= 0 else {
                let kept = capture.keep(named: label)
                throw TestSessionFailure(
                    "\(label): no kitty content in the capture, kept at \(kept)")
            }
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
