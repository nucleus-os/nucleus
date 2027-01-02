import ControlProtocol
import Foundation
import BitmeadowConfig
import BitmeadowPresentation
import SessionTestSupport
import Testing

/// One program in each toolkit applications are made with, as a client of one
/// windowing system. Its window has a long page to scroll, copies an image of
/// its own color and pastes one, and asks for a word on Return. Its middle can
/// be dragged, as the word that names the program, and a word can be dropped on
/// it. The title says how far down the page is, the word and the image's color.
struct Toolkit: CustomStringConvertible {
    enum Kind: String, CaseIterable {
        case gtk
        case qt
        case chrome
        case firefox
    }

    let kind: Kind
    let system: WindowSystem

    static let installed = WindowSystem.allCases.flatMap { system in
        Kind.allCases.map { Toolkit(kind: $0, system: system) }
    }
    .filter {
        switch $0.kind {
        case .gtk: Application.gtkPython != nil
        case .qt: Application.qtQuickPython != nil
        case .chrome: Application.chrome != nil
        case .firefox: Application.firefox != nil
        }
    }

    var description: String { "\(kind.rawValue)-\(system)" }

    /// The title of the window that asks for a word, where it is one of the
    /// desktop's. A browser's is its own.
    var dialogTitle: String? {
        switch kind {
        case .gtk, .qt: "\(self)-dialog"
        case .chrome, .firefox: nil
        }
    }

    /// What a window says in its title.
    struct Report {
        let offset: Int
        let word: Substring
        let image: TestColor?

        init?(_ title: String, of toolkit: Toolkit) {
            let words = title.split(separator: " ")
            guard words.count >= 4, words[0] == toolkit.description, let offset = Int(words[1])
            else { return nil }
            self.offset = offset
            word = words[2]
            image = UInt32(words[3], radix: 16).map {
                TestColor(
                    red: UInt8(truncatingIfNeeded: $0 >> 16),
                    green: UInt8(truncatingIfNeeded: $0 >> 8), blue: UInt8(truncatingIfNeeded: $0))
            }
        }
    }

    /// Opens the program, whose image is of `color`, and returns its window
    /// once it can be used.
    @MainActor
    func open(
        copying color: TestColor = TestColor(red: 0x30, green: 0x50, blue: 0x70), scratch: URL,
        in session: TestSession
    ) async throws -> ControlWindow {
        let copies = String(format: "%02x%02x%02x", color.red, color.green, color.blue)
        switch kind {
        case .gtk:
            _ = try session.launch(
                try #require(Application.gtkPython),
                arguments: ["-c", Self.gtkProgram, description, copies], environment: system.gtk)
        case .qt:
            _ = try session.launch(
                try #require(Application.qtQuickPython),
                arguments: ["-c", Self.qtProgram, description, copies],
                environment: ["QT_QPA_PLATFORM": system == .wayland ? "wayland" : "xcb"])
        case .chrome, .firefox:
            let directory = scratch.appendingPathComponent(description)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            let page = Self.page
                .replacingOccurrences(of: "NAME", with: description)
                .replacingOccurrences(of: "COLOR", with: copies)
            try Browser(program: kind == .chrome ? .chrome : .firefox, system: system)
                .open(page, bare: true, profile: directory, in: session)
        }
        let window = try await session.awaitWindow(timeoutSeconds: 60) {
            Report($0.title, of: self) != nil && $0.focused && !$0.animating
        }
        // A browser drops input for a moment after a page opens.
        if dialogTitle == nil { try await Task.sleep(for: .seconds(1)) }
        return window
    }

