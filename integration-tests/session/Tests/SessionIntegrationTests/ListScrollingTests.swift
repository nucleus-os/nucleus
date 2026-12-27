import Foundation
import NucleusConfig
import ControlProtocol
import SessionTestSupport
import Testing

extension SessionTests {
    /// A list of 10,000 rows scrolled through a real touchpad: a slow drag,
    /// a fling, a reversal in mid-fling and a jump to rows never shown. A
    /// virtual display checks where the list rests, that it kept only the
    /// rows on screen and that the rows shown are the right ones. The
    /// machine's own display is the list scrolling profile, one case to a
    /// trace.
    @MainActor
    @Suite
    struct ListScrollingTests {
        enum Rows: String {
            case fixedText, fixedRich, variableRich
            var arguments: [String] {
                switch self {
                case .fixedText: []
                case .fixedRich: ["--rich"]
                case .variableRich: ["--rich", "--variable"]
                }
            }
        }

        enum Load: String {
            case alone, busy, besideAnimation
        }

        /// Without tap-to-click a brief fling can only scroll.
        private static let config = """
            {"config_version": 1, "input": {
             "mouse": {"accel_profile": "flat", "accel_speed": 0},
             "touchpad": {"tap": false, "natural_scroll": true}}}
            """

        // Each kind of row alone, then the costliest under each load. Each is
        // a test of its own, so that a filter can trace one.
        @Test func fixedText() async throws { try await scroll(rows: .fixedText, load: .alone) }
        @Test func fixedRich() async throws { try await scroll(rows: .fixedRich, load: .alone) }
        @Test func variableRich() async throws {
            try await scroll(rows: .variableRich, load: .alone)
        }
        @Test func variableRichWhileBusy() async throws {
            try await scroll(rows: .variableRich, load: .busy)
        }
        @Test func variableRichBesideAnimation() async throws {
            try await scroll(rows: .variableRich, load: .besideAnimation)
        }
        @Test func variableRichFromTheNativeRenderer() async throws {
            try await scroll(rows: .variableRich, load: .alone, renderer: "native")
        }

        private func scroll(rows: Rows, load: Load, renderer: String = "graphite") async throws {
            try await TestSession.run(configuration: Self.config, surface: .touchpad) { session in
                let touchpad = try #require(session.surface)
                let application = URL(fileURLWithPath: CommandLine.arguments[0])
                    .deletingLastPathComponent().appendingPathComponent("LinuxHostFixtureApp").path
                if load == .besideAnimation {
                    let other = try session.launch(application)
                    _ = try await session.awaitWindow {
                        $0.processId == other.processID && $0.focused && !$0.animating
                    }
                    try session.perform(.tile(.right))
                }
                let app = try session.launch(
                    application,
                    arguments: ["--list"] + rows.arguments + (load == .busy ? ["--busy"] : []),
                    environment: ["NUCLEUS_FIXTURE_RENDERER": renderer])
                TestSession.report(
                    "List \(rows.rawValue) \(load.rawValue) renderer=\(renderer) "
                        + "pid=\(app.processID)")
                let opened = try await session.awaitWindow {
                    $0.processId == app.processID && $0.focused && !$0.animating
                }
                // The list fills the display, or half of it beside the other
                // window, which stays in view.
                try session.perform(.tile(load == .besideAnimation ? .left : .maximize))
                let window = try await session.awaitWindow {
                    $0.id == opened.id && !$0.animating && $0.frame.height > opened.frame.height
                }
                let output = try #require(window.output)
                session.pointer.move(dx: -10_000, dy: -10_000)
                session.pointer.move(
                    dx: Int32(window.frame.x + window.frame.width / 2),
                    dy: Int32(window.frame.y + window.frame.height / 2))
                try await Task.sleep(for: .milliseconds(500))

                /// The list's first report from after `motion` ended.
                @MainActor func rest(
                    after motion: String, where matches: (Rest) -> Bool = { _ in true }
                ) async throws -> Rest {
                    let ended = DispatchTime.now().uptimeNanoseconds
                    let deadline = ContinuousClock.now + .seconds(10)
                    while ContinuousClock.now < deadline {
                        for line in app.log.split(separator: "\n") where line.hasPrefix("rest ") {
                            let rest = try #require(Rest(line))
                            guard rest.time >= ended, matches(rest) else { continue }
                            TestSession.report(
                                "List \(rows.rawValue) \(load.rawValue) \(motion): \(line)")
                            return rest
                        }
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    throw TestSessionFailure("the list never came to rest after \(motion)")
                }

                try await touchpad.scroll(millimeters: 30, over: .seconds(1))
                let dragged = try await rest(after: "drag")
                // A slow drag follows the fingers and barely glides.
                #expect((30...400).contains(dragged.offset), "a 30 mm drag moved \(dragged)")

                try await touchpad.scroll(millimeters: 50, over: .milliseconds(120))
                let flung = try await rest(after: "fling")
                let fling = flung.offset - dragged.offset
                #expect(
                    fling > dragged.offset * 50 / 30 * 1.2 && fling < 4_000,
                    "a 50 mm fling moved \(fling)")

                // The renderer moves the rows. The application wakes to prepare
                // more, so less than once in two frames.
                if rows == .fixedText {
                    let shows = try #require(try session.outputs().first { $0.id == output })
                    let frames = Double(flung.glided) * Double(shows.refreshMillihertz) / 1e6
                    #expect(
                        Double(flung.wakes) < frames / 2,
                        "\(flung.wakes) wakes in a glide of \(flung.glided) ms")
                }

                try await touchpad.scroll(millimeters: 50, over: .milliseconds(120))
                try await Task.sleep(for: .milliseconds(150))
                try await touchpad.scroll(millimeters: -60, over: .milliseconds(120))
                let reversed = try await rest(after: "reversal")
                #expect(
                    reversed.offset < flung.offset + fling / 2,
                    "the reversal did not turn the fling: \(reversed)")

