import Foundation
import NucleusControlProtocol
import NucleusFoundation
import NucleusSessionTestSupport
import Testing

extension SessionTests {
    /// A window's states as its client and the screen see them.
    @MainActor
    @Suite(.kmsTier)
    struct WindowStateTests {
        /// A decorated window that goes fullscreen gives up its titlebar: its
        /// client is configured to the whole output, and its content fills
        /// every row and column of the output. At a scale whose logical size
        /// is fractional, the window is the output's size rounded up to whole
        /// points and renders past the last pixel, which is cropped.
        @Test(arguments: [1, 1.5])
        func aFullscreenKittyFillsItsWholeOutput(scale: Double) async throws {
            let configuration = #"{"outputs": [{"name": "@CONNECTOR-1@", "scale": \#(scale)}]}"#
            try await TestSession.run(configuration: configuration) { session in
                let kitty = try Kitty.launch(
                    in: session, title: "fullscreen-fill",
                    command: ["sh", "-c", "while :; do printf .; sleep 0.02; done"],
                    startAs: "fullscreen", debugRendering: true)
                let window = try await session.awaitWindow {
                    $0.title == "fullscreen-fill" && $0.fullscreen && !$0.animating
                }
                let output = try #require(
                    try session.outputs().first { $0.id == window.output })
                let mode = (Int(output.mode.width), Int(output.mode.height))
                let points = (
                    Int((Double(mode.0) / scale).rounded(.up)),
                    Int((Double(mode.1) / scale).rounded(.up))
                )
                #expect(
                    Int(window.frame.width) == points.0 && Int(window.frame.height) == points.1,
                    "the fullscreen frame is \(window.frame) on a \(mode.0)x\(mode.1) output at \(scale)"
                )
                // kitty logs each framebuffer size it is configured to: the
                // whole points at the scale, at most a pixel past the mode.
                let sizes = Set(
                    [mode.0, Int((Double(points.0) * scale).rounded())].flatMap { width in
                        [mode.1, Int((Double(points.1) * scale).rounded())].map { height in
                            "Resizing framebuffer of window: 1 to: \(width)x\(height)"
                        }
                    })
                let deadline = Date().addingTimeInterval(5)
                while Date() < deadline, !sizes.contains(where: kitty.log.contains) {
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(
                    sizes.contains(where: kitty.log.contains),
                    "kitty was not configured to the output:\n\(kitty.report)")
                // Writeback shows what the display scanned out; the seat
                // tier, without writeback, reads the composition.
                let capture = try session.capture(
                    output.id, source: TestSession.tier == .kms ? .writeback : .composited)
                let rows =
                    Array(stride(from: 0, to: capture.height, by: max(1, capture.height / 64)))
                    + [capture.height - 1]
                let foreign = rows.filter { y in
                    Kitty.tabBarWeight(capture.color(x: capture.width / 2, y: y)) == nil
                }
                #expect(
                    foreign.isEmpty,
                    "rows not kitty's at the output's center column: \(foreign.prefix(8)) of \(capture.height); \(capture.keep(named: "fullscreen-fill"))"
                )
                let columns =
                    Array(stride(from: 0, to: capture.width, by: max(1, capture.width / 64)))
                    + [capture.width - 1]
                let foreignColumns = columns.filter { x in
                    Kitty.tabBarWeight(capture.color(x: x, y: capture.height / 2)) == nil
                }
                #expect(
                    foreignColumns.isEmpty,
                    "columns not kitty's at the output's middle row: \(foreignColumns.prefix(8)) of \(capture.width); \(capture.keep(named: "fullscreen-fill-row"))"
                )
            }
        }
    }
}
