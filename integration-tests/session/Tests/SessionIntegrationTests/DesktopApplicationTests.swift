import ControlProtocol
import Foundation
import SessionTestSupport
import Testing

/// An editor people write in, as a client of one windowing system, with a
/// profile of its own.
struct Editor: CustomStringConvertible {
    enum Program: String, CaseIterable {
        case code
        case writer
    }

    let program: Program
    let system: WindowSystem

    static let installed = WindowSystem.allCases.flatMap { system in
        Program.allCases.map { Editor(program: $0, system: system) }
    }
    .filter { $0.executable != nil }

    var description: String { "\(program.rawValue)-\(system)" }

    private var executable: String? {
        switch program {
        case .code: Application.code
        case .writer: Application.libreOffice
        }
    }

    @MainActor
    func open(_ file: URL, scratch: URL, in session: TestSession) throws {
        let profile = scratch.appendingPathComponent("profile")
        let user = profile.appendingPathComponent("User")
        let settings = user.appendingPathComponent(
            program == .code ? "settings.json" : "../user/registrymodifications.xcu"
        ).standardizedFileURL
        try FileManager.default.createDirectory(
            at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (program == .code ? Self.codeSettings : Self.writerSettings)
            .write(to: settings, atomically: true, encoding: .utf8)
        switch program {
        case .code:
            _ = try session.launch(
                try #require(executable),
                arguments: [
                    "--ozone-platform=\(system)", "--user-data-dir=\(profile.path)",
                    "--extensions-dir=\(scratch.path)/extensions", "--password-store=basic",
                    "--skip-welcome", "--skip-release-notes", "--disable-workspace-trust",
                    "--disable-updates", "--disable-telemetry", "--new-window", file.path,
                ], environment: system.gtk)
        case .writer:
            _ = try session.launch(
                try #require(executable),
                arguments: [
                    "-env:UserInstallation=\(profile.absoluteString)", "--norestore", "--nologo",
                    "--writer", file.path,
                ],
                environment: system.gtk.merging(["SAL_USE_VCLPLUGIN": "gtk3"]) { $1 })
        }
    }

    /// Nothing but the editor, with the menus of its toolkit.
    private static let codeSettings = """
        {
            "window.titleBarStyle": "native", "window.menuStyle": "native",
            "window.title": "${activeEditorShort}", "window.restoreWindows": "none",
            "workbench.startupEditor": "none", "workbench.tips.enabled": false,
            "chat.disableAIFeatures": true, "telemetry.telemetryLevel": "off",
            "update.mode": "none", "extensions.autoCheckUpdates": false,
            "workbench.enableExperiments": false, "editor.autoClosingBrackets": "never"
        }
        """

    /// No tips, no welcome, and a text file stays one without a question.
    private static let writerSettings = """
        <?xml version="1.0" encoding="UTF-8"?>
        <oor:items xmlns:oor="http://openoffice.org/2001/registry"
            xmlns:xs="http://www.w3.org/2001/XMLSchema"
            xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
        <item oor:path="/org.openoffice.Office.Common/Misc">
            <prop oor:name="ShowTipOfTheDay"><value>false</value></prop></item>
        <item oor:path="/org.openoffice.Office.Common/Misc">
            <prop oor:name="FirstRun"><value>false</value></prop></item>
        <item oor:path="/org.openoffice.Office.Common/Save/Document">
            <prop oor:name="WarnAlienFormat"><value>false</value></prop></item>
        <item oor:path="/org.openoffice.Setup/Product">
            <prop oor:name="ooSetupLastVersion"><value>99.9</value></prop></item>
        </oor:items>
        """
}

extension SessionTests {
    /// What people do in the applications of a Linux desktop.
    @MainActor
    @Suite(.kmsTier)
    struct DesktopApplicationTests {
        private enum Key {
            static let enter: UInt16 = 28
            static let leftControl: UInt16 = 29
            static let leftShift: UInt16 = 42
            static let leftAlt: UInt16 = 56
            static let f: UInt16 = 33
            static let n: UInt16 = 49
            static let o: UInt16 = 24
            static let q: UInt16 = 16
            static let s: UInt16 = 31
        }

