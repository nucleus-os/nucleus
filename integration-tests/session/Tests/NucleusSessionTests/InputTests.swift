import Foundation
import NucleusControlProtocol
import NucleusFoundation
import NucleusSessionTestSupport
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
            /// The letters of "nucleus".
            static let word: [UInt16] = [49, 22, 46, 38, 18, 22, 31]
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
                let half = Double(output.width) / output.scale / 2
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
                .appendingPathComponent("nucleus-typed-\(UUID().uuidString)")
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
                    if typed == "nucleus\n" { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(typed == "nucleus\n", "kitty's shell read \(typed.debugDescription)")
            }
        }

        @Test func aTitlebarDragMovesTheWindowAndTheCursorPlaneFollows() async throws {
            try await TestSession.run(configuration: Self.configuration) { session in
                let window = try await Self.openKitty(in: session, title: "input-drag")
                let output = try #require(window.output)
                let grab = (x: window.frame.x + window.frame.width / 2, y: window.frame.y + 14)
                // An idle output presents nothing; moving only the pointer,
                // within the titlebar so its image stays, presents a frame.
                Self.point(session, at: (x: grab.x - 3, y: grab.y))
                try await Task.sleep(for: .milliseconds(200))
                let recorder = TestEventRecorder(session.client)
                try await recorder.awaitWatching()
                try await Task.sleep(for: .milliseconds(300))
                let idle = recorder.events.filter {
                    $0.kind == .framePresented && $0.output == output
                }
                #expect(idle.isEmpty, "the idle output presented \(idle.count) frames")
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
