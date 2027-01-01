import ControlProtocol
import Foundation
import BitmeadowPresentation
import SessionTestSupport
import Testing

extension SessionTests {
    /// X clients on displays at fractional scales: they draw at the pixels of
    /// the display with the largest one.
    @MainActor
    @Suite(.kmsTier)
    struct XwaylandScaleTests {
        private typealias Pattern = XPatternClient.Pattern

        private static func configuration(_ scales: [Double]) -> String {
            let outputs = scales.enumerated().map {
                "{\"name\": \"@CONNECTOR-\($0.offset + 1)@\", \"scale\": \($0.element)}"
            }
            return """
                {"config_version": 1,
                 "outputs": [\(outputs.joined(separator: ", "))],
                 "input": {"mouse": {
                    "accel_profile": "flat",
                    "accel_speed": \(TestSession.pixelPointerSpeed(at: scales[0]))}}}
                """
        }

        /// Every X pixel shows as one pixel of the display, in a window and
        /// in the menu on it, and stays so as the window is dragged and
        /// resized. The X server knows where the desktop put the window, and
        /// where the pointer is.
        @Test(arguments: [1.25, 1.5, 1.75])
        func everyXPixelIsAPixelOfTheDisplay(scale: Double) async throws {
            try await TestSession.run(configuration: Self.configuration([scale])) { session in
                let client = try await XPatternClient(session)
                let id = try client.open(
                    "x-pattern", at: XPlace(x: 0, y: 0, width: 401, height: 251),
                    pattern: .window)
                let opened = try await session.awaitWindow {
                    $0.title == "x-pattern" && $0.focused && !$0.animating
                }
                let output = try #require(opened.output)
                #expect(abs(opened.frame.width - 401 / scale) < 0.01, "\(opened.frame)")
                try await Self.expectFontDPI(Int((96 * scale).rounded()), in: client)
                try await Self.expectShown(id, .window, by: client, on: output, in: session)

                // A menu sits on the window's own pixels, and follows its
                // client when it moves.
                let parent = try client.place(of: id)
                let menu = try client.open(
                    "x-menu",
                    at: XPlace(x: parent.x + 33, y: parent.y + 21, width: 151, height: 87),
                    pattern: .popup, overrideRedirect: true)
                try await Self.expectShown(menu, .popup, by: client, on: output, in: session)
                try client.move(menu, x: parent.x + 90, y: parent.y + 64)
                try await Self.expectShown(menu, .popup, by: client, on: output, in: session)
                #expect(try client.place(of: menu).x == parent.x + 90)
                try client.close(menu)

                // Dragged by its title bar.
                Self.point(session, x: parent.x + 200, y: parent.y - 12)
                session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
                for _ in 0..<7 {
                    session.pointer.move(dx: -13, dy: 11)
                    try await Task.sleep(for: .milliseconds(16))
                }
                session.pointer.release(TestSeatInputDevice.Code.buttonLeft)
                var dragged = parent
                dragged.x -= 91
                dragged.y += 77
                try await Self.expect(dragged, of: id, by: client, slack: 1)
                try await Self.expectShown(id, .window, by: client, on: output, in: session)

                // Its menus open where it is now.
                let place = try client.place(of: id)
                let second = try client.open(
                    "x-menu",
                    at: XPlace(x: place.x + 40, y: place.y + 40, width: 99, height: 61),
                    pattern: .popup, overrideRedirect: true)
                try await Self.expectShown(second, .popup, by: client, on: output, in: session)
                try client.close(second)

                // The pointer is where the X server says.
                Self.point(session, x: place.x + 107, y: place.y + 93)
                try await Self.expectPointer(x: place.x + 107, y: place.y + 93, in: client)

                // Resized by its right edge, then by its left.
                try await Self.drag(session, from: place.x + place.width, place.y + 120, by: 61)
                var resized = place
                resized.width += 61
                try await Self.expect(resized, of: id, by: client, slack: 2)
                try await Self.expectShown(id, .window, by: client, on: output, in: session)

                let wide = try client.place(of: id)
                try await Self.drag(session, from: wide.x - 1, wide.y + 120, by: 45)
                resized = wide
                resized.x += 45
                resized.width -= 45
                try await Self.expect(resized, of: id, by: client, slack: 2)
                let narrow = try client.place(of: id)
                #expect(
                    narrow.x + narrow.width == wide.x + wide.width, "the far edge moved: \(narrow)")
                try await Self.expectShown(id, .window, by: client, on: output, in: session)
            }
        }

