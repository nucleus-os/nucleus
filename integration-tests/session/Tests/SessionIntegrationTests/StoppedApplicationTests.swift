import Foundation
import SessionTestSupport
import Testing

extension SessionTests {
    /// What an application animates goes on while the application is stopped.
    /// A trace on the machine's own display shows whether it missed a refresh.
    @MainActor
    @Suite
    struct StoppedApplicationTests {
        @Test func aSpringRunsWhileItsApplicationIsStopped() async throws {
            let config = """
                {"config_version": 1, "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
                """
            try await TestSession.run(configuration: config) { session in
                let app = try session.launch(
                    URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                        .appendingPathComponent("LinuxHostFixtureApp").path,
                    arguments: ["--spring"])
                let window = try await session.awaitWindow {
                    $0.processId == app.processID && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                let display = try #require(try session.outputs().first { $0.id == output })
                session.pointer.move(dx: -10_000, dy: -10_000)
                session.pointer.move(
                    dx: Int32(window.frame.x + window.frame.width / 2),
                    dy: Int32(window.frame.y + window.frame.height - 20))
                try await session.awaitQuiet(output)

                /// The left edge of the block on the display.
                @MainActor func edge() throws -> Int? {
                    let capture = try session.capture(output, source: .composited)
                    let y = Int(
                        (window.frame.y + window.frame.height / 2 - Double(display.y))
                            * display.scale)
                    let left = Int((window.frame.x - Double(display.x)) * display.scale)
                    let right = left + Int(window.frame.width * display.scale)
                    let block = TestColor(red: 71, green: 74, blue: 82)
                    return (left..<right).first {
                        capture.color(x: $0, y: y).isNear(block, tolerance: 4)
                    }
                }

                // Longer than the spring takes: it starts with the click, not
                // where the application last drew.
                try await Task.sleep(for: .seconds(3))
                let before = try #require(try edge(), "no block in the window")
                session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                let deadline = ContinuousClock.now + .seconds(10)
                while !app.log.contains("stalled") {
                    try #require(ContinuousClock.now < deadline, "the application never stopped")
                    try await Task.sleep(for: .milliseconds(1))
                }
                var shown: [Int] = []
                while true {
                    let position = try #require(try edge(), "the block left the window")
                    if app.log.contains("resumed") { break }
                    shown.append(position)
                }
                #expect(Set(shown).count >= 2, "the block stood still: \(before), then \(shown)")
                #expect((shown.last ?? before) > before)
            }
        }
    }
}
