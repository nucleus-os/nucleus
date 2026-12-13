import Foundation
import NucleusControlProtocol
import NucleusFoundation
import NucleusSessionTestSupport
import Testing

/// Applications the role does not install. A test of one runs on a machine
/// that has it.
private enum Application {
    static let chrome = find("google-chrome")
    static let foot = find("foot")
    static let ghostty = find("ghostty")
    static let xterm = find("xterm")
    static let vkcube = find("vkcube")
    static let fuzzel = find("fuzzel")
    static let grim = find("grim")
    static let swaylock = find("swaylock")
    /// A Qt Widgets example the distribution's `qt6-base-examples` installs.
    static let qtWidgets = ["/usr/lib/x86_64-linux-gnu/qt6/examples/widgets/tools"]
        .map { "\($0)/regularexpression/bin/regularexpression" }
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    /// `name` where a package or a user's own build installs it. A snap is
    /// left out: snapd refuses to start one outside the user's own session,
    /// so it cannot run in a test session.
    private static func find(_ name: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/usr/bin", "/usr/local/bin", "\(home)/.local/bin"]
            .map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

extension SessionTests {
    /// Applications a desktop runs beside the role's terminal, each through
    /// its own toolkit's Wayland client: what they map, draw, read from the
    /// seat and exchange with other applications.
    @MainActor
    @Suite(.kmsTier)
    struct ClientCompatibilityTests {
        /// Linux evdev key codes.
        private enum Key {
            static let leftControl: UInt16 = 29
            static let leftShift: UInt16 = 42
            static let a: UInt16 = 30
            static let c: UInt16 = 46
            static let v: UInt16 = 47
            static let enter: UInt16 = 28
            /// The letters of "nucleus".
            static let word: [UInt16] = [49, 22, 46, 38, 18, 22, 31]
        }

        /// The flat color a terminal under test draws its body in.
        private static let body = TestColor(red: 0x30, green: 0x50, blue: 0x70)

        /// A dark page whose title follows what is typed into it.
        private static let page = """
            <title>compat-chrome</title>
            <body style="background:#303030">
            <textarea autofocus oninput="document.title = this.value"></textarea>
            """

        /// Chrome maps a window, reads typed text from the seat's keyboard,
        /// and what it copies pastes into a terminal focused afterwards.
        @Test(.enabled(if: Application.chrome != nil))
        func chromeMapsReadsTheKeyboardAndCopiesToAnotherApplication() async throws {
            let chrome = try #require(Application.chrome)
            try await Self.withScratch { scratch in
                let pasted = scratch.appendingPathComponent("pasted")
                try await TestSession.run { session in
                    _ = try session.launch(
                        chrome,
                        arguments: [
                            "--ozone-platform=wayland",
                            "--user-data-dir=\(scratch.appendingPathComponent("profile").path)",
                            "--no-first-run", "--no-default-browser-check",
                            "--disable-search-engine-choice-screen", "--password-store=basic",
                            "--disable-background-networking", "--disable-component-update",
                            "--app=data:text/html;base64,"
                                + Data(Self.page.utf8).base64EncodedString(),
                        ])
                    _ = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title == "compat-chrome" && $0.focused && !$0.animating
                    }
                    for key in Key.word { session.keyboard.strike(key) }
                    _ = try await session.awaitWindow { $0.title == "nucleus" }

                    try await Self.expectCopiedWordPastes(into: pasted, in: session)
                }
            }
        }

        /// A Qt application maps a dialog that draws through shared memory,
        /// reads typed text from the seat's keyboard, and what it copies
        /// pastes into a terminal focused afterwards.
        @Test(.enabled(if: Application.qtWidgets != nil))
        func aQtApplicationReadsTheKeyboardAndCopiesToAnotherApplication() async throws {
            let qt = try #require(Application.qtWidgets)
            try await Self.withScratch { scratch in
                let pasted = scratch.appendingPathComponent("pasted")
                try await TestSession.run { session in
                    _ = try session.launch(qt, arguments: ["-platform", "wayland"])
                    _ = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title.hasPrefix("QRegularExpression") && $0.focused && !$0.animating
                    }
                    // The dialog opens with its pattern field focused and
                    // filled: the typed word replaces what it holds.
                    session.keyboard.press(Key.leftControl)
                    session.keyboard.strike(Key.a)
                    session.keyboard.release(Key.leftControl)
                    for key in Key.word { session.keyboard.strike(key) }
                    try await Self.expectCopiedWordPastes(into: pasted, in: session)
                }
            }
        }

        /// swaylock covers every output and holds the keyboard while it
        /// locks, through an output leaving, and the window beneath shows and
        /// reads the keyboard again once it unlocks.
        @Test(.enabled(if: Application.swaylock != nil))
        func swaylockHoldsTheSessionThroughAnOutputGoing() async throws {
            let swaylock = try #require(Application.swaylock)
            let curtain = TestColor(red: 0x30, green: 0x30, blue: 0x50)
            try await Self.withScratch { scratch in
                let typed = scratch.appendingPathComponent("typed")
                try await TestSession.run(connectors: 2) { session in
                    _ = try Kitty.launch(
                        in: session, title: "compat-locked",
                        command: ["sh", "-c", "cat > \(typed.path)"],
                        options: ["background=#\(Self.hex(Self.body))"])
                    let window = try await session.awaitWindow {
                        $0.title == "compat-locked" && $0.focused && !$0.animating
                    }
                    // A first window opens at the middle of its output.
                    let home = try #require(window.output)
                    try await Self.expectMiddle(of: home, shows: Self.body, in: session)

                    let locker = try session.launch(
                        swaylock,
                        arguments: [
                            "--config", "/dev/null", "--color", Self.hex(curtain),
                            "--no-unlock-indicator",
                        ])
                    for output in try session.outputs() {
                        try await Self.expectMiddle(of: output.id, shows: curtain, in: session)
                    }
                    // Nothing typed at the lock reaches the window beneath.
                    for key in Key.word { session.keyboard.strike(key) }

                    let outputs = try session.outputs()
                    let leaving = try #require(outputs.first { $0.id != home })
                    guard let connector = session.connectorNames.firstIndex(of: leaving.name)
                    else {
                        throw TestSessionFailure(
                            "\(leaving.name) names no connector of the session's")
                    }
                    try await session.unplug(connector: connector)
                    let deadline = Date().addingTimeInterval(10)
                    while try session.outputs().count > 1, Date() < deadline {
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    #expect(locker.isRunning, "swaylock left with an output: \(locker.log)")
                    try await Self.expectMiddle(of: home, shows: curtain, in: session)

                    // swaylock unlocks and leaves at this signal.
                    try locker.signal(SIGUSR1)
                    try await Self.expectMiddle(of: home, shows: Self.body, in: session)
                    for key in Key.word { session.keyboard.strike(key) }
                    session.keyboard.strike(Key.enter)
                    try await Self.expectText("nucleus\n", in: typed)
                }
            }
        }

        /// foot draws through shared memory: its body shows in its own color,
        /// and its shell reads what the seat's keyboard types.
        @Test(.enabled(if: Application.foot != nil))
        func footDrawsThroughSharedMemoryAndReadsTheKeyboard() async throws {
            let foot = try #require(Application.foot)
            try await Self.withScratch { scratch in
                let typed = scratch.appendingPathComponent("typed")
                try await TestSession.run { session in
                    _ = try session.launch(
                        foot,
                        arguments: [
                            "--config=/dev/null", "--title=compat-foot", "--app-id=compat-foot",
                            "--override=colors-dark.background=\(Self.hex(Self.body))",
                            "sh", "-c", "cat > \(typed.path)",
                        ])
                    try await Self.expectTerminal(titled: "compat-foot", in: session, reads: typed)
                }
            }
        }

        /// Ghostty, a GTK application, maps a window that shows its own color,
        /// and its shell reads what the seat's keyboard types.
        @Test(.enabled(if: Application.ghostty != nil))
        func ghosttyDrawsThroughGTKAndReadsTheKeyboard() async throws {
            let ghostty = try #require(Application.ghostty)
            try await Self.withScratch { scratch in
                let typed = scratch.appendingPathComponent("typed")
                try await TestSession.run { session in
                    _ = try session.launch(
                        ghostty,
                        arguments: [
                            "--config-default-files=false", "--gtk-single-instance=false",
                            "--confirm-close-surface=false", "--title=compat-ghostty",
                            "--background=#\(Self.hex(Self.body))",
                            "-e", "sh", "-c", "cat > \(typed.path)",
                        ])
                    try await Self.expectTerminal(
                        titled: "compat-ghostty", in: session, reads: typed)
                }
            }
        }

        /// A dark page that is one draggable block carrying the word "dropped".
        private static let draggablePage = """
            <title>compat-drag</title>
            <body style="margin:0;background:#303030">
            <div draggable="true" style="width:100vw;height:100vh"
              ondragstart="event.dataTransfer.setData('text/plain','dropped')"></div>
            """

        /// The pointer moves one logical pixel per device unit.
        private static let flatPointer = """
            {"config_version": 1, "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
            """

        /// Text dragged out of Chrome's page and dropped on Ghostty's
        /// terminal reaches the terminal's shell: a drag between two
        /// toolkits' clients.
        @Test(.enabled(if: Application.chrome != nil && Application.ghostty != nil))
        func textDraggedFromChromeDropsIntoGhostty() async throws {
            let chrome = try #require(Application.chrome)
            let ghostty = try #require(Application.ghostty)
            try await Self.withScratch { scratch in
                let typed = scratch.appendingPathComponent("typed")
                try await TestSession.run(configuration: Self.flatPointer) { session in
                    _ = try session.launch(
                        ghostty,
                        arguments: [
                            "--config-default-files=false", "--gtk-single-instance=false",
                            "--confirm-close-surface=false", "--title=compat-ghostty",
                            "--background=#\(Self.hex(Self.body))",
                            "-e", "sh", "-c", "cat > \(typed.path)",
                        ])
                    let terminal = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title == "compat-ghostty" && $0.focused && !$0.animating
                    }
                    try session.perform(.tile(.right))
                    _ = try session.launch(
                        chrome,
                        arguments: [
                            "--ozone-platform=wayland",
                            "--user-data-dir=\(scratch.appendingPathComponent("profile").path)",
                            "--no-first-run", "--no-default-browser-check",
                            "--disable-search-engine-choice-screen", "--password-store=basic",
                            "--disable-background-networking", "--disable-component-update",
                            "--app=data:text/html;base64,"
                                + Data(Self.draggablePage.utf8).base64EncodedString(),
                        ])
                    let browser = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title == "compat-drag" && $0.focused && !$0.animating
                    }
                    try session.perform(.tile(.left))
                    let source = try await session.awaitWindow(timeoutSeconds: 10) {
                        $0.id == browser.id && !$0.animating && $0.frame != browser.frame
                    }
                    let target = try await session.awaitWindow(timeoutSeconds: 10) {
                        $0.id == terminal.id && !$0.animating
                            && $0.frame.x >= source.frame.x + source.frame.width
                    }

                    let from = (
                        x: source.frame.x + source.frame.width / 2,
                        y: source.frame.y + source.frame.height / 2
                    )
                    let across = target.frame.x + target.frame.width / 2 - from.x
                    session.pointer.move(dx: -10_000, dy: -10_000)
                    session.pointer.move(dx: Int32(from.x.rounded()), dy: Int32(from.y.rounded()))
                    try await Task.sleep(for: .milliseconds(200))
                    session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
                    let steps = 40
                    for _ in 0..<steps {
                        session.pointer.move(dx: Int32((across / Double(steps)).rounded()), dy: 0)
                        try await Task.sleep(for: .milliseconds(16))
                    }
                    try await Task.sleep(for: .milliseconds(200))
                    session.pointer.release(TestSeatInputDevice.Code.buttonLeft)

                    // The shell reads the dropped word once its line ends.
                    try await Task.sleep(for: .milliseconds(300))
                    session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                    _ = try await session.awaitWindow { $0.id == terminal.id && $0.focused }
                    session.keyboard.strike(Key.enter)
                    try await Self.expectText("dropped\n", in: typed)
                }
            }
        }