    private static let gtkProgram = """
        import sys
        import gi
        gi.require_version("Gtk", "4.0")
        from gi.repository import Gdk, GLib, GObject, Gtk
        name, color = sys.argv[1], bytes.fromhex(sys.argv[2])
        class Program(Gtk.Application):
            word, image = "-", "-"
            def do_activate(self):
                self.window = Gtk.ApplicationWindow(
                    application=self, default_width=600, default_height=400)
                page = Gtk.DrawingArea(content_width=100, content_height=20000)
                page.set_draw_func(self.draw)
                scrolled = Gtk.ScrolledWindow(child=page)
                self.offset = scrolled.get_vadjustment()
                self.offset.connect("value-changed", self.say)
                keys = Gtk.EventControllerKey(propagation_phase=Gtk.PropagationPhase.CAPTURE)
                keys.connect("key-pressed", self.press)
                self.window.add_controller(keys)
                drag = Gtk.DragSource(actions=Gdk.DragAction.COPY)
                drag.connect("prepare", lambda *_: Gdk.ContentProvider.new_for_value(name))
                page.add_controller(drag)
                drop = Gtk.DropTarget.new(str, Gdk.DragAction.COPY)
                drop.connect("drop", self.drop)
                self.window.add_controller(drop)
                self.window.set_child(scrolled)
                self.say()
                self.window.present()
            def draw(self, area, context, width, height):
                context.set_source_rgb(0.2, 0.2, 0.2)
                for y in range(0, height, 80):
                    context.rectangle(0, y, width, 40)
                context.fill()
            def say(self, *_):
                self.window.set_title("%s %d %s %s" % (
                    name, round(self.offset.get_value()), self.word, self.image))
            def drop(self, _, word, x, y):
                self.word = word
                self.say()
                return True
            def press(self, _, key, code, state):
                clipboard = self.window.get_clipboard()
                if key == Gdk.KEY_Return:
                    self.ask()
                elif state & Gdk.ModifierType.CONTROL_MASK and key == Gdk.KEY_c:
                    image = Gdk.MemoryTexture.new(
                        32, 32, Gdk.MemoryFormat.R8G8B8, GLib.Bytes.new(color * 1024), 96)
                    clipboard.set_content(
                        Gdk.ContentProvider.new_for_value(GObject.Value(Gdk.Texture, image)))
                elif state & Gdk.ModifierType.CONTROL_MASK and key == Gdk.KEY_v:
                    clipboard.read_texture_async(None, self.paste)
                return True
            def paste(self, clipboard, result):
                texture = clipboard.read_texture_finish(result)
                pixels, _ = Gdk.TextureDownloader.new(texture).download_bytes()
                blue, green, red = pixels.get_data()[:3]
                self.image = "%02x%02x%02x" % (red, green, blue)
                self.say()
            def ask(self):
                dialog = Gtk.Window(title=name + "-dialog", transient_for=self.window, modal=True,
                                    default_width=240, default_height=120)
                field = Gtk.Entry(valign=Gtk.Align.CENTER)
                def answer(_):
                    self.word = field.get_text() or "-"
                    dialog.close()
                    self.say()
                field.connect("activate", answer)
                dialog.set_child(field)
                dialog.present()
                field.grab_focus()
        Program(application_id=None).run()
        """