        /// An editor reads what is typed, saves it from its menu, and opens
        /// another file its user names in a dialog.
        @Test(.enabled(if: !Editor.installed.isEmpty), arguments: Editor.installed)
        func anEditorSavesFromItsMenuAndOpensFromADialog(_ editor: Editor) async throws {
            try await Self.withScratch { scratch in
                try await TestSession.run { session in
                    let first = scratch.appendingPathComponent("first.txt")
                    let second = scratch.appendingPathComponent("second.txt")
                    try "".write(to: first, atomically: true, encoding: .utf8)
                    try "second\n".write(to: second, atomically: true, encoding: .utf8)
                    try editor.open(first, scratch: scratch, in: session)
                    let window = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title.contains("first.txt") && $0.focused && !$0.animating
                    }
                    try await Task.sleep(for: .seconds(3))

                    try await type("typed", in: session)
                    try await chord([Key.leftAlt], Key.f, in: session)
                    try await Task.sleep(for: .milliseconds(500))
                    session.keyboard.strike(Key.s)
                    try await Self.wait("\(editor) saved no text") {
                        try String(contentsOf: first, encoding: .utf8).contains("typed")
                    }

                    try await chord([Key.leftControl], Key.o, in: session)
                    let dialog = try await session.awaitWindow {
                        $0.id != window.id && $0.focused && !$0.animating
                    }
                    #expect(
                        abs(dialog.frame.x + dialog.frame.width / 2 - 512) <= 1,
                        "\(editor)'s dialog opens at \(dialog.frame)")
                    try await type(second.path, in: session)
                    // GTK's dialog ignores Enter until it has looked the file up.
                    try await Self.wait("\(editor)'s dialog stayed open") {
                        // One more once it is gone would go into the text.
                        if try !session.windows().contains(where: { $0.id == dialog.id }) {
                            return true
                        }
                        session.keyboard.strike(Key.enter)
                        try await Task.sleep(for: .milliseconds(800))
                        return false
                    }
                    _ = try await session.awaitWindow {
                        $0.title.contains("second.txt") && $0.focused
                    }
                    try await chord([Key.leftControl], Key.q, in: session)
                    try await Self.wait("\(editor) did not quit") {
                        try !session.windows().contains { $0.title.contains("second.txt") }
                    }
                }
            }
        }

        /// A file manager makes a folder its user names, and opens it.
        @Test(.enabled(if: Application.nautilus != nil), arguments: WindowSystem.allCases)
        func aFileManagerMakesAndOpensAFolder(_ system: WindowSystem) async throws {
            try await Self.withScratch { scratch in
                try await TestSession.run { session in
                    let place = scratch.appendingPathComponent("place")
                    try FileManager.default.createDirectory(
                        at: place, withIntermediateDirectories: true)
                    _ = try session.launch(
                        try #require(Application.nautilus),
                        arguments: ["--new-window", place.path], environment: system.gtk)
                    _ = try await session.awaitWindow(timeoutSeconds: 60) {
                        $0.title.contains("place") && $0.focused && !$0.animating
                    }
                    try await Task.sleep(for: .seconds(1))

                    try await chord([Key.leftControl, Key.leftShift], Key.n, in: session)
                    try await Task.sleep(for: .seconds(1))
                    try await type("made", in: session)
                    session.keyboard.strike(Key.enter)
                    let made = place.appendingPathComponent("made")
                    try await Self.wait("no folder was made") {
                        FileManager.default.fileExists(atPath: made.path)
                    }
                    try await Task.sleep(for: .seconds(1))
                    session.keyboard.strike(Key.enter)
                    _ = try await session.awaitWindow { $0.title.contains("made") && $0.focused }
                }
            }
        }

        /// Wait for `condition`, which an application's own work brings about.
        private static func wait(
            _ failure: String, _ condition: () async throws -> Bool
        ) async throws {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                if try await condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw TestSessionFailure(failure)
        }

        private func chord(
            _ modifiers: [UInt16], _ key: UInt16, in session: TestSession
        ) async throws {
            for modifier in modifiers { session.keyboard.press(modifier) }
            session.keyboard.strike(key)
            for modifier in modifiers.reversed() { session.keyboard.release(modifier) }
            try await Task.sleep(for: .milliseconds(20))
        }

        /// Types `text`, of lowercase letters, digits, "/", "-" and ".", on a
        /// US layout.
        private func type(_ text: String, in session: TestSession) async throws {
            let rows: [(first: UInt16, keys: String)] = [
                (2, "1234567890-"), (16, "qwertyuiop"), (30, "asdfghjkl"), (44, "zxcvbnm,./"),
            ]
            for character in text {
                let key = rows.lazy.compactMap { row in
                    row.keys.firstIndex(of: character).map {
                        row.first + UInt16(row.keys.distance(from: row.keys.startIndex, to: $0))
                    }
                }.first
                session.keyboard.strike(try #require(key, "no key types \(character)"))
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        /// Run `body` with a directory of its own, removed afterwards.
        private static func withScratch(_ body: (URL) async throws -> Void) async throws {
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("bitmeadow-desktop-\(UUID().uuidString.lowercased())")
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: scratch) }
            try await body(scratch)
        }
    }
}