        /// Chrome goes fullscreen at its own request and comes back: it fills
        /// its whole output, then its frame from before.
        @Test(.enabled(if: Application.chrome != nil))
        func chromeGoesFullscreenAtItsOwnRequestAndBack() async throws {
            let chrome = try #require(Application.chrome)
            let page = TestColor(red: 0x30, green: 0x30, blue: 0x30)
            let f11: UInt16 = 87
            try await Self.withScratch { scratch in
                try await TestSession.run { session in
                    _ = try session.launch(
                        chrome,
                        arguments: [
                            "--ozone-platform=wayland",
                            "--user-data-dir=\(scratch.appendingPathComponent("profile").path)",
                            "--no-first-run", "--no-default-browser-check",
                            "--disable-search-engine-choice-screen", "--password-store=basic",
                            "--disable-background-networking", "--disable-component-update",
                            "--app=data:text/html;base64,"
                                + Data(Self.page.utf8).base64EncodedString(),
                        ])
                    let mapped = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title == "compat-chrome" && $0.focused && !$0.animating
                    }
                    let output = try #require(
                        try session.outputs().first { $0.id == mapped.output })
                    // Chrome sizes its first window to the whole output; the
                    // desktop fits it to the work area.
                    let bottom = Double(output.y) + Double(output.height)
                    let opened = try await session.awaitWindow(timeoutSeconds: 10) {
                        $0.id == mapped.id && !$0.animating
                            && $0.frame.y + $0.frame.height <= bottom
                    }
                    try await Self.expectFilled(opened, with: page, in: session)

                    session.keyboard.strike(f11)
                    let filling = try await session.awaitWindow(timeoutSeconds: 10) {
                        $0.id == opened.id && $0.fullscreen && !$0.animating
                    }
                    #expect(
                        filling.frame.x == Double(output.x) && filling.frame.y == Double(output.y)
                            && filling.frame.width == Double(output.width)
                            && filling.frame.height == Double(output.height),
                        "fullscreen, Chrome's frame is \(filling.frame) on \(output.name)")
                    try await Self.expectFilled(filling, with: page, in: session)