    /// Qt Quick through Qt's C++ entry points, each called by its symbol. The
    /// page's messages ask for what only C++ has, the clipboard's images.
    private static let qtProgram = """
        import ctypes, sys
        def library(name):
            return ctypes.CDLL("libQt6%s.so.6" % name, ctypes.RTLD_GLOBAL)
        core, gui, qml, quick = map(library, ("Core", "Gui", "Qml", "Quick"))
        def made(constructor, *arguments):
            value = ctypes.create_string_buffer(512)
            constructor(value, *arguments)
            return value
        def returning(function, kind):
            function.restype = kind
            return function
        name, color = sys.argv[1], int(sys.argv[2], 16)
        arguments = (ctypes.c_char_p * 2)(b"compat-qt", None)
        count = ctypes.c_int(1)
        app = made(gui._ZN15QGuiApplicationC1ERiPPci, ctypes.byref(count), arguments, 0x060b00)
        engine = made(qml._ZN21QQmlApplicationEngineC1EP7QObject, None)
        context = ctypes.c_void_p(
            returning(qml._ZNK10QQmlEngine11rootContextEv, ctypes.c_void_p)(engine))
        def tell(image):
            key = made(core._ZN7QString8fromUtf8E14QByteArrayView, ctypes.c_longlong(6), b"pasted")
            value = made(core._ZN8QVariantC1Ei, image)
            qml._ZN11QQmlContext18setContextPropertyERK7QStringRK8QVariant(context, key, value)
        def clipboard():
            return ctypes.c_void_p(
                returning(gui._ZN15QGuiApplication9clipboardEv, ctypes.c_void_p)())
        def said(kind, _, text):
            if kind == 4:
                image = made(gui._ZN6QImageC1EiiNS_6FormatE, 32, 32, 4)
                gui._ZN6QImage4fillEj(image, ctypes.c_uint(0xff000000 | color))
                gui._ZN10QClipboard8setImageERK6QImageNS_4ModeE(clipboard(), image, 0)
            elif kind == 2:
                image = made(gui._ZNK10QClipboard5imageENS_4ModeE, clipboard(), 0)
                if gui._ZNK6QImage5widthEv(image) == 32:
                    pixel = returning(gui._ZNK6QImage5pixelEii, ctypes.c_uint)(image, 3, 3)
                    tell(pixel & 0xffffff)
        handler = ctypes.CFUNCTYPE(None, ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p)(said)
        core._Z22qInstallMessageHandlerPFv9QtMsgTypeRK18QMessageLogContextRK7QStringE(handler)
        tell(-1)
        page = '''
        import QtQuick
        Window {
            id: root
            property string word: "-"
            title: "NAME " + Math.round(page.contentY) + " " + word + " "
                + (pasted < 0 ? "-" : pasted.toString(16).padStart(6, "0"))
            visible: true; width: 600; height: 400; color: "#303030"
            Flickable {
                id: page
                anchors.fill: parent; focus: true; contentHeight: 20000
                Repeater {
                    model: 250
                    Rectangle {
                        required property int index
                        y: index * 80; width: 600; height: 40; color: "#383838"
                    }
                }
                Keys.onReturnPressed: { field.clear(); dialog.show(); dialog.requestActivate() }
                Keys.onPressed: event => {
                    if (event.matches(StandardKey.Copy)) console.info("copy")
                    else if (event.matches(StandardKey.Paste)) console.error("paste")
                }
            }
            Item {
                anchors.centerIn: parent; width: 120; height: 120
                Drag.active: pull.active; Drag.dragType: Drag.Automatic
                Drag.supportedActions: Qt.CopyAction
                Drag.mimeData: ({"text/plain": "NAME"})
                DragHandler { id: pull; target: null }
            }
            DropArea {
                anchors.fill: parent
                onDropped: drop => { root.word = drop.text; drop.accept(Qt.CopyAction) }
            }
            Window {
                id: dialog
                title: "NAME-dialog"
                transientParent: root; modality: Qt.WindowModal; flags: Qt.Dialog
                width: 240; height: 120; color: "#383838"
                TextInput {
                    id: field
                    anchors.centerIn: parent; focus: true; width: 200; color: "white"
                    Keys.onReturnPressed: { root.word = text || "-"; dialog.close() }
                }
            }
        }
        '''.replace("NAME", name).encode()
        data = made(core._ZN10QByteArrayC1EPKcx, page, ctypes.c_longlong(len(page)))
        qml._ZN21QQmlApplicationEngine8loadDataERK10QByteArrayRK4QUrl(
            engine, data, made(core._ZN4QUrlC1Ev))
        gui._ZN15QGuiApplication4execEv()
        """

