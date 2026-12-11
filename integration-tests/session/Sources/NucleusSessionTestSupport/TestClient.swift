import Foundation
import Glibc
internal import NucleusControlProtocol

/// An application a test launched through its session, such as kitty. The
/// session runs it as a unit of the user's systemd manager and ends it with
/// the session.
@MainActor
package final class TestClient {
    private let logFile: URL
    /// The executable, for reports.
    package let executable: String
    /// The unit the session runs the client in.
    package let unit: String
    /// The client's main process.
    package let processID: pid_t

    init(executable: String, launched: ControlLaunched, log: URL) {
        self.executable = executable
        unit = launched.unit
        processID = launched.processId
        logFile = log
    }

    /// Whether the client's main process still runs.
    package var isRunning: Bool { kill(processID, 0) == 0 || errno == EPERM }

    /// What the client wrote to its standard output and error.
    package var log: String {
        (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
    }

    /// A report of the client for a failing test: whether it runs and its log.
    package var report: String {
        "--- \(executable) in \(unit) (\(isRunning ? "running" : "ended")) ---\n\(log)"
            + "--- end of \(executable) ---"
    }
}
