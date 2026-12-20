import Foundation
import Glibc
import SessionTestSupport
import Testing

/// The same static chart on the physical panel and in virtual writeback.
enum DisplayChart {
    static let rows: [[UInt32]] = [
        (0..<12).map { 0xff000000 | UInt32(20 + 18 * $0) * 0x010101 },
        [0xffb03030, 0xff30b030, 0xff3030b0, 0xff30b0b0, 0xffb030b0, 0xffb0b030],
    ]
}

extension SessionTests {
    /// What an output's final pass sends its display, seen on the display
    /// controller's own writeback of the test seat's virtual display, next to
    /// the composited capture of the same frame.
    @MainActor
    @Suite(.kmsTier)
    struct ColorTests {
        private static let width = 1024
        private static let height = 768

        @Test func theNeutralRampAndPrimariesReachWriteback() async throws {
            let profile = FileManager.default.temporaryDirectory
                .appendingPathComponent("nucleus-ramp-\(getpid()).icc")
            try Data(DisplayProfile.sRGB.bytes).write(to: profile)
            defer { try? FileManager.default.removeItem(at: profile) }
            let fixture = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent().appendingPathComponent("SessionFixture")
            try await TestSession.run(
                configuration:
                    #"{"outputs": [{"name": "@CONNECTOR-1@", "color_profile": "\#(profile.path)"}]}"#,
                shell: fixture.path
            ) { session in
                let width = 720
                let height = 360
                let client = try DeliveryClient(
                    session, width: width, height: height, verifyPixels: false)
                defer { withExtendedLifetime(client) {} }
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let id = try #require(window.output)
                _ = try client.present(chart: DisplayChart.rows)
                try await session.awaitQuiet(id)
                let source = try session.capture(id, source: .composited)
                let sent = try session.capture(id, source: .writeback)
                let left = Int(window.frame.x)
                let top = Int(window.frame.y + window.frame.height) - height
                try #require(
                    left >= 0 && top >= 0 && left + width <= min(source.width, sent.width)
                        && top + height <= min(source.height, sent.height))
                for (row, patches) in DisplayChart.rows.enumerated() {
                    let y = top + (2 * row + 1) * height / (2 * DisplayChart.rows.count)
                    for (column, patch) in patches.enumerated() {
                        let x = left + (2 * column + 1) * width / (2 * patches.count)
                        let rgb = [16, 8, 0].map { UInt8(truncatingIfNeeded: patch >> $0) }
                        let original = TestColor(red: rgb[0], green: rgb[1], blue: rgb[2])
                        #expect(source.color(x: x, y: y).isNear(original, tolerance: 1))
                        // The fixture ICC profile has sRGB primaries and gamma 2.2.
                        let encoded = rgb.map { channel -> UInt8 in
                            let v = Double(channel) / 255
                            let linear = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
                            return UInt8((255 * pow(linear, 1 / 2.2)).rounded())
                        }
                        let expected = TestColor(
                            red: encoded[0], green: encoded[1], blue: encoded[2])
                        let pixel = sent.color(x: x, y: y)
                        #expect(
                            pixel.isNear(expected, tolerance: 2),
                            "\(pixel) at \(x),\(y) expected \(expected)")
                    }
                }
            }
        }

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

        /// A display characterized by a Display P3 profile shows sRGB red as
        /// the P3 values of that red. The shell, a Nucleus application,
        /// renders its wallpaper to the display's space and declares it; the
        /// compositor reads the buffer in that space and the final pass sends
        /// the display what any sRGB red would become. The composited
        /// capture keeps the red the wallpaper is.
        @Test func aWideGamutBufferReachesTheDisplayConverted() async throws {
            let profile = FileManager.default.temporaryDirectory
                .appendingPathComponent("nucleus-display-p3-\(getpid()).icc")
            try Data(DisplayProfile.displayP3.bytes).write(to: profile)
            defer { try? FileManager.default.removeItem(at: profile) }
            let red = TestColor(red: 255, green: 0, blue: 0)
            try await TestSession.run(
                configuration:
                    #"{"outputs": [{"name": "@CONNECTOR-1@", "color_profile": "\#(profile.path)"}]}"#,
                wallpaper: .color(red)
            ) { session in
                let output = try #require(try session.outputs().first { $0.enabled })
                try await session.awaitMilestone("shellReady")
                try await session.awaitQuiet(output.id, quiet: 1)
                // Low on the screen, clear of the shell's bar.
                let (x, y) = (Self.width / 2, Self.height * 3 / 4)
                let composited = try session.capture(output.id, source: .composited)
                    .color(x: x, y: y)
                let sent = try session.capture(output.id, source: .writeback).color(x: x, y: y)
                #expect(composited == red, "composited \(composited)")
                let expected = Self.displayP3Gamma22(red)
                #expect(
                    abs(Int(sent.red) - expected[0]) <= 4 && abs(Int(sent.green) - expected[1]) <= 4
                        && abs(Int(sent.blue) - expected[2]) <= 4,
                    "sent \(sent), expected about \(expected)")
                #expect(
                    session.log.contains("for the compositor"),
                    "the shell did not render to the display's space\n\(session.log)")
            }
        }

        /// 8-bit Display P3 values, gamma 2.2, of an sRGB color.
        private static func displayP3Gamma22(_ color: TestColor) -> [Int] {
            let linear = [color.red, color.green, color.blue].map { value -> Double in
                let encoded = Double(value) / 255
                return encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
            }
            let toP3: [[Double]] = [
                [0.8224621, 0.1775380, 0.0000000],
                [0.0331941, 0.9668058, 0.0000000],
                [0.0170827, 0.0723974, 0.9105199],
            ]
            return toP3.map { row in
                Int((pow(zip(row, linear).map(*).reduce(0, +), 1 / 2.2) * 255).rounded())
            }
        }
    }
}
