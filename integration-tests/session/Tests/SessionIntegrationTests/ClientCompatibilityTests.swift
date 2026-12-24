import Foundation
import ControlProtocol
import NucleusPresentation
import SessionTestSupport
import Testing

/// Applications the role does not install. A test of one runs on a machine
/// that has it.
enum Application {
    static let chrome = find("google-chrome")
    static let foot = find("foot")
    static let ghostty = find("ghostty")
    static let xterm = find("xterm")
    static let vkcube = find("vkcube")
    static let fuzzel = find("fuzzel")
    static let grim = find("grim")
    static let swaylock = find("swaylock")
    static let nautilus = find("nautilus")
    /// VS Code itself, not the script that hands its arguments on.
    static let code = ["/usr/share/code/code"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    /// LibreOffice, where it has its GTK interface.
    static let libreOffice =
        ["/usr/lib/libreoffice/program/libvclplug_gtk3lo.so"]
            .contains { FileManager.default.fileExists(atPath: $0) } ? find("soffice") : nil
    /// SDL's own Vulkan test program, which the distribution's
    /// `libsdl3-tests` installs: the windowing layer most native games use.
    static let sdlVulkan = ["/usr/libexec/installed-tests/SDL3/testvulkan"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    /// SDL itself, which a Python program can use.
    static let sdl = ["/usr/lib/x86_64-linux-gnu/libSDL3.so.0"]
        .first { FileManager.default.fileExists(atPath: $0) }
    /// Flatpak with a freedesktop runtime, which carries Python, installed
    /// for the user: where its installation is, and the runtime to run.
    static let flatpak: (executable: String, userDirectory: String, runtime: String)? = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let directory = "\(home)/.local/share/flatpak"
        let branches = try? FileManager.default.contentsOfDirectory(
            atPath: "\(directory)/runtime/org.freedesktop.Platform/x86_64")
        guard let flatpak = find("flatpak"), let branch = branches?.sorted().last else {
            return nil
        }
        return (flatpak, directory, "org.freedesktop.Platform//\(branch)")
    }()
    static let python = find("python3")
    /// What the machine's Python has. One process answers for all of it:
    /// Foundation hangs when the first two run at once, as the tests'
    /// conditions do.
    private static let pythonModules: (gtk: Bool, ibus: Bool) = {
        guard let python else { return (false, false) }
        let script = """
            import sys
            missing = 0
            for bit, name, version in ((1, "Gtk", "4.0"), (2, "IBus", "1.0")):
                try:
                    import gi
                    gi.require_version(name, version)
                except (ImportError, ValueError):
                    missing |= bit
            sys.exit(missing)
            """
        let check = Process()
        check.executableURL = URL(fileURLWithPath: python)
        check.arguments = ["-c", script]
        check.standardError = FileHandle.nullDevice
        guard (try? check.run()) != nil else { return (false, false) }
        check.waitUntilExit()
        guard check.terminationReason == .exit else { return (false, false) }
        return (check.terminationStatus & 1 == 0, check.terminationStatus & 2 == 0)
    }()
    /// The machine's Python, where it has GTK 4.
    static let gtkPython = pythonModules.gtk ? python : nil
    /// IBus's own panel, which is its Wayland input method, where the
    /// machine's Python can write an engine for it.
    static let ibusPanel = ["/usr/libexec/ibus-ui-gtk3"]
        .first { pythonModules.ibus && FileManager.default.isExecutableFile(atPath: $0) }
    /// The machine's Python, where it has Qt Quick, which it uses through
    /// Qt's own libraries.
    static let qtQuickPython =
        [
            "/usr/lib/x86_64-linux-gnu/libQt6Quick.so.6",
            "/usr/lib/x86_64-linux-gnu/qt6/qml/QtQuick/qmldir",
        ].allSatisfy { FileManager.default.fileExists(atPath: $0) } ? python : nil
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

    /// Whether `path` is a program itself. A distribution that ships Firefox
    /// as a snap installs a script in its place, which only starts the snap.
    fileprivate static func isProgram(_ path: String) -> Bool {
        guard let file = FileHandle(forReadingAtPath: path) else { return false }
        return (try? file.read(upToCount: 4)) == Data([0x7F, 0x45, 0x4C, 0x46])
    }

    static let firefox = find("firefox").flatMap { isProgram($0) ? $0 : nil }
}

/// The windowing system an application is a client of.
enum WindowSystem: String, CaseIterable, CustomStringConvertible {
    case wayland
    case x11

    var description: String { rawValue }

    /// What GTK reads to be its client.
    var gtk: [String: String] { ["GDK_BACKEND": rawValue] }
}

/// A web browser a page is opened in, as a client of one windowing system:
/// each program has its own client for each.
struct Browser: CustomStringConvertible {
    enum Program: String, CaseIterable {
        case chrome
        case firefox
    }

    let program: Program
    let system: WindowSystem

    static let chrome = Browser(program: .chrome, system: .wayland)
    static let installed = WindowSystem.allCases.flatMap { system in
        Program.allCases.map { Browser(program: $0, system: system) }
    }
    .filter { $0.executable != nil }

    var description: String { "\(program.rawValue)-\(system)" }

    private var executable: String? {
        switch program {
        case .chrome: Application.chrome
        case .firefox: Application.firefox
        }
    }

    /// Opens `page` with a new profile of its own in `scratch`. `bare` leaves
    /// out the tabs and toolbar where the browser has such a window.
    @MainActor @discardableResult
    func open(
        _ page: String, bare: Bool = false, profile scratch: URL, in session: TestSession
    ) throws -> TestClient {
        let executable = try #require(executable)
        let profile = scratch.appendingPathComponent("profile")
        // A page from a file may use the clipboard, and one in its address not.
        let file = scratch.appendingPathComponent("page.html")
        try page.write(to: file, atomically: true, encoding: .utf8)
        let address = file.absoluteString
        switch program {
        case .chrome:
            return try session.launch(
                executable,
                arguments: [
                    "--ozone-platform=\(system)", "--user-data-dir=\(profile.path)",
                    "--no-first-run", "--no-default-browser-check",
                    "--disable-search-engine-choice-screen", "--password-store=basic",
                    "--disable-background-networking", "--disable-component-update",
                    bare ? "--app=\(address)" : address,
                ])
        case .firefox:
            try FileManager.default.createDirectory(
                at: profile, withIntermediateDirectories: true)
            try Self.firefoxPreferences.write(
                to: profile.appendingPathComponent("user.js"), atomically: true, encoding: .utf8)
            return try session.launch(
                executable,
                arguments: ["--new-instance", "--profile", profile.path, address],
                environment: system.gtk.merging(
                    ["MOZ_ENABLE_WAYLAND": system == .wayland ? "1" : "0"]) { $1 })
        }
    }

