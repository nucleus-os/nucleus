import Foundation
import ControlProtocol
import BitmeadowPresentation
import SessionTestSupport
import Testing

extension SessionTests {
    /// Input through the kernel's input subsystem: the test seat's uinput
    /// keyboard and pointer reach the session through libinput, as a
    /// physical keyboard and mouse reach a desktop session.
    @MainActor
    @Suite(.kmsTier)
    struct InputTests {
        /// The pointer moves one logical pixel per device unit: a flat curve
        /// at its default speed.
        private static let configuration = """
            {"config_version": 1, "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
            """

        /// Linux evdev key codes.
        private enum Key {
            static let leftControl: UInt16 = 29
            static let leftAlt: UInt16 = 56
            static let left: UInt16 = 105
            static let enter: UInt16 = 28
            /// The letters of "bitmeadow".
            static let word: [UInt16] = [48, 23, 20, 50, 18, 30, 32, 24, 17]
        }

        @Test func aKeyChordTilesTheFocusedWindowAndAClickFocusesAnother() async throws {
            try await TestSession.run(configuration: Self.configuration) { session in
                let first = try await Self.openKitty(in: session, title: "input-first")
                let second = try await Self.openKitty(in: session, title: "input-second")
                let output = try #require(try session.outputs().first)

                session.keyboard.press(Key.leftControl)
                session.keyboard.press(Key.leftAlt)
                session.keyboard.strike(Key.left)
                session.keyboard.release(Key.leftAlt)
                session.keyboard.release(Key.leftControl)
                let tiled = try await session.awaitWindow {
                    $0.id == second.id && !$0.animating && $0.frame.x == Double(output.x)
                }
                let half = Double(output.width) / 2
                #expect(
                    abs(tiled.frame.width - half) <= 1,
                    "the chord tiled to \(tiled.frame), not the left half of \(output.width)")

                // The first window's right part shows beside the tiled one.
                let target = (
                    x: first.frame.x + first.frame.width - 20,
                    y: first.frame.y + first.frame.height / 2
                )
                try #require(
                    target.x > tiled.frame.x + tiled.frame.width,
                    "the first window \(first.frame) lies under the tiled one \(tiled.frame)")
                Self.point(session, at: target)
                session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                _ = try await session.awaitWindow { $0.id == first.id && $0.focused }
                #expect(try session.windows().first { $0.id == second.id }?.focused == false)
            }
        }

        @Test func typedTextReachesTheFocusedClient() async throws {
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("bitmeadow-typed-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: file) }
            try await TestSession.run(configuration: Self.configuration) { session in
                _ = try Kitty.launch(
                    in: session, title: "input-typed", command: ["sh", "-c", "cat > \(file.path)"])
                _ = try await session.awaitWindow {
                    $0.title == "input-typed" && $0.focused && !$0.animating
                }
                for key in Key.word { session.keyboard.strike(key) }
                session.keyboard.strike(Key.enter)
                let deadline = Date().addingTimeInterval(10)
                var typed = ""
                while Date() < deadline {
                    typed = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                    if typed == "bitmeadow\n" { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(typed == "bitmeadow\n", "kitty's shell read \(typed.debugDescription)")
            }
        }

        @Test func aTitlebarDragMovesTheWindowAndTheCursorPlaneFollows() async throws {
            try await TestSession.run(configuration: Self.configuration) { session in
                let window = try await Self.openKitty(in: session, title: "input-drag")
                let output = try #require(window.output)
                let grab = (x: window.frame.x + window.frame.width / 2, y: window.frame.y + 14)
                // Once kitty stops committing, the output goes quiet; moving
                // only the pointer, within the titlebar so its image stays,
                // then presents a frame.
                Self.point(session, at: (x: grab.x - 3, y: grab.y))
                try await session.awaitQuiet(output)
                let recorder = TestEventRecorder(session.client)
                try await recorder.awaitWatching()
                session.pointer.move(dx: 3, dy: 0)
                _ = try await recorder.awaitEvent(timeoutSeconds: 1) {
                    $0.kind == .framePresented && $0.output == output
                }
                _ = recorder.stop()
                try Self.expectCursor(in: session, output: output, at: grab)

                session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
                let step: Int32 = 10
                for _ in 0..<8 {
                    session.pointer.move(dx: -step, dy: step)
                    try await Task.sleep(for: .milliseconds(16))
                }
                session.pointer.release(TestSeatInputDevice.Code.buttonLeft)
                let moved = try await session.awaitWindow {
                    $0.id == window.id && !$0.animating && $0.frame.x != window.frame.x
                }
                #expect(
                    abs(moved.frame.x - (window.frame.x - 80)) <= 1
                        && abs(moved.frame.y - (window.frame.y + 80)) <= 1,
                    "the drag by (-80, 80) moved \(window.frame) to \(moved.frame)")

                try Self.expectCursor(
                    in: session, output: output, at: (x: grab.x - 80, y: grab.y + 80))
            }
        }

        /// A window follows the pointer, there and part of the way back, while
        /// the application whose window it is does not run at all.
        @Test func aStoppedApplicationsWindowFollowsTheDrag() async throws {
            try await TestSession.run(configuration: Self.configuration) { session in
                let kitty = try Kitty.launch(in: session, title: "input-stopped")
                let window = try await session.awaitWindow {
                    $0.title == "input-stopped" && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                let display = try #require(try session.outputs().first { $0.id == output })
                try await session.awaitQuiet(output)
                try #require(kill(kitty.processID, SIGSTOP) == 0)
                defer { _ = kill(kitty.processID, SIGCONT) }
                let before = try session.capture(output, source: .composited)

                Self.point(
                    session,
                    at: (x: window.frame.x + window.frame.width / 2, y: window.frame.y + 14))
                session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
                for step: (Int32, Int32) in Array(repeating: (-12, 10), count: 10)
                    + Array(repeating: (8, -5), count: 5)
                {
                    session.pointer.move(dx: step.0, dy: step.1)
                    try await Task.sleep(for: .milliseconds(16))
                }
                let (dx, dy) = (-80, 75)
                let moved = try await session.awaitWindow {
                    $0.id == window.id && abs($0.frame.x - (window.frame.x + Double(dx))) <= 1
                        && abs($0.frame.y - (window.frame.y + Double(dy))) <= 1
                }
                try await session.awaitQuiet(output)
                let after = try session.capture(output, source: .composited)
                session.pointer.release(TestSeatInputDevice.Code.buttonLeft)

                // The same picture, moved by as much as the window.
                let left = Int((window.frame.x - Double(display.x)) * display.scale)
                let top = Int((window.frame.y - Double(display.y)) * display.scale)
                let (shiftX, shiftY) = (
                    Int((moved.frame.x - window.frame.x) * display.scale),
                    Int((moved.frame.y - window.frame.y) * display.scale)
                )
                let width = Int(window.frame.width * display.scale)
                let height = Int(window.frame.height * display.scale)
                var wrong = 0
                for y in stride(from: top + 40, to: top + height - 40, by: 7) {
                    for x in stride(from: left + 20, to: left + width - 20, by: 7)
                    where !after.color(x: x + shiftX, y: y + shiftY)
                        .isNear(before.color(x: x, y: y), tolerance: 4)
                    {
                        wrong += 1
                    }
                }
                #expect(wrong == 0, "\(wrong) samples of the window differ after the drag")
            }
        }

        /// The arrow's tip is drawn where the application under it is told
        /// the pointer is, and the arrow keeps its size in points.
        @Test(arguments: [1, 1.25, 1.5, 1.75, 2, 3])
        func theArrowPointsWhereTheApplicationIsTold(scale: Double) async throws {
            // Only vkms gives the display's own writeback of what it scanned.
            guard TestSession.tier == .kms else { return }
            let configuration = """
                {"config_version": 1,
                 "outputs": [{"name": "@CONNECTOR-1@", "scale": \(scale)}],
                 "input": {"mouse": {
                    "accel_profile": "flat",
                    "accel_speed": \(TestSession.pixelPointerSpeed(at: scale))}}}
                """
            try await TestSession.run(configuration: configuration) { session in
                let kitty = try session.launch(
                    Kitty.executable,
                    arguments: Kitty.arguments(
                        title: "input-scale",
                        options: ["default_pointer_shape=arrow", "mouse_hide_wait=0"],
                        startAs: "fullscreen"),
                    environment: ["WAYLAND_DEBUG": "client"])
                let window = try await session.awaitWindow {
                    $0.title == "input-scale" && $0.focused && $0.fullscreen && !$0.animating
                }
                let output = try #require(window.output)
                var pictures: [(place: (x: Double, y: Double), capture: TestCapture)] = []
                session.pointer.move(dx: -10_000, dy: -10_000)
                for step: (Int32, Int32) in [(201, 153), (322, 207), (211, 188)] {
                    session.pointer.move(dx: step.0, dy: step.1)
                    try await Task.sleep(for: .milliseconds(300))
                    let place = try #require(Self.lastPointerPlace(in: kitty.log))
                    pictures.append((place, try session.capture(output)))
                }
                // Each place, against the picture with the pointer elsewhere.
                for index in 0..<2 {
                    let (place, shown) = pictures[index]
                    let clear = pictures[index + 1].capture
                    let tip = (x: Int(place.x * scale), y: Int(place.y * scale))
                    let found = try #require(
                        Self.arrow(in: shown, not: clear, near: tip, scale: scale),
                        "no arrow near \(tip) at \(scale)")
                    let slack = 2 * scale
                    #expect(
                        abs(Double(found.minX - tip.x)) <= slack
                            && abs(Double(found.minY - tip.y)) <= slack,
                        "at \(scale) the arrow is \(found) and the application is told \(tip)")
                    let height = Double(found.maxY - found.minY + 1)
                    #expect((10 * scale...24 * scale).contains(height), "\(height) at \(scale)")
                }
            }
        }

        /// An X11 application's cursor shows its own picture, its tip on the
        /// pointer.
        @Test(
            .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/xterm")),
            arguments: [1, 1.5, 2])
        func anX11ApplicationsArrowPointsAtThePointer(scale: Double) async throws {
            guard TestSession.tier == .kms else { return }
            let configuration = """
                {"config_version": 1,
                 "outputs": [{"name": "@CONNECTOR-1@", "scale": \(scale)}],
                 "input": {"mouse": {
                    "accel_profile": "flat",
                    "accel_speed": \(TestSession.pixelPointerSpeed(at: scale))}}}
                """
            try await TestSession.run(configuration: configuration) { session in
                _ = try session.launch(
                    "/usr/bin/xterm",
                    arguments: [
                        "-title", "input-x11", "-bg", "#305070", "-fg", "#305070",
                        "-xrm", "XTerm*pointerShape: left_ptr",
                        "-xrm", "XTerm*pointerColor: #ff0000",
                        "-xrm", "XTerm*pointerColorBackground: #ff0000",
                        "-e", "sleep", "600",
                    ])
                let window = try await session.awaitWindow {
                    $0.title == "input-x11" && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                // A device unit moves the pointer one pixel of the display.
                let place = (
                    x: Int(((window.frame.x + window.frame.width / 2) * scale).rounded()),
                    y: Int(((window.frame.y + window.frame.height / 2) * scale).rounded())
                )
                session.pointer.move(dx: -10_000, dy: -10_000)
                session.pointer.move(dx: Int32(place.x), dy: Int32(place.y))
                session.pointer.move(dx: 1, dy: 1)
                try await Task.sleep(for: .milliseconds(500))
                let shown = try session.capture(output)
                session.pointer.move(dx: Int32(90 * scale), dy: 0)
                try await Task.sleep(for: .milliseconds(300))
                let clear = try session.capture(output)
                let tip = (x: place.x + 1, y: place.y + 1)
                let found = try #require(
                    Self.arrow(in: shown, not: clear, near: tip, scale: scale),
                    "no arrow near \(tip) at \(scale)")
                let slack = 2 * scale
                #expect(
                    abs(Double(found.minX - tip.x)) <= slack
                        && abs(Double(found.minY - tip.y)) <= slack,
                    "at \(scale) the arrow is \(found) and the pointer at \(tip)")
            }
        }

        /// The cursor `shown` has near `tip` and `clear` does not.
        private static func arrow(
            in shown: TestCapture, not clear: TestCapture, near tip: (x: Int, y: Int),
            scale: Double
        ) -> PixelRect? {
            let reach = Int(32 * scale)
            var arrow: PixelRect?
            for y in max(0, tip.y - reach)..<min(shown.height, tip.y + reach) {
                for x in max(0, tip.x - reach)..<min(shown.width, tip.x + reach)
                where !shown.color(x: x, y: y).isNear(clear.color(x: x, y: y), tolerance: 48) {
                    let old = arrow ?? PixelRect(minX: x, minY: y, maxX: x, maxY: y)
                    arrow = PixelRect(
                        minX: min(old.minX, x), minY: min(old.minY, y),
                        maxX: max(old.maxX, x), maxY: max(old.maxY, y))
                }
            }
            return arrow
        }

        /// Where the last pointer event in a client's protocol log lies.
        private static func lastPointerPlace(in log: String) -> (x: Double, y: Double)? {
            let line = log.split(separator: "\n").last {
                $0.contains("wl_pointer") && ($0.contains(".motion(") || $0.contains(".enter("))
            }
            guard let line, let open = line.lastIndex(of: "("), let close = line.lastIndex(of: ")")
            else { return nil }
            let numbers = line[line.index(after: open)..<close].split(separator: ",").suffix(2)
                .compactMap { Double($0.filter { !$0.isWhitespace }) }
            return numbers.count == 2 ? (numbers[0], numbers[1]) : nil
        }

        /// A kitty window titled `title`, once it is open, focused, and at rest.
        private static func openKitty(
            in session: TestSession, title: String
        ) async throws -> ControlWindow {
            _ = try Kitty.launch(in: session, title: title)
            return try await session.awaitWindow {
                $0.title == title && $0.focused && !$0.animating
            }
        }

        /// Move the pointer to `point` in logical coordinates: to the layout's
        /// top-left corner first, where it stops, then by the difference.
        private static func point(_ session: TestSession, at point: (x: Double, y: Double)) {
            session.pointer.move(dx: -10_000, dy: -10_000)
            session.pointer.move(dx: Int32(point.x.rounded()), dy: Int32(point.y.rounded()))
        }

        /// Expect the display to show the cursor at `point` on its own plane:
        /// the pixels the writeback shows and the composited frame does not lie
        /// around the pointer, a cursor image's size.
        private static func expectCursor(
            in session: TestSession, output: OutputID, at point: (x: Double, y: Double)
        ) throws {
            // Only vkms gives the display's own writeback of what it scanned.
            guard TestSession.tier == .kms else { return }
            let composited = try session.capture(output, source: .composited)
            let scanned = try session.capture(output, source: .writeback)
            var minX = Int.max
            var minY = Int.max
            var maxX = -1
            var maxY = -1
            let originX = Int(point.x.rounded())
            let originY = Int(point.y.rounded())
            for y in max(0, originY - 64)..<min(scanned.height, originY + 64) {
                for x in max(0, originX - 64)..<min(scanned.width, originX + 64)
                where !scanned.color(x: x, y: y).isNear(composited.color(x: x, y: y), tolerance: 8)
                {
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
            guard maxX >= 0 else {
                let kept = scanned.keep(named: "cursor-writeback")
                _ = composited.keep(named: "cursor-composited")
                throw TestSessionFailure(
                    "no cursor plane near \(point): the writeback matches the composited frame, kept at \(kept)"
                )
            }
            let cursor = PixelRect(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
            // The hotspot lies inside the image, whatever its shape.
            #expect(
                (minX - 2...maxX + 2).contains(originX) && (minY - 2...maxY + 2).contains(originY)
                    && cursor.width <= 64,
                "the cursor plane shows \(cursor), not a cursor at \(point)")
        }
    }
}