        /// Fullscreen and maximized, an X window ends on the display's own
        /// last pixels.
        @Test(arguments: [1.25, 1.75])
        func aMaximizedXWindowEndsOnTheDisplaysLastPixel(scale: Double) async throws {
            try await TestSession.run(configuration: Self.configuration([scale])) { session in
                let client = try await XPatternClient(session)
                let id = try client.open(
                    "x-tiled", at: XPlace(x: 0, y: 0, width: 401, height: 251), pattern: .window)
                let opened = try await session.awaitWindow {
                    $0.title == "x-tiled" && $0.focused && !$0.animating
                }
                let output = try #require(opened.output)
                let place = try client.place(of: id)
                Self.point(session, x: place.x + 200, y: place.y - 12)
                session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                _ = try await session.awaitWindow { $0.id == opened.id && $0.maximized }
                // The menu bar above casts a shadow on its first rows.
                try await Self.expectShown(
                    id, .window, by: client, on: output, belowRow: 80, in: session)
                let filled = try client.place(of: id)
                let width = try session.capture(output, source: .composited).width
                #expect(filled.x == 0 && filled.width == width, "\(filled) on \(width) pixels")
            }
        }

        /// Beside a display at 1.75, one at 1.25 shows X windows drawn for the
        /// other, resampled once. When the larger goes, X clients draw for
        /// the smaller.
        @Test func xClientsFollowTheLargestScale() async throws {
            let coarse = Pattern(
                first: Pattern.window.first, second: Pattern.window.second, cell: 16)
            try await TestSession.run(
                connectors: 2, configuration: Self.configuration([1.25, 1.75])
            ) { session in
                let outputs = try session.outputs()
                let small = try #require(outputs.first { $0.scale == 1.25 })
                let large = try #require(outputs.first { $0.scale == 1.75 })
                let client = try await XPatternClient(session)
                try await Self.expectFontDPI(168, in: client)

                @MainActor func origin(_ output: ControlOutput) -> (x: Int, y: Int) {
                    (
                        Int((Double(output.x) * 1.75).rounded()),
                        Int((Double(output.y) * 1.75).rounded())
                    )
                }
                // The client's own place keeps each on its display.
                let onLarge = try client.open(
                    "x-on-large",
                    at: XPlace(
                        x: origin(large).x + 90, y: origin(large).y + 210, width: 333, height: 177),
                    pattern: .window, overrideRedirect: true)
                try await Self.expectShown(
                    onLarge, .window, by: client, on: large.id, origin: origin(large), in: session)

                let place = XPlace(
                    x: origin(small).x + 105, y: origin(small).y + 210, width: 336, height: 224)
                let onSmall = try client.open(
                    "x-on-small", at: place, pattern: coarse, overrideRedirect: true)
                try await Self.expectResampled(
                    place, coarse, by: 1.25 / 1.75, origin: origin(small), on: small.id,
                    in: session)

                // Between the displays and back, drawn once for both.
                try client.move(onSmall, x: origin(large).x + 105, y: origin(large).y + 420)
                try await Self.expectShown(
                    onSmall, coarse, by: client, on: large.id, origin: origin(large), in: session)
                try client.move(onSmall, x: place.x, y: place.y)
                try await Self.expectResampled(
                    place, coarse, by: 1.25 / 1.75, origin: origin(small), on: small.id,
                    in: session)
                try client.close(onSmall)
                try client.close(onLarge)

                let managed = try client.open(
                    "x-managed", at: XPlace(x: 0, y: 0, width: 350, height: 210),
                    pattern: .window)
                let opened = try await session.awaitWindow {
                    $0.title == "x-managed" && !$0.animating
                }
                #expect(abs(opened.frame.width - 200) < 0.01, "\(opened.frame)")

                // Dragged onto the larger, it takes its menus along.
                try #require(opened.output == small.id && small.x == 0 && large.x > 0)
                let start = try client.place(of: managed)
                Self.point(
                    session, x: Int(Double(start.x + 175) * 1.25 / 1.75),
                    y: Int(Double(start.y - 12) * 1.25 / 1.75))
                session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
                let target = Double(large.x) + 60
                for _ in 0..<200 {
                    let frame = try session.windows().first { $0.id == opened.id }?.frame
                    if let frame, frame.x > target { break }
                    session.pointer.move(dx: 15, dy: 1)
                    try await Task.sleep(for: .milliseconds(16))
                }
                session.pointer.release(TestSeatInputDevice.Code.buttonLeft)
                _ = try await session.awaitWindow {
                    $0.id == opened.id && $0.output == large.id && !$0.animating
                }
                try await Self.expectShown(
                    managed, .window, by: client, on: large.id, origin: origin(large), in: session)
                let parent = try client.place(of: managed)
                let menu = try client.open(
                    "x-menu",
                    at: XPlace(x: parent.x + 31, y: parent.y + 27, width: 121, height: 83),
                    pattern: .popup, overrideRedirect: true)
                try await Self.expectShown(
                    menu, .popup, by: client, on: large.id, origin: origin(large), in: session)
                try client.close(menu)

                let connector = try #require(session.connectorNames.firstIndex(of: large.name))
                try await session.unplug(connector: connector)
                let moved = try await session.awaitWindow {
                    $0.id == opened.id && $0.output == small.id && !$0.animating
                }
                // The same size in points is fewer pixels.
                try await Self.expectSize(250, 150, of: managed, by: client)
                #expect(abs(moved.frame.width - 200) < 0.01, "\(moved.frame)")
                try await Self.expectFontDPI(120, in: client)
                try await Self.expectShown(
                    managed, .window, by: client, on: small.id, in: session)

                let now = try client.place(of: managed)
                Self.point(session, x: now.x + 71, y: now.y + 53)
                try await Self.expectPointer(x: now.x + 71, y: now.y + 53, in: client)
            }
        }