    /// Nothing but the page: no welcome, terms, notices or background
    /// requests. A page's menus have the page's colors.
    private static let firefoxPreferences = """
        user_pref("browser.aboutwelcome.enabled", false);
        user_pref("browser.preonboarding.enabled", false);
        user_pref("termsofuse.bypassNotification", true);
        user_pref("browser.shell.checkDefaultBrowser", false);
        user_pref("browser.startup.homepage_override.mstone", "ignore");
        user_pref("datareporting.policy.dataSubmissionEnabled", false);
        user_pref("datareporting.healthreport.uploadEnabled", false);
        user_pref("network.captive-portal-service.enabled", false);
        user_pref("network.connectivity-service.enabled", false);
        user_pref("app.normandy.enabled", false);
        user_pref("browser.translations.enable", false);
        user_pref("dom.forms.select.customstyling", true);
        """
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
            static let two: UInt16 = 3
            static let escape: UInt16 = 1
            static let r: UInt16 = 19
            static let g: UInt16 = 34
            /// The letters of "nucleus".
            static let word: [UInt16] = [49, 22, 46, 38, 18, 22, 31]
        }

        /// The flat color a terminal under test draws its body in.
        private static let body = TestColor(red: 0x30, green: 0x50, blue: 0x70)

        /// A dark page whose title follows what is typed into it.
        private static let page = """
            <title>compat-page</title>
            <body style="background:#303030">
            <textarea autofocus oninput="document.title = this.value"></textarea>
            """