                    session.keyboard.strike(f11)
                    let restored = try await session.awaitWindow(timeoutSeconds: 10) {
                        $0.id == opened.id && !$0.fullscreen && !$0.animating
                    }
                    #expect(
                        restored.frame == opened.frame,
                        "Chrome came back to \(restored.frame), not \(opened.frame)")
                    try await Self.expectFilled(restored, with: page, in: session)
                }
            }
        }

        /// fuzzel, a launcher on a layer surface, takes the keyboard from the
        /// focused window while it shows, prints the entry typed into it, and
        /// gives the keyboard back when it leaves.
        @Test(.enabled(if: Application.fuzzel != nil))
        func fuzzelTakesTheKeyboardOnALayerAndGivesItBack() async throws {
            let fuzzel = try #require(Application.fuzzel)
            let panel = TestColor(red: 0x30, green: 0x30, blue: 0x50)
            try await Self.withScratch { scratch in
                let typed = scratch.appendingPathComponent("typed")
                let chosen = scratch.appendingPathComponent("chosen")
                try await TestSession.run { session in
                    _ = try Kitty.launch(
                        in: session, title: "compat-under",
                        command: ["sh", "-c", "cat > \(typed.path)"])
                    let window = try await session.awaitWindow(timeoutSeconds: 30) {
                        $0.title == "compat-under" && $0.focused && !$0.animating
                    }
                    let output = try #require(
                        try session.outputs().first { $0.id == window.output })

                    let colors = "--background-color=\(Self.hex(panel))ff"
                    _ = try session.launch(
                        "/bin/sh",
                        arguments: [
                            "-c",
                            "printf 'alpha\\nnucleus\\n' | \(fuzzel) --config=/dev/null"
                                + " --dmenu \(colors) --lines=12 > \(chosen.path)",
                        ])
                    // The launcher shows at its output's middle, over the window.
                    let x = Int((Double(output.width) / 2 * output.scale).rounded())
                    let y = Int((Double(output.height) / 2 * output.scale).rounded())
                    let deadline = Date().addingTimeInterval(15)
                    var shown = try session.capture(output.id, source: .composited)
                        .color(x: x, y: y)
                    while !shown.isNear(panel, tolerance: 6), Date() < deadline {
                        try await Task.sleep(for: .milliseconds(50))
                        shown = try session.capture(output.id, source: .composited)
                            .color(x: x, y: y)
                    }
                    try #require(
                        shown.isNear(panel, tolerance: 6),
                        "the output's middle shows \(shown), not fuzzel's \(panel)")

                    for key in Key.word.prefix(3) { session.keyboard.strike(key) }
                    session.keyboard.strike(Key.enter)
                    try await Self.expectText("nucleus\n", in: chosen)

                    // The window under it read none of that, and reads again.
                    for key in Key.word { session.keyboard.strike(key) }
                    session.keyboard.strike(Key.enter)
                    try await Self.expectText("nucleus\n", in: typed)
                }
            }
        }

        /// grim, a screenshot tool, captures an output through the capture
        /// protocols: its image is the output's size and shows what the
        /// output shows.
        @Test(.enabled(if: Application.grim != nil))
        func grimCapturesWhatAnOutputShows() async throws {
            let grim = try #require(Application.grim)
            try await Self.withScratch { scratch in
                let image = scratch.appendingPathComponent("capture.ppm")
                try await TestSession.run { session in
                    _ = try Kitty.launch(in: session, title: "compat-captured")
                    let window = try await session.awaitWindow(timeoutSeconds: 30) {
                        $0.title == "compat-captured" && $0.focused && !$0.animating
                    }
                    let output = try #require(
                        try session.outputs().first { $0.id == window.output })
                    try await session.awaitQuiet(output.id)
                    let expected = try session.capture(output.id, source: .composited)

                    let client = try session.launch(
                        grim, arguments: ["-t", "ppm", "-o", output.name, image.path])
                    let deadline = Date().addingTimeInterval(15)
                    while client.isRunning, Date() < deadline {
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    let data = try Data(contentsOf: image)
                    let captured = try #require(
                        PortablePixmap(data), "grim wrote no pixmap: \(client.log)")
                    let size = "\(captured.width)x\(captured.height)"
                    try #require(
                        captured.width == expected.width && captured.height == expected.height,
                        "grim captured \(size) of an output of \(expected.width)x\(expected.height)"
                    )

                    // A grid across the output, the window's body among it.
                    var differing: [String] = []
                    for row in 1..<8 {
                        for column in 1..<8 {
                            let x = expected.width * column / 8
                            let y = expected.height * row / 8
                            let theirs = captured.color(x: x, y: y)
                            let ours = expected.color(x: x, y: y)
                            if !theirs.isNear(ours, tolerance: 4) {
                                differing.append("(\(x), \(y)): \(theirs) for \(ours)")
                            }
                        }
                    }
                    #expect(differing.isEmpty, "grim's image differs at \(differing)")
                }
            }
        }

        /// A binary portable pixmap of 8-bit samples, which grim writes.
        private struct PortablePixmap {
            let width: Int
            let height: Int
            private let pixels: Data

            init?(_ data: Data) {
                // "P6", width, height and the largest sample, each ended by
                // white space, then three bytes a pixel.
                var fields: [String] = []
                var index = data.startIndex
                var field = ""
                while fields.count < 4, index < data.endIndex {
                    let byte = data[index]
                    index += 1
                    if byte == 0x20 || byte == 0x0a || byte == 0x0d || byte == 0x09 {
                        if !field.isEmpty {
                            fields.append(field)
                            field = ""
                        }
                    } else {
                        field.append(Character(UnicodeScalar(byte)))
                    }
                }
                guard fields.count == 4, fields[0] == "P6", fields[3] == "255",
                    let width = Int(fields[1]), let height = Int(fields[2]),
                    data.endIndex - index == width * height * 3
                else { return nil }
                self.width = width
                self.height = height
                pixels = data[index...]
            }

            func color(x: Int, y: Int) -> TestColor {
                let offset = pixels.startIndex + (y * width + x) * 3
                return TestColor(
                    red: pixels[offset], green: pixels[offset + 1], blue: pixels[offset + 2])
            }
        }

        /// Two outputs side by side, the first at a fractional scale.
        private static let fractionalFirst = """
            {"config_version": 1,
             "outputs": [
                {"name": "@CONNECTOR-1@", "position": {"x": 0, "y": 0}, "scale": 1.5},
                {"name": "@CONNECTOR-2@"}
             ]}
            """

        /// Ghostty follows the desktop: it fills a tiled frame on an output
        /// at a fractional scale, and the other output once its own is gone.
        @Test(.enabled(if: Application.ghostty != nil))
        func ghosttyFollowsATileAFractionalScaleAndItsOutputGoing() async throws {
            let ghostty = try #require(Application.ghostty)
            try await TestSession.run(connectors: 2, configuration: Self.fractionalFirst) {
                session in
                _ = try session.launch(
                    ghostty,
                    arguments: [
                        "--config-default-files=false", "--gtk-single-instance=false",
                        "--confirm-close-surface=false", "--title=compat-ghostty",
                        "--background=#\(Self.hex(Self.body))",
                        "-e", "sh", "-c", "cat > /dev/null",
                    ])
                try await Self.expectFollowsTheDesktop(
                    titled: "compat-ghostty", shows: Self.body, in: session)
            }
        }

        /// Chrome follows the desktop the same way.
        @Test(.enabled(if: Application.chrome != nil))
        func chromeFollowsATileAFractionalScaleAndItsOutputGoing() async throws {
            let chrome = try #require(Application.chrome)
            try await Self.withScratch { scratch in
                try await TestSession.run(connectors: 2, configuration: Self.fractionalFirst) {
                    session in
                    _ = try session.launch(
                        chrome,
                        arguments: [
                            "--ozone-platform=wayland",
                            "--user-data-dir=\(scratch.appendingPathComponent("profile").path)",
                            "--no-first-run", "--no-default-browser-check",
                            "--disable-search-engine-choice-screen", "--password-store=basic",
                            "--disable-background-networking", "--disable-component-update",
                            "--app=data:text/html;base64,"
                                + Data(Self.page.utf8).base64EncodedString(),
                        ])
                    try await Self.expectFollowsTheDesktop(
                        titled: "compat-chrome",
                        shows: TestColor(red: 0x30, green: 0x30, blue: 0x30), in: session)
                }
            }
        }

        /// Expect the window titled `title`, which draws `body` to its bottom
        /// corners, to open on the session's fractional output at that
        /// output's scale, fill the left half it is tiled to, and, once that
        /// output is unplugged, fill its frame on the other at that one's scale.
        private static func expectFollowsTheDesktop(
            titled title: String, shows body: TestColor, in session: TestSession
        ) async throws {
            let outputs = try session.outputs().sorted { $0.x < $1.x }
            let fractional = try #require(outputs.first)
            let whole = try #require(outputs.last)
            try #require(fractional.scale == 1.5 && whole.id != fractional.id)

            let opened = try await session.awaitWindow(timeoutSeconds: 60) {
                $0.title == title && $0.focused && !$0.animating
                    && $0.preferredScale == fractional.scale
            }
            #expect(opened.output == fractional.id)

            try session.perform(.tile(.left))
            let half = Double(fractional.width) / 2
            let tiled = try await session.awaitWindow(timeoutSeconds: 10) {
                $0.id == opened.id && !$0.animating && $0.frame.x == Double(fractional.x)
                    && abs($0.frame.width - half) <= 1
            }
            try await expectFilled(tiled, with: body, in: session)

            guard let connector = session.connectorNames.firstIndex(of: fractional.name) else {
                throw TestSessionFailure("\(fractional.name) names no connector of the session's")
            }
            try await session.unplug(connector: connector)
            let moved = try await session.awaitWindow(timeoutSeconds: 10) {
                $0.id == opened.id && $0.output == whole.id && !$0.animating
                    && $0.preferredScale == whole.scale
            }
            try await expectFilled(moved, with: body, in: session)
        }

        /// Expect `window` to show `body` just inside both bottom corners of
        /// its frame and at its middle: it drew the size it was given.
        private static func expectFilled(
            _ window: ControlWindow, with body: TestColor, in session: TestSession
        ) async throws {
            let output = try #require(try session.outputs().first { $0.id == window.output })
            let frame = window.frame
            let inset = 16.0
            // A window may reach past its output; what shows of it is judged.
            let left = max(frame.x, Double(output.x))
            let right = min(frame.x + frame.width, Double(output.x) + Double(output.width))
            let bottom = min(frame.y + frame.height, Double(output.y) + Double(output.height))
            let points = [
                (left + inset, bottom - inset),
                (right - inset, bottom - inset),
                ((left + right) / 2, (frame.y + bottom) / 2),
            ].map {
                (
                    x: Int((($0.0 - Double(output.x)) * output.scale).rounded()),
                    y: Int((($0.1 - Double(output.y)) * output.scale).rounded())
                )
            }
            let deadline = Date().addingTimeInterval(10)
            var shown: [TestColor] = []
            repeat {
                let capture = try session.capture(output.id, source: .composited)
                guard
                    points.allSatisfy({
                        (0..<capture.width).contains($0.x) && (0..<capture.height).contains($0.y)
                    })
                else {
                    Issue.record("\(window.title)'s frame \(frame) lies off \(output.name)")
                    return
                }
                shown = points.map { capture.color(x: $0.x, y: $0.y) }
                if shown.allSatisfy({ $0.isNear(body, tolerance: 6) }) { return }
                try await Task.sleep(for: .milliseconds(50))
            } while Date() < deadline
            Issue.record(
                "\(window.title) shows \(shown) inside \(frame) on \(output.name), not \(body)")
        }

        /// xterm, an X11 client, maps through Xwayland a window that shows its
        /// own color where a native window would open, in the middle of its
        /// output, and its shell reads what the seat's keyboard types.
        @Test(.enabled(if: Application.xterm != nil))
        func xtermDrawsThroughXwaylandAndReadsTheKeyboard() async throws {
            let xterm = try #require(Application.xterm)
            try await Self.withScratch { scratch in
                let typed = scratch.appendingPathComponent("typed")
                try await TestSession.run { session in
                    _ = try session.launch(
                        xterm,
                        arguments: [
                            "-title", "compat-xterm", "-bg", "#\(Self.hex(Self.body))",
                            "-fg", "#c0c0c0", "-e", "sh", "-c", "cat > \(typed.path)",
                        ])
                    try await Self.expectTerminal(titled: "compat-xterm", in: session, reads: typed)

                    let window = try await session.awaitWindow { $0.title == "compat-xterm" }
                    let output = try #require(
                        try session.outputs().first { $0.id == window.output })
                    let middle = Double(output.x) + Double(output.width) / 2
                    #expect(
                        abs(window.frame.x + window.frame.width / 2 - middle) <= 1,
                        "xterm's window is at \(window.frame), not across its output's middle")
                }
            }
        }

        /// An X client sizes its own window, as a terminal does when its
        /// rows or its font change. The desktop's frame follows the size it
        /// then draws at.
        @Test(.enabled(if: Application.xterm != nil))
        func anXClientResizingItsOwnWindowIsFollowedByItsFrame() async throws {
            let xterm = try #require(Application.xterm)
            try await TestSession.run { session in
                // On Enter the shell asks xterm for 10 rows of 40 columns,
                // from the 24 of 80 it opens with.
                _ = try session.launch(
                    xterm,
                    arguments: [
                        "-title", "compat-xterm-resizes", "-bg", "#\(Self.hex(Self.body))",
                        "-fg", "#c0c0c0", "-xrm", "XTerm*allowWindowOps: true",
                        "-e", "sh", "-c", "read go; printf '\\033[8;10;40t'; sleep 600",
                    ])
                let opened = try await session.awaitWindow(timeoutSeconds: 60) {
                    $0.title == "compat-xterm-resizes" && $0.focused && !$0.animating
                }
                session.keyboard.strike(Key.enter)
                let deadline = Date().addingTimeInterval(10)
                var window = opened
                while window.frame.width > opened.frame.width * 0.7
                    || window.frame.height > opened.frame.height * 0.7, Date() < deadline
                {
                    try await Task.sleep(for: .milliseconds(50))
                    window = try await session.awaitWindow { $0.id == opened.id }
                }
                #expect(
                    window.frame.width <= opened.frame.width * 0.7
                        && window.frame.height <= opened.frame.height * 0.7,
                    "xterm opened at \(opened.frame); sized to 40 by 10 it is \(window.frame)")
            }
        }

        /// vkcube presents through its Vulkan driver's Wayland swapchain,
        /// which paces itself to the compositor: its window maps, and its
        /// output presents a frame at nearly every refresh while it draws.
        @Test(.enabled(if: Application.vkcube != nil))
        func vkcubePresentsThroughAVulkanSwapchainAtItsOutputsRefresh() async throws {
            let vkcube = try #require(Application.vkcube)
            try await TestSession.run { session in
                _ = try session.launch(vkcube, arguments: ["--wsi", "wayland"])
                let window = try await session.awaitWindow(timeoutSeconds: 60) {
                    $0.title == "vkcube" && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                let seconds = 2.0
                let before = try Self.frames(of: output, in: session)
                try await Task.sleep(for: .seconds(seconds))
                let after = try Self.frames(of: output, in: session)
                let presented = after.presentedFrames - before.presentedFrames
                let refreshes = seconds * 1e9 / Double(after.refreshNanoseconds)
                #expect(
                    Double(presented) >= refreshes * 0.9,
                    "vkcube's output presented \(presented) frames in \(refreshes) refreshes")
            }
        }

        /// Expect the terminal window titled `title` to show `body` at its
        /// middle, and its shell, which writes what it reads to `file`, to
        /// read the word the keyboard types.
        private static func expectTerminal(
            titled title: String, in session: TestSession, reads file: URL
        ) async throws {
            let window = try await session.awaitWindow(timeoutSeconds: 60) {
                $0.title == title && $0.focused && !$0.animating
            }
            let output = try #require(try session.outputs().first { $0.id == window.output })
            let x = Int(
                ((window.frame.x + window.frame.width / 2 - Double(output.x)) * output.scale)
                    .rounded())
            let y = Int(
                ((window.frame.y + window.frame.height / 2 - Double(output.y)) * output.scale)
                    .rounded())
            let deadline = Date().addingTimeInterval(10)
            var shown = try session.capture(output.id, source: .composited).color(x: x, y: y)
            while !shown.isNear(body, tolerance: 6), Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
                shown = try session.capture(output.id, source: .composited).color(x: x, y: y)
            }
            #expect(
                shown.isNear(body, tolerance: 6),
                "\(title) shows \(shown) at its middle, not \(body)")

            for key in Key.word { session.keyboard.strike(key) }
            session.keyboard.strike(Key.enter)
            try await expectText("nucleus\n", in: file)
        }

        /// The frame counts of `output`.
        private static func frames(
            of output: OutputID, in session: TestSession
        ) throws -> ControlOutputFrames {
            let all = try session.frames()
            return try #require(all.first { $0.output == output })
        }

        /// The focused application selects all it holds, the typed word, and
        /// copies it; expect a terminal launched afterwards, writing what it
        /// reads to `file`, to paste that word.
        private static func expectCopiedWordPastes(
            into file: URL, in session: TestSession
        ) async throws {
            session.keyboard.press(Key.leftControl)
            session.keyboard.strike(Key.a)
            session.keyboard.strike(Key.c)
            session.keyboard.release(Key.leftControl)

            _ = try Kitty.launch(
                in: session, title: "compat-paste",
                command: ["sh", "-c", "cat > \(file.path)"])
            _ = try await session.awaitWindow {
                $0.title == "compat-paste" && $0.focused && !$0.animating
            }
            session.keyboard.press(Key.leftControl)
            session.keyboard.press(Key.leftShift)
            session.keyboard.strike(Key.v)
            session.keyboard.release(Key.leftShift)
            session.keyboard.release(Key.leftControl)
            session.keyboard.strike(Key.enter)
            try await expectText("nucleus\n", in: file)
        }

        /// Expect `output` to show `color` at its middle within ten seconds.
        private static func expectMiddle(
            of output: OutputID, shows color: TestColor, in session: TestSession
        ) async throws {
            let deadline = Date().addingTimeInterval(10)
            var shown = TestColor(red: 0, green: 0, blue: 0)
            repeat {
                let capture = try session.capture(output, source: .composited)
                shown = capture.color(x: capture.width / 2, y: capture.height / 2)
                if shown.isNear(color, tolerance: 6) { return }
                try await Task.sleep(for: .milliseconds(50))
            } while Date() < deadline
            Issue.record("output \(output) shows \(shown) at its middle, not \(color)")
        }

        /// Expect `file` to hold `text` within ten seconds.
        private static func expectText(_ text: String, in file: URL) async throws {
            let deadline = Date().addingTimeInterval(10)
            var read = ""
            while Date() < deadline {
                read = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                if read == text { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(read == text, "the shell read \(read.debugDescription)")
        }

        /// `color` as the six hexadecimal digits applications take.
        private static func hex(_ color: TestColor) -> String {
            String(format: "%02x%02x%02x", color.red, color.green, color.blue)
        }

        /// Run `body` with a directory of its own, removed afterwards.
        private static func withScratch(_ body: (URL) async throws -> Void) async throws {
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("nucleus-compat-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: scratch) }
            try await body(scratch)
        }
    }
}