        /// A toolkit's text is the same size to the eye whether it runs as an
        /// X client or a Wayland one.
        @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
        func toolkitTextIsTheSameSizeUnderX() async throws {
            let script = """
                import sys, gi
                gi.require_version('Gtk', '3.0')
                from gi.repository import Gtk
                window = Gtk.Window(title=sys.argv[1])
                window.set_default_size(420, 160)
                label = Gtk.Label()
                label.set_markup('<span face="Sans" size="40000" foreground="#40a0a0">HHHH</span>')
                window.add(label)
                style = Gtk.CssProvider()
                style.load_from_data(b'window { background: #203040; }')
                window.get_style_context().add_provider(style, 800)
                window.show_all()
                Gtk.main()
                """
            try await TestSession.run(configuration: Self.configuration([1.5])) { session in
                var heights: [String: Int] = [:]
                var widths: [String: Int] = [:]
                for backend in ["wayland", "x11"] {
                    let title = "gtk-\(backend)"
                    let toolkit = try session.launch(
                        "/usr/bin/python3", arguments: ["-c", script, title],
                        environment: ["GDK_BACKEND": backend])
                    let window = try await session.awaitWindow(timeoutSeconds: 30) {
                        $0.title == title && $0.focused && !$0.animating
                    }
                    let output = try #require(window.output)
                    try await session.awaitQuiet(output)
                    // The menu bar's selected window is 15 steps away.
                    let text = try #require(
                        try session.capture(output, source: .composited).bounds(
                            of: TestColor(red: 0x40, green: 0xA0, blue: 0xA0), tolerance: 10),
                        "\(title) shows no text")
                    heights[backend] = text.maxY - text.minY + 1
                    widths[backend] = text.maxX - text.minX + 1
                    try toolkit.signal(SIGKILL)
                    let deadline = Date().addingTimeInterval(10)
                    while try session.windows().contains(where: { $0.title == title }),
                        Date() < deadline
                    { try await Task.sleep(for: .milliseconds(50)) }
                }
                let height = try #require(heights["wayland"])
                let width = try #require(widths["wayland"])
                #expect(height > 30)
                #expect(abs(heights["x11", default: 0] - height) <= 2, "\(heights)")
                #expect(abs(widths["x11", default: 0] - width) <= 6, "\(widths)")
            }
        }

        // MARK: - expectations

        /// Expect the display to show `window` where the X server has it, each
        /// pixel of its pattern on one of its own. `origin` is the display's
        /// corner in X pixels.
        private static func expectShown(
            _ window: UInt32, _ pattern: Pattern, by client: XPatternClient, on output: OutputID,
            origin: (x: Int, y: Int) = (0, 0), belowRow first: Int = 0, in session: TestSession
        ) async throws {
            var wrong = ""
            var last: TestCapture?
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                let place = try client.place(of: window)
                let shown = try session.capture(output, source: .composited)
                last = shown
                wrong = ""
                var count = 0
                for y in min(first, place.height)..<place.height {
                    for x in 0..<place.width {
                        if isCorner(x, y, of: place) { continue }
                        let at = (x: place.x - origin.x + x, y: place.y - origin.y + y)
                        guard at.x >= 0, at.y >= 0, at.x < shown.width, at.y < shown.height
                        else { continue }
                        count += 1
                        let color = shown.color(x: at.x, y: at.y)
                        let expected = pattern.color(x: x, y: y)
                        if wrong.isEmpty, !color.isNear(expected, tolerance: 2) {
                            wrong = "(\(x), \(y)) of \(place) shows \(color), not \(expected)"
                        }
                    }
                }
                if count == 0 { wrong = "\(place) is off the display" }
                if wrong.isEmpty { return }
                try await Task.sleep(for: .milliseconds(60))
            }
            Issue.record("\(wrong); \(last?.keep(named: "x-pattern-\(window)") ?? "")")
        }

        /// Whether a pixel of a window lies where the desktop may round it off.
        private static func isCorner(_ x: Int, _ y: Int, of place: XPlace) -> Bool {
            let inset = 24
            return (x < inset || x >= place.width - inset)
                && (y < inset || y >= place.height - inset)
        }

        /// Expect `place`'s pattern on the display at `ratio` of its size,
        /// sampled once from the X pixels: flat inside each cell, and no wider
        /// than one sample's reach where two cells meet.
        private static func expectResampled(
            _ place: XPlace, _ pattern: Pattern, by ratio: Double, origin: (x: Int, y: Int),
            on output: OutputID, in session: TestSession
        ) async throws {
            var wrong = ""
            var last: TestCapture?
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                let shown = try session.capture(output, source: .composited)
                last = shown
                wrong = ""
                let left = Double(place.x - origin.x) * ratio
                let top = Double(place.y - origin.y) * ratio
                let columns = Int(left.rounded(.up))..<Int((left + Double(place.width) * ratio))
                let rows = Int(top.rounded(.up))..<Int((top + Double(place.height) * ratio))
                for y in rows where wrong.isEmpty {
                    for x in columns {
                        // The X pixels one linear sample here can blend.
                        let u = (Double(x) + 0.5 - left) / ratio
                        let v = (Double(y) + 0.5 - top) / ratio
                        func cell(_ at: Double, _ reach: Double) -> Int {
                            Int(((at + reach) / Double(pattern.cell)).rounded(.down))
                        }
                        guard !isCorner(Int(u), Int(v), of: place),
                            cell(u, -1) == cell(u, 1), cell(v, -1) == cell(v, 1)
                        else { continue }
                        let expected =
                            (cell(u, 0) + cell(v, 0)).isMultiple(of: 2)
                            ? pattern.first : pattern.second
                        let color = shown.color(x: x, y: y)
                        if !color.isNear(expected, tolerance: 2) {
                            wrong = "(\(x), \(y)) shows \(color), not \(expected)"
                            break
                        }
                    }
                }
                if wrong.isEmpty { return }
                try await Task.sleep(for: .milliseconds(60))
            }
            Issue.record("\(wrong); \(last?.keep(named: "x-resampled") ?? "")")
        }

        private static func expect(
            _ place: XPlace, of window: UInt32, by client: XPatternClient, slack: Int
        ) async throws {
            var found = try client.place(of: window)
            func near() -> Bool {
                abs(found.x - place.x) <= slack && abs(found.y - place.y) <= slack
                    && abs(found.width - place.width) <= slack
                    && abs(found.height - place.height) <= slack
            }
            let deadline = Date().addingTimeInterval(5)
            while !near(), Date() < deadline {
                try await Task.sleep(for: .milliseconds(30))
                found = try client.place(of: window)
            }
            #expect(near(), "the X server has the window at \(found), not \(place)")
        }

        private static func expectSize(
            _ width: Int, _ height: Int, of window: UInt32, by client: XPatternClient
        ) async throws {
            var found = try client.place(of: window)
            let deadline = Date().addingTimeInterval(5)
            while (found.width, found.height) != (width, height), Date() < deadline {
                try await Task.sleep(for: .milliseconds(30))
                found = try client.place(of: window)
            }
            #expect((found.width, found.height) == (width, height))
        }

        private static func expectFontDPI(_ dpi: Int, in client: XPatternClient) async throws {
            let deadline = Date().addingTimeInterval(5)
            while try client.fontDPI() != dpi, Date() < deadline {
                try await Task.sleep(for: .milliseconds(30))
            }
            #expect(try client.fontDPI() == dpi)
        }

        private static func expectPointer(
            x: Int, y: Int, in client: XPatternClient
        ) async throws {
            var found = try client.pointer()
            let deadline = Date().addingTimeInterval(3)
            while abs(found.x - x) > 1 || abs(found.y - y) > 1, Date() < deadline {
                try await Task.sleep(for: .milliseconds(30))
                found = try client.pointer()
            }
            #expect(
                abs(found.x - x) <= 1 && abs(found.y - y) <= 1,
                "the X server has the pointer at \(found), not (\(x), \(y))")
        }

        /// Move the pointer to a pixel of the display it is on. A device unit
        /// is one pixel.
        private static func point(_ session: TestSession, x: Int, y: Int) {
            session.pointer.move(dx: -10_000, dy: -10_000)
            session.pointer.move(dx: Int32(x), dy: Int32(y))
        }

        private static func drag(
            _ session: TestSession, from x: Int, _ y: Int, by distance: Int
        ) async throws {
            point(session, x: x, y: y)
            session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
            for _ in 0..<distance {
                session.pointer.move(dx: 1, dy: 0)
                try await Task.sleep(for: .milliseconds(4))
            }
            session.pointer.release(TestSeatInputDevice.Code.buttonLeft)
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
