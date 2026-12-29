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
            var environment = ProcessInfo.processInfo.environment
            guard let socket = environment["NUCLEUS_TEST_WAYLAND_DISPLAY"] else {
                try Test.cancel("supply the other compositor's absolute Wayland socket")
            }
            environment["WAYLAND_DISPLAY"] = socket
            let app = Process()
            app.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent().appendingPathComponent("LinuxHostFixtureApp")
            app.arguments = ["--scene", "card", "--frame-timing"]
            app.environment = environment
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString)
            try Data().write(to: file, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: file) }
            let log = try FileHandle(forWritingTo: file)
            defer { try? log.close() }
            app.standardOutput = log
            app.standardError = log
            try app.run()
            defer {
                if app.isRunning { app.terminate() }
                app.waitUntilExit()
            }
            func line(_ prefix: String) async throws -> String {
                let deadline = ContinuousClock.now + .seconds(30)
                repeat {
                    let messages = try String(contentsOf: file, encoding: .utf8)
                    if let result = messages.split(separator: "\n").first(where: {
                        $0.hasPrefix(prefix)
                    }) {
                        return String(result)
                    }
                    guard app.isRunning && ContinuousClock.now < deadline else {
                        throw TestSessionFailure("missing \(prefix) in \(messages)")
                    }
                    try await Task.sleep(for: .milliseconds(20))
                } while true
            }
            _ = try await line("scene rests ")
            try #require(kill(app.processIdentifier, SIGUSR1) == 0)
            let report = try await line("timing ")
            TestSession.report(report)
            #expect(report.hasSuffix("steps=250") && report.contains("budget=pass"))
        }
    }
}