                session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                session.keyboard.strike(107)  // KEY_END
                let jumped = try await rest(after: "jump") { $0.offset == $0.maximum }

                // The viewport's rows, two viewports behind and four ahead.
                let viewport = Int(window.frame.height / 64) + 1
                for rest in [dragged, flung, reversed, jumped] {
                    #expect(rest.made <= 7 * viewport + 8, "\(rest) for \(viewport) rows shown")
                }

                let display = try #require(try session.outputs().first { $0.id == output })
                // The list ends at its window's bottom edge, below the title
                // bar the frame also covers.
                let list = window.frame.y + window.frame.height - jumped.viewport
                let x = Int((window.frame.x + 8 - Double(display.x)) * display.scale)
                let y = Int(
                    (list + jumped.y + jumped.height / 2 - Double(display.y)) * display.scale)
                func level(_ shift: Int) -> UInt8 { UInt8(40 + 2 * ((jumped.first >> shift) & 15)) }
                let expected = TestColor(red: level(0), green: level(4), blue: level(8))
                // The list reports before its frame reaches the display, and
                // an animation beside it leaves no quiet moment to wait for.
                let deadline = ContinuousClock.now + .seconds(5)
                var shown = try session.capture(output, source: .composited).color(x: x, y: y)
                while !shown.isNear(expected, tolerance: 1), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                    shown = try session.capture(output, source: .composited).color(x: x, y: y)
                }
                #expect(
                    shown.isNear(expected, tolerance: 1),
                    "row \(jumped.first) shows \(shown), not \(expected)")
            }
        }

        /// The application stops during a drag. The content still follows the
        /// fingers down and back up, flies past the top and comes to rest
        /// there, all before the application runs again.
        @Test func fingersScrollAStoppedApplication() async throws {
            try await TestSession.run(configuration: Self.config, surface: .touchpad) { session in
                let touchpad = try #require(session.surface)
                let resume = FileManager.default.temporaryDirectory
                    .appendingPathComponent("nucleus-resume-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: resume) }
                let app = try session.launch(
                    URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                        .appendingPathComponent("LinuxHostFixtureApp").path,
                    arguments: ["--list", "--stall", resume.path])
                let opened = try await session.awaitWindow {
                    $0.processId == app.processID && $0.focused && !$0.animating
                }
                try session.perform(.tile(.maximize))
                let window = try await session.awaitWindow {
                    $0.id == opened.id && !$0.animating && $0.frame.height > opened.frame.height
                }
                let output = try #require(window.output)
                let display = try #require(try session.outputs().first { $0.id == output })
                session.pointer.move(dx: -10_000, dy: -10_000)
                session.pointer.move(
                    dx: Int32(window.frame.x + window.frame.width / 2),
                    dy: Int32(window.frame.y + window.frame.height / 2))
                try await Task.sleep(for: .milliseconds(500))

                /// Where the rows on the display are, from their tags. Rows
                /// are 64 points tall.
                @MainActor func shown() throws -> Double {
                    let capture = try session.capture(output, source: .composited)
                    let left = (window.frame.x - Double(display.x)) * display.scale
                    let tag = Int(left + 2 * display.scale)..<Int(left + 14 * display.scale)
                    // A display's final colors are dithered, so one pixel can
                    // be a level off. The tag's mean is not.
                    func levels(_ y: Int) -> [Double] {
                        let colors = tag.map { capture.color(x: $0, y: y) }
                        return [
                            colors.map { Double($0.red) }, colors.map { Double($0.green) },
                            colors.map { Double($0.blue) },
                        ].map { $0.reduce(0, +) / Double(tag.count) }
                    }
                    func row(_ y: Int) -> Int? {
                        let digits = levels(y).map { Int((($0 - 40) / 2).rounded()) }
                        guard digits.allSatisfy({ (0...15).contains($0) }) else { return nil }
                        return digits[0] + digits[1] * 16 + digits[2] * 256
                    }
                    // The first row to begin below the middle of the window.
                    let middle = window.frame.y + window.frame.height / 2 - Double(display.y)
                    var y = Int(middle * display.scale)
                    let above = try #require(
                        row(y),
                        """
                        no row in the middle of the window: \((y - 3...y + 3).map(levels))
                        """)
                    while row(y) == above { y += 1 }
                    return Double(above + 1) * 64 - (Double(y) / display.scale - middle)
                }

                let top = try shown()
                touchpad.touch(at: 45)
                try await touchpad.drag(millimeters: 15, over: .milliseconds(400))
                let deadline = ContinuousClock.now + .seconds(10)
                while !app.log.contains("stalled") {
                    if ContinuousClock.now >= deadline {
                        throw TestSessionFailure(
                            "the application never stopped: moved \(try shown() - top), \(app.log)")
                    }
                    try await Task.sleep(for: .milliseconds(10))
                }

                /// What the display shows once it has shown the latest input.
                @MainActor func settled() async throws -> Double {
                    var last = try shown()
                    while true {
                        try await Task.sleep(for: .milliseconds(100))
                        let next = try shown()
                        if next == last { return next }
                        last = next
                    }
                }
                let held = try await settled()
                #expect(held > top + 20)
                try await touchpad.drag(millimeters: 15, over: .milliseconds(400))
                let down = try await settled()
                #expect(down > held + 20)
                try await touchpad.drag(millimeters: -15, over: .milliseconds(400))
                let up = try await settled()
                #expect(up < down - 20)

                try await touchpad.drag(millimeters: -30, over: .milliseconds(80))
                touchpad.lift()
                var least = up
                var last = up
                let end = ContinuousClock.now + .seconds(5)
                while last != top || least >= top, ContinuousClock.now < end {
                    last = try shown()
                    least = min(least, last)
                }
                #expect(least < top - 2, "the content never passed the top")
                #expect(last == top, "the content rests at \(last - top)")
                #expect(!app.log.contains("resumed"))

                try Data().write(to: resume)
                let answered = ContinuousClock.now + .seconds(10)
                while !app.log.contains("\nrest "), ContinuousClock.now < answered {
                    try await Task.sleep(for: .milliseconds(10))
                }
                let line = try #require(
                    app.log.split(separator: "\n").last { $0.hasPrefix("rest ") })
                #expect(Rest(line)?.offset == 0, "\(line)")
                #expect(try shown() == top)
            }
        }

        /// One report of the list at rest.
        private struct Rest {
            var offset, maximum, y, height, viewport: Double
            var made, first: Int
            /// How long the glide before it took, and how often the
            /// application's main thread slept and woke meanwhile.
            var glided, wakes: Int
            var time: UInt64

            init?(_ line: Substring) {
                let words = line.split(separator: " ")
                func value(_ name: Substring) -> Double? {
                    words.firstIndex(of: name).flatMap { Double(words[$0 + 1]) }
                }
                guard let offset = value("offset"), let maximum = value("maximum"),
                    let y = value("y"), let height = value("height"), let made = value("made"),
                    let first = value("first"), let glided = value("glided"),
                    let wakes = value("wakes"), let viewport = value("viewport"),
                    let time = words.last.flatMap({ UInt64($0) })
                else { return nil }
                (self.offset, self.maximum, self.y, self.height) = (offset, maximum, y, height)
                self.viewport = viewport
                self.time = time
                (self.made, self.first) = (Int(made), Int(first))
                (self.glided, self.wakes) = (Int(glided), Int(wakes))
            }
        }
    }
}