    private static let page = """
        <meta charset="utf-8"><title>NAME 0 - -</title>
        <body style="margin:0; height:20000px; background:
            repeating-linear-gradient(#303030 0 40px, #383838 40px 80px)">
        <textarea autofocus style="position:fixed; opacity:0; pointer-events:none"></textarea>
        <div draggable="true" ondragstart="event.dataTransfer.setData('text/plain', 'NAME')"
            style="position:fixed; inset:0; margin:auto; width:120px; height:120px"></div>
        <script>
        let word = "-", image = "-", copied;
        const say = () => {
            document.title = ["NAME", Math.round(scrollY), word, image].join(" ");
        };
        const canvas = document.createElement("canvas");
        canvas.width = canvas.height = 32;
        const context = canvas.getContext("2d");
        context.fillStyle = "#COLOR";
        context.fillRect(0, 0, 32, 32);
        canvas.toBlob(blob => { copied = blob; });
        onscroll = say;
        onkeydown = event => {
            if (event.key === "Enter") {
                event.preventDefault();
                word = prompt("A word") || "-";
                say();
            } else if (event.ctrlKey && event.key === "c") {
                event.preventDefault();
                navigator.clipboard.write([new ClipboardItem({"image/png": copied})])
                    .catch(error => { word = error.name; say(); });
            }
        };
        document.ondragover = event => event.preventDefault();
        document.ondrop = event => {
            event.preventDefault();
            word = event.dataTransfer.getData("text/plain") || "-";
            say();
        };
        document.onpaste = async event => {
            const items = [...event.clipboardData.items];
            const item = items.find(i => i.type === "image/png");
            if (!item) { word = "no-png:" + items.map(i => i.type).join(); say(); return; }
            try {
                context.drawImage(await createImageBitmap(item.getAsFile()), 0, 0);
            } catch (error) { word = error.name; say(); return; }
            const [red, green, blue] = context.getImageData(3, 3, 1, 1).data;
            image = (0x1000000 + red * 65536 + green * 256 + blue).toString(16).slice(1);
            say();
        };
        </script>
        """
}

extension SessionTests {
    /// What applications of every toolkit do alike.
    @MainActor
    @Suite(.kmsTier)
    struct ToolkitTests {
        private enum Key {
            static let leftControl: UInt16 = 29
            static let c: UInt16 = 46
            static let v: UInt16 = 47
            static let enter: UInt16 = 28
            static let capsLock: UInt16 = 58
            static let e: UInt16 = 18
            static let x: UInt16 = 45
            /// Z on a German layout.
            static let y: UInt16 = 21
            /// "=" on a US layout and an acute accent on a German one.
            static let acute: UInt16 = 13
            /// "bitmeadow" on the keys of a US layout.
            static let word: [UInt16] = [48, 23, 20, 50, 18, 30, 32, 24, 17]
        }

        /// A dialog has the keyboard while it is open, and its window has it
        /// back with the dialog's answer.
        @Test(.enabled(if: !Toolkit.installed.isEmpty), arguments: Toolkit.installed)
        func aDialogAsksForAWord(_ toolkit: Toolkit) async throws {
            try await Self.withScratch { scratch in
                try await TestSession.run { session in
                    let window = try await toolkit.open(scratch: scratch, in: session)
                    for _ in 0..<2 {
                        session.keyboard.strike(Key.enter)
                        if let title = toolkit.dialogTitle {
                            let dialog = try await session.awaitWindow {
                                $0.title == title && $0.focused && !$0.animating
                            }
                            let (over, under) = (dialog.frame, window.frame)
                            #expect(
                                abs(over.x + over.width / 2 - under.x - under.width / 2) <= 1
                                    && abs(over.y + over.height / 2 - under.y - under.height / 2)
                                        <= 1,
                                "the dialog opens at \(over) over \(under)")
                        } else {
                            try await Task.sleep(for: .seconds(1))
                        }
                        for key in Key.word { session.keyboard.strike(key) }
                        session.keyboard.strike(Key.enter)
                        _ = try await session.awaitWindow {
                            Toolkit.Report($0.title, of: toolkit)?.word == "bitmeadow" && $0.focused
                        }

                        // Closed without a word.
                        session.keyboard.strike(Key.enter)
                        if let title = toolkit.dialogTitle {
                            _ = try await session.awaitWindow {
                                $0.title == title && $0.focused && !$0.animating
                            }
                        } else {
                            try await Task.sleep(for: .seconds(1))
                        }
                        session.keyboard.strike(Key.enter)
                        _ = try await session.awaitWindow {
                            Toolkit.Report($0.title, of: toolkit)?.word == "-" && $0.focused
                        }
                    }
                }
            }
        }

