import ControlProtocol
import Foundation
import NucleusPresentation
import SessionTestSupport
import Testing

extension SessionTests {
    /// The cursor on the display's own plane, at every scale: 24 points wide,
    /// its hot spot on the pixel the pointer is in.
    @MainActor
    @Suite(.kmsTier)
    struct CursorScaleTests {
        /// A theme whose cursors are squares of one color for each size, so a
        /// picture tells which size of which theme it came from. The hot spot
        /// is a third across and a sixth down.
        @MainActor
        private struct Theme {
            let name: String
            /// The red of every size.
            let red: UInt8

            static let sizes = [24, 30, 36, 42, 48]

            func color(_ size: Int) -> TestColor {
                TestColor(red: red, green: UInt8(40 + size * 2), blue: 70)
            }

            func install(in session: TestSession) throws {
                let cursors = session.iconsDirectory.appendingPathComponent("\(name)/cursors")
                try FileManager.default.createDirectory(
                    at: cursors, withIntermediateDirectories: true)
                for shape in ["default", "left_ptr"] {
                    try file.write(to: cursors.appendingPathComponent(shape))
                }
            }

            /// The XCursor file that holds every size.
            private var file: Data {
                var words: [UInt32] = [0x7275_6358, 16, 0x0001_0000, UInt32(Self.sizes.count)]
                var position = 16 + Self.sizes.count * 12
                for size in Self.sizes {
                    words += [0xFFFD_0002, UInt32(size), UInt32(position)]
                    position += 36 + size * size * 4
                }
                for size in Self.sizes {
                    let side = UInt32(size)
                    words += [36, 0xFFFD_0002, side, 1, side, side, side / 3, side / 6, 0]
                    words += [UInt32](repeating: argb(color(size)), count: size * size)
                }
                return Data(
                    words.flatMap { word in
                        (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }
                    })
            }
        }

        private static func argb(_ color: TestColor) -> UInt32 {
            0xFF00_0000 | UInt32(color.red) << 16 | UInt32(color.green) << 8 | UInt32(color.blue)
        }

        private static let first = Theme(name: "nucleus-test-first", red: 170)
        private static let second = Theme(name: "nucleus-test-second", red: 90)

        /// The session starts with the system's theme: a test's own are
        /// installed once it runs.
        private static func configuration(_ scales: [Double], theme: Theme? = nil) -> String {
            let outputs = scales.enumerated().map {
                "{\"name\": \"@CONNECTOR-\($0.offset + 1)@\", \"scale\": \($0.element)}"
            }
            return """
                {"config_version": 1,
                 "outputs": [\(outputs.joined(separator: ", "))],
                 "shell": {"cursor_theme": "\(theme?.name ?? "default")"},
                 "input": {"mouse": {
                    "accel_profile": "flat",
                    "accel_speed": \(TestSession.pixelPointerSpeed(at: scales[0]))}}}
                """
        }

        /// A square cursor in a display's pixels, part of which may be off it.
        private struct Square {
            var x: Int
            var y: Int
            var side: Int
            var color: TestColor
        }

        /// The theme's cursor with the pointer in the pixel `x`, `y`.
        private static func themed(_ theme: Theme, scale: Double, x: Int, y: Int) -> Square {
            let side = Int((24 * scale).rounded())
            return Square(x: x - side / 3, y: y - side / 6, side: side, color: theme.color(side))
        }

        /// Move the pointer to a pixel of the first display.
        private static func point(_ session: TestSession, x: Int, y: Int) {
            session.pointer.move(dx: -20_000, dy: -20_000)
            session.pointer.move(dx: Int32(x), dy: Int32(y))
        }

        /// What of `shown` is not `below` with `cursor` over it, looking a few
        /// pixels around the cursor too.
        private static func difference(
            _ shown: TestCapture, _ below: TestCapture, with cursor: Square
        ) -> String? {
            guard shown.width == below.width, shown.height == below.height else {
                return "\(shown.width)x\(shown.height) for \(below.width)x\(below.height)"
            }
            let margin = 24
            let columns =
                max(
                    0, cursor.x - margin)..<min(
                    shown.width, cursor.x + cursor.side + margin)
            let rows =
                max(
                    0, cursor.y - margin)..<min(
                    shown.height, cursor.y + cursor.side + margin)
            for y in rows {
                for x in columns {
                    let inside =
                        x >= cursor.x && x < cursor.x + cursor.side && y >= cursor.y
                        && y < cursor.y + cursor.side
                    let expected = inside ? cursor.color : below.color(x: x, y: y)
                    let color = shown.color(x: x, y: y)
                    if !color.isNear(expected, tolerance: 3) {
                        return "(\(x), \(y)) shows \(color), not \(expected), for \(cursor)"
                    }
                }
            }
            return nil
        }

        /// Expect the display to show exactly `cursor` over its frame, which
        /// holds none.
        private static func expectShown(
            _ cursor: Square, on output: OutputID, in session: TestSession, _ what: String
        ) async throws {
            var wrong: String?
            var last: TestCapture?
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                let shown = try session.capture(output, source: .writeback)
                last = shown
                wrong = difference(
                    shown, try session.capture(output, source: .composited), with: cursor)
                if wrong == nil { return }
                try await Task.sleep(for: .milliseconds(60))
            }
            Issue.record("\(what): \(wrong ?? ""); \(last?.keep(named: "cursor-\(what)") ?? "")")
        }

