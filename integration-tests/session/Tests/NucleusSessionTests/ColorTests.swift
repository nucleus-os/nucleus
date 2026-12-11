import Foundation
import Glibc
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

        /// A display characterized by a Display P3 profile shows sRGB red as
        /// the P3 values of that red. The shell, a Nucleus application,
        /// renders its wallpaper to the display's space and declares it; the
        /// compositor reads the buffer in that space and the final pass sends
        /// the display what any sRGB red would become. The composited
        /// capture keeps the red the wallpaper is.
        @Test func aWideGamutBufferReachesTheDisplayConverted() async throws {
            let profile = FileManager.default.temporaryDirectory
                .appendingPathComponent("nucleus-display-p3-\(getpid()).icc")
            try Data(Self.displayP3Profile()).write(to: profile)
            defer { try? FileManager.default.removeItem(at: profile) }
            let red = TestColor(red: 255, green: 0, blue: 0)
            try await TestSession.run(
                configuration:
                    #"{"outputs": [{"name": "Virtual-1", "color_profile": "\#(profile.path)"}]}"#,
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

        /// A version 4 matrix/TRC display profile of a Display P3 panel with
        /// gamma 2.2: D50-adapted colorants and the Bradford adaptation from
        /// D65 that recovers the panel's white.
        private static func displayP3Profile() -> [UInt8] {
            func be32(_ v: UInt32) -> [UInt8] {
                [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) }
            }
            func s15(_ v: Double) -> [UInt8] {
                be32(UInt32(bitPattern: Int32((v * 65536).rounded())))
            }
            func xyz(_ x: Double, _ y: Double, _ z: Double) -> [UInt8] {
                Array("XYZ ".utf8) + be32(0) + s15(x) + s15(y) + s15(z)
            }
            let curve = Array("curv".utf8) + be32(0) + be32(1) + [0x02, 0x33, 0, 0]  // 2.2
            let chad =
                Array("sf32".utf8) + be32(0)
                + [
                    1.0479298, 0.0229469, -0.0501923, 0.0296278, 0.9904344, -0.0170738,
                    -0.0092430, 0.0150552, 0.7518743,
                ].flatMap(s15)
            let tags: [(String, [UInt8])] = [
                ("rXYZ", xyz(0.5151, 0.2412, -0.0011)),
                ("gXYZ", xyz(0.2919, 0.6922, 0.0419)),
                ("bXYZ", xyz(0.1572, 0.0666, 0.7841)),
                ("wtpt", xyz(0.9642, 1.0, 0.8249)),
                ("chad", chad),
                ("rTRC", curve), ("gTRC", curve), ("bTRC", curve),
            ]
            var table = be32(UInt32(tags.count))
            var data: [UInt8] = []
            var offset = 128 + 4 + 12 * tags.count
            for (signature, payload) in tags {
                table += Array(signature.utf8) + be32(UInt32(offset)) + be32(UInt32(payload.count))
                data += payload
                offset += payload.count
            }
            var header = [UInt8](repeating: 0, count: 128)
            header.replaceSubrange(0..<4, with: be32(UInt32(offset)))
            header[8] = 4
            header[9] = 0x20
            header.replaceSubrange(12..<16, with: Array("mntr".utf8))
            header.replaceSubrange(16..<20, with: Array("RGB ".utf8))
            header.replaceSubrange(20..<24, with: Array("XYZ ".utf8))
            header.replaceSubrange(36..<40, with: Array("acsp".utf8))
            header.replaceSubrange(68..<80, with: s15(0.9642) + s15(1.0) + s15(0.8249))
            return header + table + data
        }
    }
}