        /// Caps Lock switches between a US and a German layout, and a held key
        /// repeats twenty times a second.
        private static let layouts = """
            {"config_version": 1, "input": {"keyboard": {
             "xkb": {"layout": "us,de", "options": "grp:caps_toggle"},
             "repeat_rate": 20, "repeat_delay": 300}}}
            """

        /// A key types what its layout says, after a switch as before it, an
        /// accent joins the letter after it, and a held key repeats until it
        /// is let go.
        @Test(.enabled(if: !Toolkit.installed.isEmpty), arguments: Toolkit.installed)
        func keysTypeAsTheirLayoutSays(_ toolkit: Toolkit) async throws {
            try await Self.withScratch { scratch in
                try await TestSession.run(configuration: Self.layouts) { session in
                    _ = try await toolkit.open(scratch: scratch, in: session)
                    session.keyboard.strike(Key.enter)
                    if let title = toolkit.dialogTitle {
                        _ = try await session.awaitWindow {
                            $0.title == title && $0.focused && !$0.animating
                        }
                    } else {
                        try await Task.sleep(for: .seconds(1))
                    }
                    for key in [
                        Key.y, Key.capsLock, Key.y, Key.acute, Key.e, Key.capsLock, Key.y,
                    ] {
                        session.keyboard.strike(key)
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    let pressed = ContinuousClock.now
                    session.keyboard.press(Key.x)
                    try await Task.sleep(for: .milliseconds(1300))
                    session.keyboard.release(Key.x)
                    let held = ContinuousClock.now - pressed
                    // One that went on repeating would add to these.
                    try await Task.sleep(for: .milliseconds(500))
                    session.keyboard.strike(Key.enter)

                    var word = ""
                    _ = try await session.awaitWindow {
                        guard let report = Toolkit.Report($0.title, of: toolkit),
                            report.word != "-", $0.focused
                        else { return false }
                        word = String(report.word)
                        return true
                    }
                    #expect(word.hasPrefix("yzéyx"), "the keys typed \(word)")
                    let repeats = word.reversed().prefix { $0 == "x" }.count - 1
                    let due = Int((held - .milliseconds(300)) / .milliseconds(50))
                    #expect(
                        (due / 2...due + 2).contains(repeats),
                        "\(repeats) repeats where \(due) were due")
                }
            }
        }

        /// Without tap-to-click a brief fling can only scroll.
        private static let scrolling = """
            {"config_version": 1, "input": {
             "mouse": {"accel_profile": "flat", "accel_speed": 0},
             "touchpad": {"tap": false, "natural_scroll": true}}}
            """