        /// The theme's cursor and a client's own are 24 points at every
        /// scale. A screenshot has the cursor on the pixels the display does,
        /// or not at all.
        @Test(arguments: [1, 1.25, 1.5, 1.75, 2])
        func theCursorIsTheSameSizeInPoints(scale: Double) async throws {
            try await TestSession.run(configuration: Self.configuration([scale])) { session in
                try Self.second.install(in: session)
                try Self.first.install(in: session)
                let output = try #require(try session.outputs().first)
                let panel = try LayerPanel(session, color: 0xFF20_2830)
                try session.configure(Self.configuration([scale], theme: Self.second))
                let place = (x: 211, y: 157)
                Self.point(session, x: place.x, y: place.y)
                try await Self.expectShown(
                    Self.themed(Self.second, scale: scale, x: place.x, y: place.y),
                    on: output.id, in: session, "second theme")

                try session.configure(Self.configuration([scale], theme: Self.first))
                let cursor = Self.themed(Self.first, scale: scale, x: place.x, y: place.y)
                try await Self.expectShown(cursor, on: output.id, in: session, "first theme")

                let below = try session.capture(output.id, source: .composited)
                let with = try panel.screenshot(withCursor: true)
                let wrong = Self.difference(with, below, with: cursor)
                #expect(wrong == nil, "a screenshot with the cursor")
                let without = try panel.screenshot(withCursor: false)
                var nothing = cursor
                nothing.side = 0
                let left = Self.difference(without, below, with: nothing)
                #expect(left == nil, "a screenshot without the cursor")

                // Regions of the screen are its own pixels, between the
                // boundaries nearest their edges.
                for (x, y, width, height) in [(3, 5, 101, 67), (101, 67, 57, 33), (11, 301, 3, 1)] {
                    let part = try panel.screenshot(
                        withCursor: false, region: (x, y, width, height))
                    func pixel(_ point: Int) -> Int { Int((Double(point) * scale).rounded()) }
                    let size = (pixel(x + width) - pixel(x), pixel(y + height) - pixel(y))
                    try #require((part.width, part.height) == size, "\(part.width)x\(part.height)")
                    let differs = (0..<part.height).contains { row in
                        (0..<part.width).contains { column in
                            part.color(x: column, y: row)
                                != without.color(x: pixel(x) + column, y: pixel(y) + row)
                        }
                    }
                    #expect(!differs, "a screenshot of \(width)x\(height) at \(x), \(y)")
                }

                // A client's own, drawn at two pixels to a point.
                try panel.takePointer()
                let over = (x: 60, y: below.height - 60)
                Self.point(session, x: over.x, y: over.y)
                // Kept as drawn where it is within an eighth of its size.
                let side = scale == 1.75 ? 48 : Int(24 * scale)
                let hot = (x: Double(side) * 6 / 24, y: Double(side) * 3 / 24)
                for (density, color) in [
                    (LayerPanel.Density.bufferScale, TestColor(red: 60, green: 150, blue: 150)),
                    (.viewport, TestColor(red: 150, green: 150, blue: 60)),
                ] {
                    try panel.showCursor(
                        Self.argb(color), side: 48, scale: 2, hotSpot: (6, 3), by: density)
                    try await Self.expectShown(
                        Square(
                            x: over.x - Int(hot.x.rounded()), y: over.y - Int(hot.y.rounded()),
                            side: side, color: color),
                        on: output.id, in: session, "client cursor by \(density)")
                }
            }
        }

        /// A cursor across two displays is drawn for each, and a display whose
        /// scale changes shows it at the new size.
        @Test func theCursorCrossesDisplaysAndFollowsAScaleChange() async throws {
            try await TestSession.run(
                connectors: 2, configuration: Self.configuration([1, 1.5])
            ) { session in
                try Self.first.install(in: session)
                try session.configure(Self.configuration([1, 1.5], theme: Self.first))
                let outputs = try session.outputs()
                let left = try #require(outputs.first { $0.scale == 1 })
                let right = try #require(outputs.first { $0.scale == 1.5 })
                try #require(left.x == 0 && left.y == 0 && right.y == 0)
                let width = try session.capture(left.id, source: .composited).width
                try #require(Int(right.x) == width)

                // A hundred points past the seam, however many pixels each
                // display has to a point: the same motion goes as far on both.
                Self.point(session, x: width - 100, y: 200)
                try await Self.expectShown(
                    Self.themed(Self.first, scale: 1, x: width - 100, y: 200), on: left.id,
                    in: session, "before the seam")
                for _ in 0..<2 { session.pointer.move(dx: 100, dy: 0) }
                try await Self.expectShown(
                    Self.themed(Self.first, scale: 1.5, x: 150, y: 300), on: right.id,
                    in: session, "past the seam")
                session.pointer.move(dx: 100, dy: 0)
                try await Self.expectShown(
                    Self.themed(Self.first, scale: 1.5, x: 300, y: 300), on: right.id,
                    in: session, "further past the seam")

                // Three points short of the seam, where the tip is on the left
                // display and most of the cursor on the right.
                Self.point(session, x: width - 3, y: 200)
                try await Self.expectShown(
                    Self.themed(Self.first, scale: 1, x: width - 3, y: 200), on: left.id,
                    in: session, "left of the seam")
                try await Self.expectShown(
                    Self.themed(Self.first, scale: 1.5, x: -5, y: 300), on: right.id,
                    in: session, "right of the seam")

                // The pointer moves while the scale changes.
                try session.configure(Self.configuration([1, 2], theme: Self.first))
                for _ in 0..<60 {
                    session.pointer.move(dx: 1, dy: 0)
                    session.pointer.move(dx: -1, dy: 0)
                    try await Task.sleep(for: .milliseconds(8))
                }
                try await Self.expectShown(
                    Self.themed(Self.first, scale: 2, x: -6, y: 400), on: right.id, in: session,
                    "after the scale change")
                try await Self.expectShown(
                    Self.themed(Self.first, scale: 1, x: width - 3, y: 200), on: left.id,
                    in: session, "beside the scale change")
            }
        }
    }
}
