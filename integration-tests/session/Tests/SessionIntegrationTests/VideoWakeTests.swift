import ControlProtocol
import Foundation
import SessionTestSupport
import Testing

extension SessionTests {
    /// Whether the display stays on for what is watched without a touch.
    @MainActor
    @Suite(.kmsTier)
    struct VideoWakeTests {
        nonisolated private static let encoder = "/usr/bin/ffmpeg"
        private static let color = TestColor(red: 0x30, green: 0x50, blue: 0x70)

        /// A session goes idle after four seconds without input, but not while
        /// a video plays. It does once the video is paused.
        @Test(
            .enabled(if: FileManager.default.isExecutableFile(atPath: encoder)),
            arguments: Browser.installed)
        func aPlayingVideoKeepsTheSessionAwake(_ browser: Browser) async throws {
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("nucleus-video-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: scratch) }
            try Self.encodeClip(at: scratch.appendingPathComponent("clip.webm"))

            try await TestSession.run(configuration: DeviceLossTests.locking) { session in
                try browser.open(Self.page, bare: true, profile: scratch, in: session)
                // Input until the page is up, so the session does not lock first.
                let deadline = Date().addingTimeInterval(60)
                var isOpen = false
                while !isOpen, Date() < deadline {
                    session.keyboard.strike(Self.shift)
                    isOpen = try session.windows().contains {
                        $0.title.hasPrefix("video-ready") && $0.focused && !$0.animating
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
                try #require(isOpen, "the page did not open")
                try await Task.sleep(for: .seconds(1))
                session.keyboard.strike(Self.space)
                let window = try await session.awaitWindow {
                    $0.title.hasPrefix("video-playing") && !$0.animating
                }

                let output = try #require(try session.outputs().first?.id)
                @MainActor func isShown() throws -> Bool {
                    try session.capture(output, source: .composited).color(
                        x: Int(window.frame.x + window.frame.width / 2),
                        y: Int(window.frame.y + window.frame.height / 2)
                    ).isNear(Self.color, tolerance: 12)
                }
                let started = ContinuousClock.now
                while ContinuousClock.now - started < .seconds(8) {
                    try #require(
                        try isShown(),
                        "the session locked \(ContinuousClock.now - started) into the video")
                    try await Task.sleep(for: .milliseconds(500))
                }

                session.keyboard.strike(Self.space)
                _ = try await session.awaitWindow { $0.title.hasPrefix("video-paused") }
                let paused = ContinuousClock.now
                while try isShown() {
                    try #require(
                        ContinuousClock.now - paused < .seconds(15),
                        "the session stayed awake for a paused video")
                    try await Task.sleep(for: .milliseconds(500))
                }
            }
        }

        /// An application that asks over the session bus and dies after eight
        /// seconds, its request never taken back, no longer holds the display.
        @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: python)))
        func aRequestEndsWithItsApplication() async throws {
            try await TestSession.run(configuration: DeviceLossTests.locking) { session in
                let fill = 0xFF30_5070 as UInt32
                let client = try DeliveryClient(
                    session, width: 560, height: 400, verifyPixels: false, fill: fill)
                defer { withExtendedLifetime(client) {} }
                let output = try #require(try session.outputs().first?.id)
                try await session.awaitQuiet(output)
                @MainActor func isShown() throws -> Bool {
                    DeviceLossTests.region(
                        of: fill, in: try session.capture(output, source: .composited)) != nil
                }
                session.keyboard.strike(Self.shift)
                _ = try session.launch(Self.python, arguments: ["-c", Self.requester])
                let asked = ContinuousClock.now
                while ContinuousClock.now - asked < .seconds(7) {
                    try #require(
                        try isShown(),
                        "the session locked \(ContinuousClock.now - asked) into the request")
                    try await Task.sleep(for: .milliseconds(500))
                }
                while try isShown() {
                    try #require(
                        ContinuousClock.now - asked < .seconds(25),
                        "a request outlived its application")
                    try await Task.sleep(for: .milliseconds(500))
                }
            }
        }

        nonisolated private static let python = "/usr/bin/python3"
        private static let requester = """
            import os, time
            from gi.repository import Gio, GLib
            name = "org.freedesktop.ScreenSaver"
            bus = Gio.bus_get_sync(Gio.BusType.SESSION)
            bus.call_sync(name, "/org/freedesktop/ScreenSaver", name, "Inhibit",
                GLib.Variant("(ss)", ("test", "film")), None, 0, -1, None)
            time.sleep(8)
            os._exit(1)
            """

        private static let shift: UInt16 = 42
        private static let space: UInt16 = 57

        private static let page = """
            <meta charset="utf-8"><title>video</title>
            <body style="margin:0; background:#101010">
            <video id="clip" src="clip.webm" loop muted
                style="width:100vw; height:100vh; object-fit:cover"></video>
            <script>
            clip.oncanplay = () => { if (clip.paused) document.title = "video-ready"; };
            clip.onplaying = () => { document.title = "video-playing"; };
            clip.onpause = () => { document.title = "video-paused"; };
            onkeydown = event => {
                if (event.code !== "Space") return;
                event.preventDefault();
                if (clip.paused) clip.play(); else clip.pause();
            };
            </script>
            """

        /// Four seconds of one color, the same in every frame. Its silent sound
        /// track is for Firefox, which takes a video without one for decoration
        /// and lets the display go off.
        private static func encodeClip(at url: URL) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: encoder)
            process.arguments = [
                "-loglevel", "error", "-f", "lavfi", "-i",
                "color=c=0x305070:s=640x360:r=30:d=4", "-f", "lavfi", "-i",
                "anullsrc=r=48000:d=4", "-c:v", "libvpx", "-c:a", "libopus", url.path,
            ]
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0, "ffmpeg made no video")
        }
    }
}