        /// A page goes down and back with the wheel, follows two fingers on a
        /// touchpad and stops with them, and glides on after a flick.
        @Test(.enabled(if: !Toolkit.installed.isEmpty), arguments: Toolkit.installed)
        func aPageScrolls(_ toolkit: Toolkit) async throws {
            try await Self.withScratch { scratch in
                try await TestSession.run(configuration: Self.scrolling, surface: .touchpad) {
                    session in
                    let touchpad = try #require(session.surface)
                    let window = try await toolkit.open(scratch: scratch, in: session)
                    session.pointer.move(dx: -20_000, dy: -20_000)
                    session.pointer.move(
                        dx: Int32(window.frame.x + window.frame.width / 2),
                        dy: Int32(window.frame.y + window.frame.height / 2))

                    @MainActor func offset() throws -> Int {
                        try #require(
                            try session.windows().lazy.compactMap {
                                Toolkit.Report($0.title, of: toolkit)?.offset
                            }.first)
                    }
                    /// The offset once it has not changed for a third of a second.
                    @MainActor func rest() async throws -> Int {
                        var last = try offset()
                        var since = ContinuousClock.now
                        let deadline = since + .seconds(15)
                        while ContinuousClock.now < deadline {
                            try await Task.sleep(for: .milliseconds(15))
                            let now = try offset()
                            if now != last { (last, since) = (now, .now) }
                            if ContinuousClock.now - since > .milliseconds(350) { return last }
                        }
                        throw TestSessionFailure("the page never came to rest")
                    }

                    // An X client measures a wheel from the first notch it sees
                    // once the pointer enters, which itself moves nothing.
                    try await session.pointer.turnWheel(notches: 1)
                    let start = try await rest()
                    try await session.pointer.turnWheel(notches: 3)
                    let turned = try await rest() - start
                    // Past the top, since Qt's wheel moves by its timing too.
                    try await session.pointer.turnWheel(notches: -8)
                    let back = try await rest()

                    touchpad.touch(at: 45)
                    try await touchpad.drag(millimeters: 20, over: .milliseconds(400))
                    let dragged = try await rest()
                    touchpad.lift()
                    let lifted = try await rest()

                    let pause = try await touchpad.scroll(
                        millimeters: 30, over: .milliseconds(100))
                    let flicked = try offset()
                    let glided = try await rest()
                    #expect((60...600).contains(turned), "three notches went \(turned)")
                    #expect(abs(back) <= 2, "the wheel came back to \(back)")
                    // Each toolkit multiplies the touchpad's distance by its own
                    // factor, up to twelve.
                    #expect((100...4000).contains(dragged), "20 mm went \(dragged)")
                    #expect(abs(lifted - dragged) <= 8, "it went on from \(dragged) to \(lifted)")
                    // Qt Quick glides on a touchpad only as an X client.
                    let glides = toolkit.kind != .qt || toolkit.system != .wayland
                    #expect(
                        glided > (glides ? flicked : lifted) + 50,
                        """
                        a flick went from \(lifted) by \(flicked) to \(glided), with \
                        \(pause) between two of its reports at most
                        """)
                }
            }
        }

        /// An image copied in one toolkit pastes in every other, whichever
        /// windowing system each is on.
        @Test(.enabled(if: Toolkit.installed.count > 1))
        func anImageCopiedInOneToolkitPastesInTheOthers() async throws {
            try await Self.withScratch { scratch in
                try await TestSession.run { session in
                    var open: [(toolkit: Toolkit, window: ControlWindow, color: TestColor)] = []
                    for (index, toolkit) in Toolkit.installed.enumerated() {
                        let color = TestColor(
                            red: UInt8(0x30 + index * 8), green: UInt8(0x70 - index * 8), blue: 0x50
                        )
                        let window = try await toolkit.open(
                            copying: color, scratch: scratch, in: session)
                        open.append((toolkit, window, color))
                    }
                    @MainActor func command(_ key: UInt16, in window: ControlWindow) async throws {
                        _ = try session.client.send(.activateWindow(window.id))
                        _ = try await session.awaitWindow { $0.id == window.id && $0.focused }
                        // Qt drops keys that come before a round trip of its own
                        // after the focus.
                        try await Task.sleep(for: .milliseconds(100))
                        session.keyboard.press(Key.leftControl)
                        session.keyboard.strike(key)
                        session.keyboard.release(Key.leftControl)
                    }
                    for source in open {
                        try await command(Key.c, in: source.window)
                        try await Task.sleep(for: .milliseconds(200))
                        for target in open where target.window.id != source.window.id {
                            try await command(Key.v, in: target.window)
                            do {
                                _ = try await session.awaitWindow(timeoutSeconds: 4) {
                                    Toolkit.Report($0.title, of: target.toolkit)?.image?
                                        .isNear(source.color, tolerance: 2) ?? false
                                }
                            } catch {
                                let title = try session.windows()
                                    .first { $0.id == target.window.id }?.title
                                Issue.record(
                                    "\(source.toolkit)'s image, \(source.color), did not paste in \(target.toolkit): \(title ?? "")"
                                )
                            }
                        }
                    }
                }
            }
        }

        /// A word dragged out of one toolkit's window drops on those of the
        /// other windowing system, and from an X client's on other X clients'.
        @Test(
            .enabled(if: Toolkit.installed.count > 1),
            arguments: Toolkit.installed.map { ($0, 1.0) }
                // Browsers are too wide for half of a display this small.
                + Toolkit.installed.filter { $0.dialogTitle != nil }.map { ($0, 1.5) })
        func aWordDraggedDropsOnOtherToolkits(_ source: Toolkit, scale: Double) async throws {
            let toolkits = Toolkit.installed.filter { scale == 1 || $0.dialogTitle != nil }
            let across = toolkits.filter { $0.system != source.system }
            // GTK asks for a drop's content without the drop's time, and Qt
            // then has none for it.
            let beside =
                source.system == .wayland
                ? []
                : toolkits.filter {
                    $0.system == .x11 && $0.kind != source.kind
                        && (source.kind != .qt || $0.kind != .gtk)
                }.prefix(2)
            let configuration = """
                {"config_version": 1,
                 "outputs": [{"name": "@CONNECTOR-1@", "scale": \(scale)}],
                 "input": {"mouse": {
                    "accel_profile": "flat",
                    "accel_speed": \(TestSession.pixelPointerSpeed(at: scale))}}}
                """
            try await Self.withScratch { scratch in
                try await TestSession.run(configuration: configuration) { session in
                    /// Opens a window on one half of the display.
                    @MainActor func show(
                        _ toolkit: Toolkit, _ edge: TileDirection
                    ) async throws -> ControlWindow {
                        let window = try await toolkit.open(scratch: scratch, in: session)
                        try session.perform(.tile(edge))
                        try await Task.sleep(for: .milliseconds(100))
                        return try await session.awaitWindow {
                            $0.id == window.id && !$0.animating && $0.frame != window.frame
                        }
                    }
                    let from = try await show(source, .left).frame
                    /// Drags from the middle of the source by that many points.
                    @MainActor func drag(dx: Double, dy: Double) async throws {
                        session.pointer.move(dx: -20_000, dy: -20_000)
                        session.pointer.move(
                            dx: Int32((from.x + from.width / 2) * scale),
                            dy: Int32((from.y + from.height / 2) * scale))
                        try await Task.sleep(for: .milliseconds(200))
                        session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
                        let steps = 40.0
                        for _ in 0..<Int(steps) {
                            session.pointer.move(
                                dx: Int32(dx * scale / steps), dy: Int32(dy * scale / steps))
                            try await Task.sleep(for: .milliseconds(12))
                        }
                        // A client that has not yet answered is dropped nothing on.
                        try await Task.sleep(for: .milliseconds(600))
                        session.pointer.release(TestSeatInputDevice.Code.buttonLeft)
                    }
                    // These cover each other, so the drag finds the one raised
                    // last. Chrome finds none that opens after its first drag.
                    var open: [(toolkit: Toolkit, window: ControlWindow)] = []
                    for target in beside { open.append((target, try await show(target, .right))) }
                    // Let go off every window, or over the source's title,
                    // it drops nowhere, and the next drag is as good as any.
                    try await drag(dx: 0, dy: -from.height)
                    for target in beside + across {
                        let window: ControlWindow
                        if let known = open.first(where: { $0.toolkit.description == "\(target)" })
                        {
                            window = known.window
                            _ = try session.client.send(.activateWindow(window.id))
                            _ = try await session.awaitWindow { $0.id == window.id && $0.focused }
                        } else {
                            window = try await show(target, .right)
                        }
                        // Losing the focus leaves the source tiled.
                        let sources = try session.windows().filter { $0.frame == from }
                        #expect(sources.count == 1)
                        try await drag(
                            dx: window.frame.x + window.frame.width / 2 - from.x - from.width / 2,
                            dy: 0)
                        do {
                            _ = try await session.awaitWindow(timeoutSeconds: 4) {
                                Toolkit.Report($0.title, of: target)?.word
                                    == Substring(source.description)
                            }
                        } catch {
                            let title = try session.windows().first { $0.id == window.id }?.title
                            Issue.record(
                                "\(source)'s word did not drop on \(target): \(title ?? "")")
                            throw error
                        }
                    }
                }
            }
        }

        /// Run `body` with a directory of its own, removed afterwards.
        private static func withScratch(_ body: (URL) async throws -> Void) async throws {
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("bitmeadow-toolkit-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: scratch) }
            try await body(scratch)
        }
    }
}