        /// A browser maps a window, reads typed text from the seat's keyboard,
        /// and what it copies pastes into a terminal focused afterwards.
        @Test(.enabled(if: !Browser.installed.isEmpty), arguments: Browser.installed)
        func aBrowserReadsTheKeyboardAndCopiesToAnotherApplication(_ browser: Browser)
            async throws
        {
            try await Self.withScratch { scratch in
                let pasted = scratch.appendingPathComponent("pasted")
                try await TestSession.run { session in
                    try browser.open(Self.page, bare: true, profile: scratch, in: session)
                    _ = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title.hasPrefix("compat-page") && $0.focused && !$0.animating
                    }
                    for key in Key.word { session.keyboard.strike(key) }
                    _ = try await session.awaitWindow { $0.title.hasPrefix("nucleus") }

                    try await Self.expectCopiedWordPastes(into: pasted, in: session)
                }
            }
        }

        /// A page whose square has its top left corner where the page last had
        /// the pointer.
        private static let pointerPage = """
            <title>compat-pointer</title>
            <body style="background:#303030; margin:0; overflow:hidden">
            <div id="mark" style="position:fixed; width:40px; height:40px; background:#507030"></div>
            <script>
            onpointermove = e => {
                mark.style.left = e.clientX + "px";
                mark.style.top = e.clientY + "px";
            };
            </script>
            """

        /// A client has the pointer where the display shows it, whatever
        /// margins its window's buffer has around the window.
        @Test(
            .enabled(if: !Browser.installed.isEmpty), arguments: Browser.installed,
            [1.0, 1.25, 1.5, 2.0])
        func aBrowserHasThePointerWhereItIs(_ browser: Browser, scale: Double) async throws {
            let configuration = """
                {"config_version": 1,
                 "outputs": [{"name": "@CONNECTOR-1@", "scale": \(scale)}],
                 "input": {"mouse": {
                    "accel_profile": "flat",
                    "accel_speed": \(TestSession.pixelPointerSpeed(at: scale))}}}
                """
            try await Self.withScratch { scratch in
                try await TestSession.run(configuration: configuration) { session in
                    try browser.open(Self.pointerPage, profile: scratch, in: session)
                    let window = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title.hasPrefix("compat-pointer") && $0.focused && !$0.animating
                    }
                    let output = try #require(window.output)
                    let frame = window.frame
                    let x = Int((frame.x + frame.width / 2) * scale)
                    let y = Int((frame.y + frame.height * 2 / 3) * scale)
                    session.pointer.move(dx: -20_000, dy: -20_000)
                    session.pointer.move(dx: Int32(x) - 5, dy: Int32(y))
                    let mark = TestColor(red: 0x50, green: 0x70, blue: 0x30)
                    let deadline = Date().addingTimeInterval(10)
                    var corner: (x: Int, y: Int)?
                    var last: TestCapture?
                    session.pointer.move(dx: 5, dy: 0)
                    while Date() < deadline {
                        // Firefox drops input for a moment after a page opens.
                        session.pointer.move(dx: -1, dy: 0)
                        session.pointer.move(dx: 1, dy: 0)
                        let capture = try session.capture(output, source: .composited)
                        last = capture
                        if let square = capture.bounds(of: mark), square.count > 400 {
                            corner = (square.minX, square.minY)
                            if abs(square.minX - x) <= 1, abs(square.minY - y) <= 1 { break }
                        }
                        try await Task.sleep(for: .milliseconds(60))
                    }
                    let seen = try #require(
                        corner, "\(last?.keep(named: "pointer-\(browser)-\(scale)") ?? "")")
                    #expect(
                        abs(seen.x - x) <= 1 && abs(seen.y - y) <= 1,
                        "the page has the pointer at \(seen), not (\(x), \(y))")
                }
            }
        }

        /// A page with a list whose second entry is one flat color.
        private static let menuPage = """
            <title>compat-menu</title>
            <body style="background:#303030; margin:40px">
            <select onchange="document.title = this.value"
                style="font-size:30px; width:300px; border:0; color:#507030; background:#507030">
            <option style="color:#303050; background:#303050">first</option>
            <option style="color:#704050; background:#704050">second</option>
            <option style="color:#303050; background:#303050">third</option>
            </select>
            """

        /// A menu takes the click on the entry it lands on.
        @Test(
            .enabled(if: !Browser.installed.isEmpty), arguments: Browser.installed, [1.0, 1.5])
        func aBrowserTakesAClickInAMenu(_ browser: Browser, scale: Double) async throws {
            let configuration = """
                {"config_version": 1,
                 "outputs": [{"name": "@CONNECTOR-1@", "scale": \(scale)}],
                 "input": {"mouse": {
                    "accel_profile": "flat",
                    "accel_speed": \(TestSession.pixelPointerSpeed(at: scale))}}}
                """
            try await Self.withScratch { scratch in
                try await TestSession.run(configuration: configuration) { session in
                    try browser.open(Self.menuPage, profile: scratch, in: session)
                    let window = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title.hasPrefix("compat-menu") && $0.focused && !$0.animating
                    }
                    let output = try #require(window.output)
                    for color in [
                        TestColor(red: 0x50, green: 0x70, blue: 0x30),
                        TestColor(red: 0x70, green: 0x40, blue: 0x50),
                    ] {
                        let place = try await Self.middle(of: color, on: output, in: session)
                        session.pointer.move(dx: -20_000, dy: -20_000)
                        session.pointer.move(dx: Int32(place.x), dy: Int32(place.y))
                        session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                    }
                    _ = try await session.awaitWindow { $0.title.hasPrefix("second") }
                }
            }
        }

        /// A GTK window whose button opens a menu, which it grabs the pointer
        /// for and draws a shadow around. The menu's button opens a second one
        /// beside it, and that one's entry titles the window. Each is one flat
        /// color.
        private static let gtkMenus = """
            import gi
            gi.require_version("Gtk", "4.0")
            from gi.repository import Gtk, Gdk
            css = b'''
            window { background: #303030; }
            button { background: none; border: none; box-shadow: none; border-radius: 0;
                     padding: 0; min-width: 160px; min-height: 60px; }
            .open { background: #507030; } .more { background: #704050; }
            .pick { background: #305070; }
            '''
            def button(name, action):
                made = Gtk.Button(css_classes=[name], halign=Gtk.Align.CENTER,
                                  valign=Gtk.Align.CENTER)
                made.connect("clicked", action)
                return made
            def menu(parent, child, side):
                made = Gtk.Popover(child=child, position=side)
                made.set_parent(parent)
                return made
            def started(app):
                style = Gtk.CssProvider()
                style.load_from_data(css)
                Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), style, 900)
                window = Gtk.ApplicationWindow(application=app, title="compat-gtk",
                                               default_width=500, default_height=300)
                pick = button("pick", lambda _: window.set_title("picked"))
                more = button("more", lambda _: second.popup())
                open = button("open", lambda _: first.popup())
                second = menu(more, pick, Gtk.PositionType.RIGHT)
                first = menu(open, more, Gtk.PositionType.BOTTOM)
                window.set_child(open)
                window.present()
            app = Gtk.Application()
            app.connect("activate", started)
            app.run()
            """

        /// Menus show at their own size where they were asked for, and the
        /// click on an entry reaches it, in a menu of a menu too. A click off
        /// them closes them.
        @Test(
            .enabled(if: Application.gtkPython != nil), arguments: WindowSystem.allCases,
            [1.0, 1.5])
        func gtkTakesClicksInItsMenus(_ system: WindowSystem, scale: Double) async throws {
            let python = try #require(Application.gtkPython)
            let configuration = """
                {"config_version": 1,
                 "outputs": [{"name": "@CONNECTOR-1@", "scale": \(scale)}],
                 "input": {"mouse": {
                    "accel_profile": "flat",
                    "accel_speed": \(TestSession.pixelPointerSpeed(at: scale))}}}
                """
            let open = TestColor(red: 0x50, green: 0x70, blue: 0x30)
            let more = TestColor(red: 0x70, green: 0x40, blue: 0x50)
            let pick = TestColor(red: 0x30, green: 0x50, blue: 0x70)
            try await TestSession.run(configuration: configuration) { session in
                _ = try session.launch(
                    python, arguments: ["-c", Self.gtkMenus], environment: system.gtk)
                let window = try await session.awaitWindow(timeoutSeconds: 60) {
                    $0.title == "compat-gtk" && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                @MainActor func click(_ color: TestColor) async throws {
                    let place = try await Self.middle(of: color, on: output, in: session)
                    session.pointer.move(dx: -20_000, dy: -20_000)
                    session.pointer.move(dx: Int32(place.x), dy: Int32(place.y))
                    session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                }
                try await click(open)
                _ = try await Self.middle(of: more, on: output, in: session)
                let entry = try #require(
                    try session.capture(output, source: .composited).bounds(of: more))
                // GTK draws at a whole scale alone as an X client, here 1.
                let drawn = system == .x11 ? 1 : scale
                let button = Double(entry.maxX - entry.minX + 1) / drawn
                #expect(abs(button - 160) <= 2, "the menu's button shows \(button) points wide")

                try await click(more)
                try await click(pick)
                _ = try await session.awaitWindow { $0.title == "picked" }

                // The corner of the display is off the window and its menus.
                session.pointer.move(dx: -20_000, dy: -20_000)
                session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                let deadline = Date().addingTimeInterval(5)
                var shown = true
                while shown, Date() < deadline {
                    shown =
                        try session.capture(output, source: .composited).bounds(of: more) != nil
                    try await Task.sleep(for: .milliseconds(60))
                }
                #expect(!shown, "a click off the menus leaves them open")
            }
        }

        /// A window with a text field that opens a dialog with another on
        /// Return, which closes the dialog. Each is titled what is typed in it.
        private static let gtkDialog = """
            import gi
            gi.require_version("Gtk", "4.0")
            from gi.repository import Gtk
            def field(window, action):
                made = Gtk.Entry(valign=Gtk.Align.CENTER)
                made.connect("changed", lambda e: e.get_text() and window.set_title(e.get_text()))
                made.connect("activate", action)
                window.set_child(made)
                window.present()
                made.grab_focus()
            def ask(window):
                dialog = Gtk.Window(title="compat-dialog", transient_for=window, modal=True,
                                    default_width=240, default_height=120)
                field(dialog, lambda _: dialog.close())
            def started(app):
                window = Gtk.ApplicationWindow(application=app, title="compat-parent",
                                               default_width=600, default_height=400)
                field(window, lambda _: ask(window))
            app = Gtk.Application()
            app.connect("activate", started)
            app.run()
            """

        /// A dialog opens in the middle of its window with the keyboard, and
        /// its window has the keyboard back once it closes.
        @Test(.enabled(if: Application.gtkPython != nil), arguments: WindowSystem.allCases)
        func aDialogTakesTheKeyboardAndGivesItBack(_ system: WindowSystem) async throws {
            let python = try #require(Application.gtkPython)
            try await TestSession.run { session in
                _ = try session.launch(
                    python, arguments: ["-c", Self.gtkDialog], environment: system.gtk)
                let window = try await session.awaitWindow(timeoutSeconds: 60) {
                    $0.title == "compat-parent" && $0.focused && !$0.animating
                }
                session.keyboard.strike(Key.enter)
                let dialog = try await session.awaitWindow {
                    $0.title == "compat-dialog" && $0.focused && !$0.animating
                }
                let (over, under) = (dialog.frame, window.frame)
                #expect(
                    abs(over.x + over.width / 2 - under.x - under.width / 2) <= 1
                        && abs(over.y + over.height / 2 - under.y - under.height / 2) <= 1,
                    "the dialog opens at \(over) over \(under)")

                for key in Key.word { session.keyboard.strike(key) }
                _ = try await session.awaitWindow { $0.id == dialog.id && $0.title == "nucleus" }
                session.keyboard.strike(Key.enter)
                _ = try await session.awaitWindow { $0.id == window.id && $0.focused }
                let left = try session.windows().map(\.id)
                #expect(!left.contains(dialog.id))

                for key in Key.word { session.keyboard.strike(key) }
                _ = try await session.awaitWindow { $0.id == window.id && $0.title == "nucleus" }
            }
        }

        /// A dark page with a field near its top, titled what is in it.
        private static let fieldPage = """
            <meta charset="utf-8"><title>compat-field</title>
            <body style="background:#303030; margin:60px">
            <input autofocus oninput="document.title = this.value">
            """

        /// An application with a text field, titled what is typed in it.
        enum TextField: CustomStringConvertible, CaseIterable {
            case gtk
            case chrome
            case firefox

            static let installed = allCases.filter {
                switch $0 {
                case .gtk: Application.gtkPython != nil
                case .chrome: Application.chrome != nil
                case .firefox: Application.firefox != nil
                }
            }

            var description: String {
                switch self {
                case .gtk: "gtk"
                case .chrome: "chrome"
                case .firefox: "firefox"
                }
            }

            /// Opens the field and returns its window once it can be typed in.
            @MainActor
            func open(scratch: URL, in session: TestSession) async throws -> ControlWindow {
                let title: String
                switch self {
                case .gtk:
                    title = "compat-parent"
                    _ = try session.launch(
                        try #require(Application.gtkPython),
                        arguments: ["-c", ClientCompatibilityTests.gtkDialog],
                        environment: WindowSystem.wayland.gtk)
                case .chrome, .firefox:
                    title = "compat-field"
                    try Browser(program: self == .chrome ? .chrome : .firefox, system: .wayland)
                        .open(
                            ClientCompatibilityTests.fieldPage, bare: true, profile: scratch,
                            in: session)
                }
                return try await session.awaitWindow(timeoutSeconds: 60) {
                    $0.title.hasPrefix(title) && $0.focused && !$0.animating
                }
            }
        }

        /// An engine that offers three words for the letter n, the first on
        /// a color of its own, and has no use for any other key. A digit or a
        /// click picks one. It leaves a file beside its own once it is in use.
        private static let ibusEngine = """
            import gi
            gi.require_version("IBus", "1.0")
            from gi.repository import GLib, IBus
            WORDS = ["\\u5357", "nucleus", "north"]
            class Engine(IBus.Engine):
                __gtype_name__ = "NucleusTestEngine"
                table = None
                def do_focus_in(self):
                    open(__file__ + ".focused", "w").close()
                def show(self):
                    self.table = IBus.LookupTable.new(5, 0, False, True)
                    for index, word in enumerate(WORDS):
                        text = IBus.Text.new_from_string("  " + word + "      ")
                        if index == 0:
                            text.append_attribute(IBus.AttrType.BACKGROUND, 0x507030, 0, -1)
                        self.table.append_candidate(text)
                    held = IBus.Text.new_from_string("n")
                    held.append_attribute(IBus.AttrType.UNDERLINE, 1, 0, 1)
                    self.update_preedit_text(held, 1, True)
                    self.update_lookup_table(self.table, True)
                def pick(self, index):
                    self.table = None
                    self.hide_preedit_text()
                    self.hide_lookup_table()
                    self.commit_text(IBus.Text.new_from_string(WORDS[index]))
                def do_process_key_event(self, value, code, state):
                    if state & IBus.ModifierType.RELEASE_MASK:
                        return False
                    if self.table and IBus.KEY_1 <= value <= IBus.KEY_3:
                        self.pick(value - IBus.KEY_1)
                        return True
                    if value != IBus.KEY_n or self.table:
                        return False
                    self.show()
                    return True
                def do_candidate_clicked(self, index, button, state):
                    self.pick(index)
            IBus.init()
            bus = IBus.Bus()
            factory = IBus.Factory.new(bus.get_connection())
            factory.add_engine("nucleus-test", Engine)
            bus.request_name("org.nucleus.Test", 0)
            GLib.MainLoop().run()
            """

        /// Starts IBus with the engine alone, installed in `scratch` as a
        /// package installs one.
        private static func startIBus(scratch: URL, in session: TestSession) async throws {
            let (panel, python) = (
                try #require(Application.ibusPanel), try #require(Application.python)
            )
            let engine = scratch.appendingPathComponent("engine.py")
            try ibusEngine.write(to: engine, atomically: true, encoding: .utf8)
            let components = scratch.appendingPathComponent("components")
            try FileManager.default.createDirectory(
                at: components, withIntermediateDirectories: true)
            let component = """
                <component>
                <name>org.nucleus.Test</name>
                <exec>\(python) \(engine.path)</exec>
                <engines><engine>
                <name>nucleus-test</name><longname>Test</longname>
                <language>en</language><layout>us</layout>
                </engine></engines>
                </component>
                """
            try component.write(
                to: components.appendingPathComponent("test.xml"), atomically: true,
                encoding: .utf8)
            let setting = try session.launch(
                "/usr/bin/gsettings",
                arguments: [
                    "set", "org.freedesktop.ibus.general", "preload-engines", "['nucleus-test']",
                ])
            let deadline = Date().addingTimeInterval(10)
            while setting.isRunning, Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            _ = try session.launch(
                panel,
                arguments: [
                    "--enable-wayland-im", "--exec-daemon", "--daemon-args",
                    "--xim --panel disable",
                ],
                environment: [
                    "IBUS_COMPONENT_PATH": "\(components.path):/usr/share/ibus/component"
                ])
        }

        /// A real input method takes the keys it wants and hands on the rest,
        /// and its candidates show under the text, where a click picks one.
        @Test(
            .enabled(if: Application.ibusPanel != nil && !TextField.installed.isEmpty),
            arguments: TextField.installed)
        func anInputMethodOffersCandidatesAtTheText(_ field: TextField) async throws {
            let first = TestColor(red: 0x50, green: 0x70, blue: 0x30)
            let configuration = """
                {"config_version": 1,
                 "input": {"mouse": {
                    "accel_profile": "flat",
                    "accel_speed": \(TestSession.pixelPointerSpeed(at: 1))}}}
                """
            try await Self.withScratch { scratch in
                try await TestSession.run(configuration: configuration) { session in
                    try await Self.startIBus(scratch: scratch, in: session)
                    let window = try await field.open(scratch: scratch, in: session)
                    let output = try #require(window.output)
                    let focused = scratch.appendingPathComponent("engine.py.focused").path
                    let deadline = Date().addingTimeInterval(10)
                    while !FileManager.default.fileExists(atPath: focused) {
                        guard Date() < deadline else {
                            throw TestSessionFailure("the engine never had the text field")
                        }
                        try await Task.sleep(for: .milliseconds(20))
                    }

                    // u, handed on. n, then the second word.
                    session.keyboard.strike(Key.word[1])
                    _ = try await session.awaitWindow { $0.title.hasPrefix("u") }
                    session.keyboard.strike(Key.word[0])
                    let place = try await Self.middle(of: first, on: output, in: session)
                    session.keyboard.strike(Key.two)
                    _ = try await session.awaitWindow { $0.title.hasPrefix("unucleus") }

                    session.keyboard.strike(Key.word[0])
                    let next = try await Self.middle(of: first, on: output, in: session)
                    #expect(next.x > place.x, "the candidates do not follow the text")
                    session.pointer.move(dx: -20_000, dy: -20_000)
                    session.pointer.move(dx: Int32(next.x), dy: Int32(next.y))
                    session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                    _ = try await session.awaitWindow { $0.title.hasPrefix("unucleus\u{5357}") }
                    #expect(try session.windows().contains { $0.id == window.id && $0.focused })
                }
            }
        }

        /// An SDL window that takes the pointer as a game does: R looks around
        /// with it and G keeps it in the window. Its title has its mode, how far
        /// the mouse went and where the pointer is.
        private static let sdlPointer = """
            import ctypes, sys, time
            sdl = ctypes.CDLL("libSDL3.so.0")
            sdl.SDL_CreateWindow.restype = ctypes.c_void_p
            sdl.SDL_CreateRenderer.restype = ctypes.c_void_p
            sdl.SDL_Init.restype = sdl.SDL_PollEvent.restype = ctypes.c_bool
            name = sys.argv[1]
            assert sdl.SDL_Init(0x20)
            window = ctypes.c_void_p(sdl.SDL_CreateWindow(name.encode(), 600, 400, 0))
            renderer = ctypes.c_void_p(sdl.SDL_CreateRenderer(window, None))
            event = ctypes.create_string_buffer(128)
            mode, far, at = "free", [0.0, 0.0], (0.0, 0.0)
            while True:
                while sdl.SDL_PollEvent(event):
                    kind = ctypes.c_uint32.from_buffer(event).value
                    if kind == 0x100:
                        sys.exit()
                    elif kind == 0x400:
                        x, y, dx, dy = (ctypes.c_float * 4).from_buffer(event, 28)
                        at = (x, y)
                        far[0] += dx
                        far[1] += dy
                    elif kind == 0x300:
                        key = ctypes.c_uint32.from_buffer(event, 24).value
                        wanted = {21: "look", 10: "keep"}.get(key, mode)
                        mode = "free" if wanted == mode else wanted
                        sdl.SDL_SetWindowRelativeMouseMode(window, mode == "look")
                        sdl.SDL_SetWindowMouseGrab(window, mode == "keep")
                        far = [0.0, 0.0]
                title = "%s %s %d %d %d %d" % (name, mode, *far, *at)
                sdl.SDL_SetWindowTitle(window, title.encode())
                sdl.SDL_SetRenderDrawColor(renderer, 48, 48, 48, 255)
                sdl.SDL_RenderClear(renderer)
                sdl.SDL_RenderPresent(renderer)
                time.sleep(0.008)
            """

        /// What an SDL window says in its title.
        private struct PointerReport {
            let mode: Substring
            /// How far the mouse went, and where the pointer is.
            let (farX, farY, x, y): (Int, Int, Int, Int)

            init?(_ title: String, of name: String) {
                let words = title.split(separator: " ")
                let numbers = words.dropFirst(2).compactMap { Int($0) }
                guard words.first == name[...], numbers.count == 4 else { return nil }
                mode = words[1]
                (farX, farY, x, y) = (numbers[0], numbers[1], numbers[2], numbers[3])
            }
        }

        /// The pointer moves one point per device unit.
        private static let pointConfiguration = """
            {"config_version": 1,
             "input": {"mouse": {
                "accel_profile": "flat",
                "accel_speed": \(TestSession.pixelPointerSpeed(at: 1))}}}
            """

        /// A game has the mouse without end while it looks around, the pointer
        /// kept in its window when it asks for that, and neither once another
        /// window is in use.
        @Test(
            .enabled(if: Application.sdl != nil && Application.python != nil),
            arguments: WindowSystem.allCases)
        func anSDLProgramTakesThePointer(_ system: WindowSystem) async throws {
            let python = try #require(Application.python)
            try await TestSession.run(configuration: Self.pointConfiguration) { session in
                @MainActor func open(_ name: String) async throws -> ControlWindow {
                    _ = try session.launch(
                        python, arguments: ["-c", Self.sdlPointer, name],
                        environment: ["SDL_VIDEO_DRIVER": system.rawValue])
                    return try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title.hasPrefix(name) && $0.focused && !$0.animating
                    }
                }
                @MainActor @discardableResult
                func report(
                    _ name: String, _ matching: (PointerReport) -> Bool
                ) async throws -> PointerReport {
                    let window = try await session.awaitWindow(timeoutSeconds: 10) {
                        PointerReport($0.title, of: name).map(matching) ?? false
                    }
                    return try #require(PointerReport(window.title, of: name))
                }
                let window = try await open("one")
                session.pointer.move(dx: -20_000, dy: -20_000)
                session.pointer.move(
                    dx: Int32(window.frame.x + window.frame.width / 2),
                    dy: Int32(window.frame.y + window.frame.height / 2))
                try await report("one") { $0.x > 250 && $0.x < 350 }

                // Much farther than the display is wide.
                session.keyboard.strike(Key.r)
                try await report("one") { $0.mode == "look" }
                for _ in 0..<20 {
                    session.pointer.move(dx: 300, dy: 100)
                    try await Task.sleep(for: .milliseconds(10))
                }
                try await report("one") { $0.farX == 6000 && $0.farY == 2000 }
                // SDL counts a place in the window as it goes, by now the last
                // one, and has the pointer appear there.
                session.pointer.move(dx: -299, dy: -199)
                let counted = try await report("one") { $0.farX == 5701 }
                session.keyboard.strike(Key.r)
                try await report("one") { $0.mode == "free" }
                session.pointer.move(dx: 4, dy: 0)
                let after = try await report("one") { $0.mode == "free" && $0.x != counted.x }
                #expect(
                    abs(after.x - counted.x - 4) <= 1 && abs(after.y - counted.y) <= 1,
                    "the pointer went from \(counted) to \(after)")

                session.keyboard.strike(Key.g)
                try await report("one") { $0.mode == "keep" }
                session.pointer.move(dx: -20_000, dy: -20_000)
                try await report("one") { $0.x == 0 && $0.y == 0 }
                session.pointer.move(dx: 20_000, dy: 20_000)
                try await report("one") { $0.x == 599 && $0.y == 399 }
                session.keyboard.strike(Key.g)
                try await report("one") { $0.mode == "free" }

                // Another window takes the keyboard, and the pointer is free.
                session.keyboard.strike(Key.r)
                try await report("one") { $0.mode == "look" }
                let other = try await open("two")
                session.pointer.move(dx: -20_000, dy: -20_000)
                session.pointer.move(
                    dx: Int32(other.frame.x + 100), dy: Int32(other.frame.y + 200))
                try await report("two") { abs($0.x - 100) <= 2 }
            }
        }

        /// A page that takes the pointer at a click, as a game in a browser does.
        private static let lockPage = """
            <title>compat-lock free 0</title>
            <body style="background:#303030; margin:0; height:100vh">
            <script>
            let far = 0;
            const say = () => {
                const mode = document.pointerLockElement ? "look" : "free";
                document.title = "compat-lock " + mode + " " + far;
            };
            document.onpointerlockchange = say;
            onclick = () => document.body.requestPointerLock();
            onmousemove = e => {
                if (document.pointerLockElement) far += e.movementX;
                say();
            };
            </script>
            """

        /// A page has the mouse without end once it took the pointer, until
        /// Escape.
        @Test(.enabled(if: !Browser.installed.isEmpty), arguments: Browser.installed)
        func aBrowserGivesAPageThePointer(_ browser: Browser) async throws {
            try await Self.withScratch { scratch in
                try await TestSession.run(configuration: Self.pointConfiguration) { session in
                    @MainActor func report(
                        _ matching: (_ mode: Substring, _ far: Int) -> Bool
                    ) async throws {
                        _ = try await session.awaitWindow(timeoutSeconds: 15) {
                            let words = $0.title.split(separator: " ")
                            guard words.count > 2, words[0] == "compat-lock",
                                let far = Int(words[2])
                            else { return false }
                            return matching(words[1], far)
                        }
                    }
                    try browser.open(Self.lockPage, bare: true, profile: scratch, in: session)
                    let window = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title.hasPrefix("compat-lock") && $0.focused && !$0.animating
                    }
                    session.pointer.move(dx: -20_000, dy: -20_000)
                    session.pointer.move(
                        dx: Int32(window.frame.x + window.frame.width / 2),
                        dy: Int32(window.frame.y + window.frame.height / 2))
                    // A browser drops input for a moment after a page opens.
                    try await Task.sleep(for: .seconds(1))
                    session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                    try await report { mode, _ in mode == "look" }
                    // Chrome under X puts the pointer back in the middle when it
                    // nears the window's edge, and Xwayland holds it only from
                    // then on, so it has to get there in more than one step.
                    for _ in 0..<80 {
                        session.pointer.move(dx: 50, dy: 0)
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    try await report { _, far in far > 3000 }
                    session.keyboard.strike(Key.escape)
                    try await report { mode, _ in mode == "free" }
                }
            }
        }

        /// The middle of what `output` shows in `color`, once it stays put.
        private static func middle(
            of color: TestColor, on output: OutputID, in session: TestSession
        ) async throws -> (x: Int, y: Int) {
            let deadline = Date().addingTimeInterval(10)
            var previous: (x: Int, y: Int)?
            var last: TestCapture?
            while Date() < deadline {
                let capture = try session.capture(output, source: .composited)
                last = capture
                // The edge of a letter elsewhere can come near the color.
                if let area = capture.bounds(of: color, tolerance: 1), area.count > 400 {
                    let middle = (x: (area.minX + area.maxX) / 2, y: (area.minY + area.maxY) / 2)
                    if let previous, previous == middle { return middle }
                    previous = middle
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw TestSessionFailure(
                "\(color) never showed: \(last?.keep(named: "menu-\(color)") ?? "")")
        }

        /// Dragging a window's only tab hides the window for the drag, and
        /// letting go where nothing takes it shows the window again on the
        /// same surface.
        @Test(.enabled(if: Application.chrome != nil))
        func chromeShowsItsWindowAgainAfterItsOnlyTabIsDragged() async throws {
            let configuration = """
                {"config_version": 1,
                 "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
                """
            try await Self.withScratch { scratch in
                try await TestSession.run(configuration: configuration) { session in
                    let client = try Browser.chrome.open(
                        Self.page, profile: scratch, in: session)
                    let window = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title.hasPrefix("compat-page") && $0.focused && !$0.animating
                    }
                    // On the tab's title, left of its close button.
                    session.pointer.move(dx: -10_000, dy: -10_000)
                    session.pointer.move(
                        dx: Int32(window.frame.x) + 100, dy: Int32(window.frame.y) + 49)
                    session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
                    let deadline = ContinuousClock.now + .seconds(10)
                    var taken = false
                    while !taken, ContinuousClock.now < deadline {
                        session.pointer.move(dx: 1, dy: 1)
                        try await Task.sleep(for: .milliseconds(16))
                        taken = try !session.windows().contains { $0.id == window.id }
                    }
                    #expect(taken, "the drag did not take the window")
                    session.pointer.release(TestSeatInputDevice.Code.buttonLeft)
                    _ = try await session.awaitWindow {
                        $0.title.hasPrefix("compat-page") && !$0.animating
                    }
                    #expect(client.isRunning)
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

        /// foot scrolls by moving its image within a pool it declares at 512
        /// MiB, mostly holes, and across a resize it holds the old pool and
        /// the new one. After 20,000 lines and three resizes it still shows
        /// its color and reads the keyboard.
        @Test(.enabled(if: Application.foot != nil))
        func footScrollsAndResizesThroughItsSparsePools() async throws {
            let foot = try #require(Application.foot)
            try await Self.withScratch { scratch in
                let typed = scratch.appendingPathComponent("typed")
                try await TestSession.run { session in
                    let client = try session.launch(
                        foot,
                        arguments: [
                            "--config=/dev/null", "--title=compat-foot", "--app-id=compat-foot",
                            "--override=colors-dark.background=\(Self.hex(Self.body))",
                            "sh", "-c", "seq 1 20000; cat > \(typed.path)",
                        ])
                    let opened = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title == "compat-foot" && $0.focused && !$0.animating
                    }
                    let output = try #require(
                        try session.outputs().first { $0.id == opened.output })
                    for left in [true, false, true] {
                        try session.perform(left ? .tile(.left) : .tile(.right))
                        _ = try await session.awaitWindow(timeoutSeconds: 10) {
                            $0.id == opened.id && !$0.animating
                                && ($0.frame.x == Double(output.x)) == left
                                && $0.frame.height > opened.frame.height
                        }
                    }
                    #expect(client.isRunning, "foot left: \(client.log.suffix(400))")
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
                    try Browser.chrome.open(
                        Self.draggablePage, bare: true, profile: scratch, in: session)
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

        /// A browser goes fullscreen at its own request and comes back: it
        /// fills its whole output, then its frame from before.
        @Test(.enabled(if: !Browser.installed.isEmpty), arguments: Browser.installed)
        func aBrowserGoesFullscreenAtItsOwnRequestAndBack(_ browser: Browser) async throws {
            let page = TestColor(red: 0x30, green: 0x30, blue: 0x30)
            let f11: UInt16 = 87
            try await Self.withScratch { scratch in
                try await TestSession.run { session in
                    try browser.open(Self.page, bare: true, profile: scratch, in: session)
                    let mapped = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title.hasPrefix("compat-page") && $0.focused && !$0.animating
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
                    let whole = ControlRect(
                        x: Double(output.x), y: Double(output.y), width: Double(output.width),
                        height: Double(output.height))
                    let filling = try await session.awaitWindow(timeoutSeconds: 10) {
                        $0.id == opened.id && $0.fullscreen && !$0.animating && $0.frame == whole
                    }
                    try await Self.expectFilled(filling, with: page, in: session)

                    session.keyboard.strike(f11)
                    let restored = try await session.awaitWindow(timeoutSeconds: 10) {
                        $0.id == opened.id && !$0.fullscreen && !$0.animating
                            && $0.frame == opened.frame && $0.maximized == opened.maximized
                    }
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

        /// Two outputs side by side, the first at a fractional scale and wide
        /// enough that a browser, which is at least 500 points wide, fits a
        /// half of it.
        private static let fractionalFirst = """
            {"config_version": 1,
             "outputs": [
                {"name": "@CONNECTOR-1@", "position": {"x": 0, "y": 0}, "scale": 1.5,
                 "mode": {"width": 1920, "height": 1080, "refresh": 60, "custom": true}},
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

        /// A browser follows the desktop the same way.
        @Test(.enabled(if: !Browser.installed.isEmpty), arguments: Browser.installed)
        func aBrowserFollowsATileAFractionalScaleAndItsOutputGoing(_ browser: Browser)
            async throws
        {
            try await Self.withScratch { scratch in
                try await TestSession.run(connectors: 2, configuration: Self.fractionalFirst) {
                    session in
                    try browser.open(Self.page, bare: true, profile: scratch, in: session)
                    try await Self.expectFollowsTheDesktop(
                        titled: "compat-page",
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
                $0.title.hasPrefix(title) && $0.focused && !$0.animating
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
                try await Self.expectPresenting(on: output, in: session, "vkcube")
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

        /// An SDL program is a game's window: it presents through a Vulkan
        /// swapchain at its output's refresh, goes fullscreen at its own
        /// request, and after it is minimized and brought back it is
        /// fullscreen and presenting again.
        @Test(.enabled(if: Application.sdlVulkan != nil))
        func anSDLProgramGoesFullscreenAndResumesAfterItIsMinimized() async throws {
            let program = try #require(Application.sdlVulkan)
            let leftAlt: UInt16 = 56
            try await TestSession.run { session in
                _ = try session.launch(
                    program,
                    arguments: ["--video", "wayland", "--title", "compat-sdl", "--vsync"])
                let window = try await session.awaitWindow(timeoutSeconds: 60) {
                    $0.title == "compat-sdl" && $0.focused && !$0.animating
                }
                let output = try #require(try session.outputs().first { $0.id == window.output })
                try await Self.expectPresenting(on: output.id, in: session, "windowed")

                // SDL's test programs toggle fullscreen on Alt+Enter.
                session.keyboard.press(leftAlt)
                session.keyboard.strike(Key.enter)
                session.keyboard.release(leftAlt)
                let filling = try await session.awaitWindow(timeoutSeconds: 10) {
                    $0.id == window.id && $0.fullscreen && !$0.animating
                }
                #expect(
                    filling.frame.x == Double(output.x) && filling.frame.y == Double(output.y)
                        && filling.frame.width == Double(output.width)
                        && filling.frame.height == Double(output.height),
                    "fullscreen, the program's frame is \(filling.frame) on \(output.name)")
                try await Self.expectPresenting(on: output.id, in: session, "fullscreen")

                try session.perform(.minimizeWindow)
                _ = try await session.awaitWindow(timeoutSeconds: 10) {
                    $0.id == window.id && $0.minimized && !$0.animating
                }
                _ = try session.client.send(.activateWindow(window.id))
                let resumed = try await session.awaitWindow(timeoutSeconds: 10) {
                    $0.id == window.id && !$0.minimized && $0.focused && !$0.animating
                }
                #expect(resumed.fullscreen, "brought back, the program is no longer fullscreen")
                try await Self.expectPresenting(on: output.id, in: session, "resumed")
            }
        }

        /// Flatpak gives a sandboxed application its display through a
        /// security context. Such a client sees the globals an application
        /// needs and none of the privileged ones, cannot bind one by the name
        /// an unconfined client learned, and leaves later unconfined clients
        /// unrestricted.
        @Test(.enabled(if: Application.flatpak != nil && Application.python != nil))
        func aFlatpakSandboxSeesNoPrivilegedGlobals() async throws {
            let flatpak = try #require(Application.flatpak)
            let python = try #require(Application.python)
            try await TestSession.run { session in
                func unconfined() async throws -> Registry {
                    try await Self.registry(
                        of: try session.launch(python, arguments: ["-c", Self.registryScript]))
                }
                let before = try await unconfined()
                let privileged = before.globals.filter {
                    Self.privilegedInterfaces.contains($0.interface)
                }
                let capture = try #require(
                    privileged.first { $0.interface == "zwlr_screencopy_manager_v1" },
                    "an unconfined client sees \(before.globals.map(\.interface))")

                let sandboxed = try await Self.registry(
                    of: try session.launch(
                        flatpak.executable,
                        arguments: [
                            "run", "--socket=wayland", "--command=python3", flatpak.runtime,
                            "-c", Self.registryScript,
                            "\(capture.name)", capture.interface, "\(capture.version)",
                        ],
                        environment: ["FLATPAK_USER_DIR": flatpak.userDirectory]))
                let seen = Set(sandboxed.globals.map(\.interface))
                #expect(
                    seen.isDisjoint(with: Self.privilegedInterfaces),
                    "the sandbox sees \(seen.intersection(Self.privilegedInterfaces))")
                #expect(
                    seen.isSuperset(of: ["wl_compositor", "wl_shm", "wl_seat", "xdg_wm_base"]),
                    "the sandbox sees only \(seen.sorted())")
                #expect(
                    sandboxed.bind?.hasPrefix("error") == true,
                    "a bind of \(capture.interface) answered \(sandboxed.bind ?? "nothing")")

                let after = try await unconfined()
                #expect(
                    Set(after.globals.map(\.interface)) == Set(before.globals.map(\.interface)),
                    "afterwards an unconfined client sees \(after.globals.map(\.interface))")
            }
        }

        /// The globals a confined client must not reach: those that capture
        /// the screen, read the clipboard unasked, list or manage other
        /// clients' windows, workspaces and outputs, take over text input,
        /// stand in for the X server, or confine further clients.
        private static let privilegedInterfaces: Set<String> = [
            "ext_data_control_manager_v1", "zwlr_data_control_manager_v1",
            "zwlr_screencopy_manager_v1", "ext_image_copy_capture_manager_v1",
            "ext_output_image_capture_source_manager_v1",
            "ext_foreign_toplevel_image_capture_source_manager_v1",
            "zwlr_foreign_toplevel_manager_v1", "ext_foreign_toplevel_list_v1",
            "ext_workspace_manager_v1", "zwlr_gamma_control_manager_v1",
            "zwlr_output_manager_v1", "zwlr_output_power_manager_v1",
            "zwp_input_method_manager_v2", "xwayland_shell_v1",
            "wp_security_context_manager_v1",
        ]

        /// What a client's registry advertised, and how the display answered
        /// its attempt to bind one global.
        private struct Registry {
            var globals: [(name: UInt32, interface: String, version: UInt32)] = []
            var bind: String?
        }

        /// Lists the display's globals, one `global <name> <interface>
        /// <version>` a line. Given a name, an interface and a version it
        /// then binds that global and prints `bind error <code>` or `bind
        /// accepted`. It speaks the wire itself: the runtime carries Python
        /// and no Wayland client library for it.
        private static let registryScript = """
            import os, socket, struct, sys
            path = os.environ["WAYLAND_DISPLAY"]
            if not path.startswith("/"):
                path = os.path.join(os.environ["XDG_RUNTIME_DIR"], path)
            display = socket.socket(socket.AF_UNIX)
            display.settimeout(10)
            display.connect(path)
            def request(target, opcode, body):
                display.sendall(struct.pack("<IHH", target, opcode, 8 + len(body)) + body)
            def events():
                pending = b""
                while True:
                    while len(pending) >= 8:
                        target, opcode, size = struct.unpack_from("<IHH", pending)
                        if len(pending) < size:
                            break
                        yield target, opcode, pending[8:size]
                        pending = pending[size:]
                    data = display.recv(65536)
                    if not data:
                        return
                    pending += data
            request(1, 1, struct.pack("<I", 2))
            request(1, 0, struct.pack("<I", 3))
            for target, opcode, body in events():
                if target == 2 and opcode == 0:
                    name, length = struct.unpack_from("<II", body)
                    interface = body[8:8 + length - 1].decode()
                    version = struct.unpack_from("<I", body, 8 + (length + 3) // 4 * 4)[0]
                    print("global", name, interface, version, flush=True)
                elif target == 3:
                    break
            if len(sys.argv) == 4:
                interface = sys.argv[2].encode() + b"\\0"
                padded = interface + b"\\0" * (-len(interface) % 4)
                request(2, 0, struct.pack("<II", int(sys.argv[1]), len(interface)) + padded
                    + struct.pack("<II", int(sys.argv[3]), 4))
                request(1, 0, struct.pack("<I", 5))
                answer = "bind closed"
                for target, opcode, body in events():
                    if target == 1 and opcode == 0:
                        answer = "bind error %d" % struct.unpack_from("<I", body, 4)[0]
                        break
                    if target == 5:
                        answer = "bind accepted"
                        break
                print(answer, flush=True)
            """

        /// The registry `client`, running `registryScript`, printed before it
        /// exited.
        private static func registry(of client: TestClient) async throws -> Registry {
            let deadline = Date().addingTimeInterval(60)
            while client.isRunning, Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            var registry = Registry()
            for line in client.log.split(separator: "\n") {
                let words = line.split(separator: " ")
                if words.count == 4, words[0] == "global", let name = UInt32(words[1]),
                    let version = UInt32(words[3])
                {
                    registry.globals.append((name, String(words[2]), version))
                } else if words.first == "bind" {
                    registry.bind = words.dropFirst().joined(separator: " ")
                }
            }
            try #require(
                !client.isRunning && !registry.globals.isEmpty,
                "\(client.executable) listed no globals: \(client.log.suffix(1500))")
            return registry
        }

        /// Expect `output` to present at nine in ten of its refreshes over
        /// two seconds, as it does while a client draws every frame.
        private static func expectPresenting(
            on output: OutputID, in session: TestSession, _ label: String
        ) async throws {
            let seconds = 2.0
            let before = try frames(of: output, in: session)
            try await Task.sleep(for: .seconds(seconds))
            let after = try frames(of: output, in: session)
            let presented = after.presentedFrames - before.presentedFrames
            let refreshes = seconds * 1e9 / Double(after.refreshNanoseconds)
            #expect(
                Double(presented) >= refreshes * 0.9,
                "\(label): the output presented \(presented) frames in \(refreshes) refreshes")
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
