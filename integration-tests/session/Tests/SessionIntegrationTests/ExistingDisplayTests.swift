import Foundation
import Glibc
import SessionTestSupport
import Testing

extension SessionTests {
    /// Use the compositor already running on a separate Wayland socket.
    /// No test VT, simulated input, capture or private control connection.
    @MainActor
    @Suite(.seatTier)
    struct ExistingDisplayTests {
        @Test func externalWindowTiming() async throws {
            guard let socket = ProcessInfo.processInfo.environment["BITMEADOW_TEST_WAYLAND_DISPLAY"]
            else {
                try Test.cancel("supply the other compositor's absolute Wayland socket")
            }
            let executable = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent().appendingPathComponent("LinuxHostFixtureApp")
            try await TestClient.onExistingDisplay(
                socket, executable: executable.path,
                arguments: ["--scene", "card", "--frame-timing"]
            ) { app in
                _ = try await line("scene rests ", from: app)
                try app.signal(SIGUSR1)
                let report = try await line("timing ", from: app)
                TestSession.report(report)
                #expect(report.hasSuffix("steps=250") && report.contains("budget=pass"))
            }
        }

        private func line(_ prefix: String, from app: TestClient) async throws -> String {
            let deadline = ContinuousClock.now + .seconds(30)
            repeat {
                let lines = app.log.split(separator: "\n")
                if let result = lines.first(where: { $0.hasPrefix(prefix) }) {
                    return String(result)
                }
                guard app.isRunning && ContinuousClock.now < deadline else {
                    throw TestSessionFailure("missing \(prefix) in \(app.report)")
                }
                try await Task.sleep(for: .milliseconds(20))
            } while true
        }
    }
}
