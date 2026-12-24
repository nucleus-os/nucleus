import Foundation
import SessionTestSupport
import Testing

extension SessionTests {
    @MainActor
    @Suite(.kmsTier)
    struct BufferTransformTests {
        /// A picture stored row by row.
        private struct Picture {
            var width: Int
            var height: Int
            var pixels: [UInt32]

            var mirrored: Picture {
                var result = self
                for y in 0..<height {
                    for x in 0..<width {
                        result.pixels[y * width + x] = pixels[y * width + width - 1 - x]
                    }
                }
                return result
            }

            /// A quarter turn counter-clockwise: the last column becomes the
            /// first row.
            var turned: Picture {
                var result = Picture(width: height, height: width, pixels: [])
                result.pixels.reserveCapacity(pixels.count)
                for x in (0..<width).reversed() {
                    for y in 0..<height { result.pixels.append(pixels[y * width + x]) }
                }
                return result
            }
        }

        /// Muted blocks, each its own color. `step` tells one drawing from
        /// the next.
        private static func color(_ x: Int, _ y: Int, step: Int) -> TestColor {
            TestColor(
                red: UInt8(40 + x / 40 * 10), green: UInt8(40 + y / 45 * 20),
                blue: UInt8(60 + step * 8))
        }

        /// A client may mirror and turn its picture before storing it, as
        /// phone video is, and says so. The desktop shows it upright.
        @Test func aTurnedBufferShowsUpright() async throws {
            try await TestSession.run { session in
                let output = try #require(try session.outputs().first)
                let panel = try LayerPanel(session)
                let (width, height) = LayerPanel.size
                for transform in 0..<8 {
                    var picture = Picture(width: width, height: height, pixels: [])
                    for y in 0..<height {
                        for x in 0..<width {
                            let color = Self.color(x, y, step: transform)
                            picture.pixels.append(
                                0xFF00_0000 | UInt32(color.red) << 16 | UInt32(color.green) << 8
                                    | UInt32(color.blue))
                        }
                    }
                    if transform >= 4 { picture = picture.mirrored }
                    for _ in 0..<transform % 4 { picture = picture.turned }
                    try panel.draw(picture.pixels, transform: Int32(transform))

                    // Every block's center, as the picture has it.
                    @MainActor func wrong() throws -> [String] {
                        let shown = try session.capture(output.id, source: .composited)
                        let top = shown.height - Int(Double(height) * output.scale)
                        var wrong: [String] = []
                        for y in stride(from: 22, to: height, by: 45) {
                            for x in stride(from: 20, to: width, by: 40) {
                                let color = shown.color(
                                    x: Int(Double(x) * output.scale),
                                    y: top + Int(Double(y) * output.scale))
                                let expected = Self.color(x, y, step: transform)
                                if !color.isNear(expected, tolerance: 2) {
                                    wrong.append("(\(x), \(y)) shows \(color), not \(expected)")
                                }
                            }
                        }
                        return wrong
                    }
                    let deadline = Date().addingTimeInterval(5)
                    var differences = try wrong()
                    while !differences.isEmpty, Date() < deadline {
                        try await Task.sleep(for: .milliseconds(50))
                        differences = try wrong()
                    }
                    #expect(differences.isEmpty, "transform \(transform): \(differences.prefix(3))")
                }
            }
        }
    }
}
