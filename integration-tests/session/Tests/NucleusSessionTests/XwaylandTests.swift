import Foundation
import NucleusControlProtocol
import NucleusSessionTestSupport
import Testing

extension SessionTests {
    /// X11 clients beside Wayland ones, through the Xwayland the role
    /// installs: the role's terminal runs as either.
    @MainActor
    @Suite(.kmsTier)
    struct XwaylandTests {
        /// The evdev code of the Enter key.
        private static let enter: UInt16 = 28

        /// The desktop has one clipboard. What a Wayland client copies an X
        /// client pastes, and what the X client copies a Wayland client
        /// pastes, each longer than one piece of a transfer and arriving
        /// whole.
        @Test func theClipboardCrossesBetweenXAndWaylandClients() async throws {
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("nucleus-xwayland-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: scratch) }
            func file(_ name: String) -> URL { scratch.appendingPathComponent(name) }
            let fromWayland = Self.text(marked: "copied by a wayland client")
            let fromX = Self.text(marked: "copied by an x11 client")
            try fromWayland.write(to: file("from-wayland"), atomically: true, encoding: .utf8)
            try fromX.write(to: file("from-x"), atomically: true, encoding: .utf8)

            let copy = "\(Kitty.executable) +kitten clipboard"
            let paste = "\(Kitty.executable) +kitten clipboard --get-clipboard"
            // Each step waits for Enter, so the terminal acts on a key press
            // while it holds keyboard focus, as a person's copy or paste does.
            let options = ["clipboard_control=write-clipboard read-clipboard"]
            try await TestSession.run { session in
                _ = try Kitty.launch(
                    in: session, title: "clip-wayland-copies",
                    command: [
                        "sh", "-c",
                        "cd \(scratch.path) && read go && \(copy) < from-wayland"
                            + " && touch wayland-copied; sleep 600",
                    ], options: options)
                try await Self.strikeEnter(in: "clip-wayland-copies", session)
                try await Self.expectFile(file("wayland-copied"))

                _ = try Kitty.launch(
                    in: session, title: "clip-x",
                    command: [
                        "sh", "-c",
                        "cd \(scratch.path) && read go && \(paste) > pasting"
                            + " && mv pasting x-pasted && read go && \(copy) < from-x"
                            + " && touch x-copied; sleep 600",
                    ], options: options + ["linux_display_server=x11"])
                try await Self.strikeEnter(in: "clip-x", session)
                try await Self.expectText(fromWayland, in: file("x-pasted"))
                session.keyboard.strike(Self.enter)
                try await Self.expectFile(file("x-copied"))

                _ = try Kitty.launch(
                    in: session, title: "clip-wayland-pastes",
                    command: [
                        "sh", "-c",
                        "cd \(scratch.path) && read go && \(paste) > pasting"
                            + " && mv pasting wayland-pasted; sleep 600",
                    ], options: options)
                try await Self.strikeEnter(in: "clip-wayland-pastes", session)
                try await Self.expectText(fromX, in: file("wayland-pasted"))
            }
        }

        /// When the X server is killed its windows go, a Wayland client
        /// carries on, and the next X client starts the server again.
        @Test func theXServerStartsAgainAfterItExits() async throws {
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("nucleus-xwayland-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let typed = scratch.appendingPathComponent("typed")
            let asX = ["linux_display_server=x11"]
            try await TestSession.run { session in
                _ = try Kitty.launch(in: session, title: "x-first", options: asX)
                _ = try await session.awaitWindow(timeoutSeconds: 30) {
                    $0.title == "x-first" && $0.focused && !$0.animating
                }

                // The X server is killed under a window.
                try session.signal("Xwayland", SIGKILL)
                try await Self.expectNoXServer(in: session)
                let deadline = Date().addingTimeInterval(10)
                while try session.windows().contains(where: { $0.title == "x-first" }),
                    Date() < deadline
                {
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(try !session.windows().contains { $0.title == "x-first" })

                // A Wayland client carries on: it maps and reads the keyboard.
                _ = try Kitty.launch(
                    in: session, title: "wayland-beside",
                    command: ["sh", "-c", "read go && touch \(typed.path); sleep 600"])
                try await Self.strikeEnter(in: "wayland-beside", session)
                try await Self.expectFile(typed)

                _ = try Kitty.launch(in: session, title: "x-second", options: asX)
                _ = try await session.awaitWindow(timeoutSeconds: 30) {
                    $0.title == "x-second" && $0.focused && !$0.animating
                }
            }
        }

        /// Expect the session's X server to have exited.
        private static func expectNoXServer(in session: TestSession) async throws {
            let deadline = Date().addingTimeInterval(20)
            while session.processID(of: "Xwayland") != nil, Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(session.processID(of: "Xwayland") == nil, "the X server still runs")
        }

        /// About 110 KiB of numbered lines carrying `mark`: more than the
        /// 64 KiB one piece of a transfer holds, and different wherever a
        /// piece could be lost, repeated or reordered.
        private static func text(marked mark: String) -> String {
            (1...3_000).map { "\($0) \(mark) on the nucleus desktop\n" }.joined()
        }

        /// Strike Enter once the window titled `title` holds keyboard focus.
        private static func strikeEnter(in title: String, _ session: TestSession) async throws {
            _ = try await session.awaitWindow(timeoutSeconds: 30) {
                $0.title == title && $0.focused && !$0.animating
            }
            session.keyboard.strike(enter)
        }

        private static func expectFile(_ file: URL) async throws {
            let deadline = Date().addingTimeInterval(15)
            while !FileManager.default.fileExists(atPath: file.path), Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(FileManager.default.fileExists(atPath: file.path), "\(file.lastPathComponent)")
        }

        private static func expectText(_ text: String, in file: URL) async throws {
            let deadline = Date().addingTimeInterval(15)
            var read: String?
            while Date() < deadline {
                read = try? String(contentsOf: file, encoding: .utf8)
                if read == text { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            let held = read.map {
                "\($0.utf8.count) bytes, starting \($0.prefix(60).debugDescription)"
            }
            let name = file.lastPathComponent
            #expect(
                read == text,
                "\(name) holds \(held ?? "nothing"), not the \(text.utf8.count) bytes copied")
        }
    }
}
