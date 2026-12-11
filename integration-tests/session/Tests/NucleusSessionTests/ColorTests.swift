import NucleusSessionTestSupport
import Testing

extension SessionTests {
    /// What an output's final pass sends its display, seen on the display
    /// controller's own writeback of the test seat's virtual display, next to
    /// the composited capture of the same frame.
    @MainActor
    @Suite(.kmsTier)
    struct ColorTests {
        private static let width = 1024
        private static let height = 768

        /// Night light at 3000 K warms the display's white: red stays at
        /// full, green drops, blue drops most. The composited capture, which
        /// screenshots and screen sharing read, keeps the white it composed.
        @Test func nightLightWarmsWhatTheDisplayIsSentButNotCaptures() async throws {
            try await TestSession.run(
                configuration: #"{"night_light": {"enabled": true, "temperature": 3000}}"#,
                wallpaper: .stripes(width: Self.width, height: Self.height, stripe: 128)
            ) { session in
                let output = try #require(try session.outputs().first { $0.enabled })
                try #require(
                    Int(output.width) == Self.width && Int(output.height) == Self.height,
                    "the output is \(output.width)x\(output.height), not the wallpaper's size")
                try await session.awaitMilestone("shellReady")
                try await session.awaitQuiet(output.id, quiet: 1)
                // The middle of a white stripe, clear of the shell's bar.
                let (x, y) = (128 + 64, Self.height / 2)
                let composited = try session.capture(output.id, source: .composited)
                    .color(x: x, y: y)
                let sent = try session.capture(output.id, source: .writeback).color(x: x, y: y)
                #expect(
                    composited == TestColor(red: 255, green: 255, blue: 255),
                    "composited \(composited)")
                // Blackbody white at 3000 K in sRGB is about (255, 180, 108).
                #expect(sent.red >= 250, "sent \(sent)")
                #expect((160...200).contains(sent.green), "sent \(sent)")
                #expect((85...130).contains(sent.blue), "sent \(sent)")
            }
        }
    }
}
