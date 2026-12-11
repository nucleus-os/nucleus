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
        /// every row of the output.
        @Test func aFullscreenKittyFillsItsWholeOutput() async throws {
            try await TestSession.run { session in
                let kitty = try Kitty.launch(
                    in: session, title: "fullscreen-fill", startAs: "fullscreen",
                    debugRendering: true)
                let window = try await session.awaitWindow {
                    $0.title == "fullscreen-fill" && $0.fullscreen && !$0.animating
                }
                let output = try #require(
                    try session.outputs().first { $0.id == window.output })
                let size = (Int(output.mode.width), Int(output.mode.height))
                #expect(
                    Int(window.frame.width) == size.0 && Int(window.frame.height) == size.1,
                    "the fullscreen frame is \(window.frame) on a \(size.0)x\(size.1) output")
                // kitty logs each framebuffer size it is configured to.
                let configured = "Resizing framebuffer of window: 1 to: \(size.0)x\(size.1)"
                let deadline = Date().addingTimeInterval(5)
                while Date() < deadline, !kitty.log.contains(configured) {
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(
                    kitty.log.contains(configured),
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
            }
        }
    }
}
