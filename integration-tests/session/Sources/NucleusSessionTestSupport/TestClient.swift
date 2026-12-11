import Foundation
import Glibc

/// An application a test runs in its session, such as kitty. Stopped with
/// the session, or by the test.
@MainActor
package final class TestClient {
    private let process: TestProcess
    private let logFile: URL
    /// The executable, for reports.
    package let executable: String

    init(executable: String, arguments: [String], environment: [String: String], log: URL) throws {
        process = try TestProcess(
            executable: executable, arguments: arguments, environment: environment, log: log)
        logFile = log
        self.executable = executable
    }

    /// The client's process ID.
    package var processID: pid_t { process.processID }

    /// Whether the client still runs.
    package var isRunning: Bool { process.isRunning }

    /// How the client ended, once it did.
    package var termination: String? { process.termination }

    /// What the client wrote to its standard output and error.
    package var log: String {
        (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
    }

    /// A report of the client for a failing test: how it ended and its log.
    package var report: String {
        "--- \(executable) (\(termination ?? "running")) ---\n\(log)--- end of \(executable) ---"
    }

    /// Stop the client: SIGTERM, then SIGKILL after two seconds.
    package func terminate() async {
        await process.stop(grace: 2)
    }
}
