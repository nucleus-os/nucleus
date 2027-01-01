import Foundation
import BitmeadowConfig
import ControlProtocol
import SessionTestSupport
import Testing

extension SessionTests {
    /// Behind-window blur on a real client: kitty, translucent, asks for
    /// what is behind it blurred (`background_blur`), over a wallpaper of
    /// two-pixel black and white stripes. Blurred, the stripes average to one
    /// gray, which the material's saturation leaves alone; unblurred,
    /// neighboring pixels differ by most of the range. So a capture tells
    /// blurred from sharp by how far neighboring pixels differ, whatever
    /// color space the blur averages in.
    @MainActor
    @Suite(.kmsTier)
    struct BlurTests {
        private static let title = "kitty-blur"
        /// The test seat's virtual display, which shows the wallpaper pixel
        /// for pixel at this size.
        private static let width = 1024
        private static let height = 768
        /// Neighboring pixels behind blur differ by no more than the
        /// material's noise; across sharp stripes, by more than this.
        private static let blurredStep = 24
        private static let sharpStep = 96

        /// kitty's frame tiled to the left half blurs the stripes behind its
        /// content and nowhere else; tiled to the right half, the blur moves
        /// with it and the left half is sharp again.
        @Test func aBlurredKittyBlursOnlyWhatIsBehindIt() async throws {
            try await TestSession.run(
                wallpaper: .stripes(width: Self.width, height: Self.height, stripe: 2)
            ) { session in
                let output = try #require(try session.outputs().first { $0.enabled })
                try #require(
                    Int(output.width) == Self.width && Int(output.height) == Self.height,
                    "the output is \(output.width)x\(output.height), not the wallpaper's size")
                _ = try Kitty.launch(
                    in: session, title: Self.title,
                    options: ["background_opacity=0.5", "background_blur=1"])
                let opened = try await session.awaitWindow {
                    $0.title == Self.title && $0.focused && !$0.animating
                }
                // It asked before it had a window, which opens blurred.
                let first = try session.capture(output.id, source: .composited)
                let firstStep = Self.largestStep(first, in: Self.content(of: opened.frame))
                #expect(
                    firstStep <= Self.blurredStep,
                    "as kitty opens, neighboring pixels behind it differ by \(firstStep)")

                for direction in [TileDirection.left, .right] {
                    try session.perform(.tile(direction))
                    let window = try await session.awaitWindow {
                        $0.id == opened.id && !$0.animating
                            && Self.isTiled($0.frame, direction)
                    }
                    let capture = try session.capture(output.id, source: .composited)
                    let label = "blur tile \(direction.rawValue)"
                    let inside = Self.content(of: window.frame)
                    let outside = Self.otherHalf(of: direction)
                    let insideStep = Self.largestStep(capture, in: inside)
                    let outsideStep = Self.largestStep(capture, in: outside)
                    let kept =
                        insideStep > Self.blurredStep || outsideStep < Self.sharpStep
                        ? capture.keep(named: label) : ""
                    #expect(
                        insideStep <= Self.blurredStep,
                        "\(label): behind kitty neighboring pixels differ by \(insideStep); \(kept)"
                    )
                    #expect(
                        outsideStep >= Self.sharpStep,
                        "\(label): beside kitty neighboring pixels differ by only \(outsideStep); \(kept)"
                    )
                }
            }
        }

        private static func isTiled(_ frame: ControlRect, _ direction: TileDirection) -> Bool {
            let half = Double(width) / 2
            switch direction {
            case .left: return frame.x + frame.width <= half + 1
            case .right: return frame.x >= half - 1
            default: return false
            }
        }

        /// The rows and columns well inside the frame: clear of the
        /// titlebar, the tab bar, and the reach of the blur's edges.
        private static func content(of frame: ControlRect) -> (x: Range<Int>, y: Range<Int>) {
            let inset = 48.0
            return (
                Int(frame.x + inset)..<Int(frame.x + frame.width - inset),
                Int(frame.y + inset)..<Int(frame.y + frame.height - inset)
            )
        }

        /// The half of the output kitty is not tiled to, clear of its
        /// shadow and the shell's bar.
        private static func otherHalf(of direction: TileDirection) -> (x: Range<Int>, y: Range<Int>)
        {
            let margin = 64
            let x =
                direction == .left
                ? (width / 2 + margin)..<(width - margin) : margin..<(width / 2 - margin)
            return (x, margin..<(height - margin))
        }

        /// The largest difference in brightness between horizontal neighbors
        /// along a few rows of `region`.
        private static func largestStep(
            _ capture: TestCapture, in region: (x: Range<Int>, y: Range<Int>)
        ) -> Int {
            let rows = stride(from: region.y.lowerBound, to: region.y.upperBound, by: 32)
            var largest = 0
            for y in rows {
                var previous: Int?
                for x in region.x {
                    let color = capture.color(x: x, y: y)
                    let brightness = (Int(color.red) + Int(color.green) + Int(color.blue)) / 3
                    if let previous { largest = max(largest, abs(brightness - previous)) }
                    previous = brightness
                }
            }
            return largest
        }
    }
}
