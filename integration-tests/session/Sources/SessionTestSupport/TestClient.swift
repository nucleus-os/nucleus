import Foundation
import Glibc
import LinuxSessionC
internal import ControlProtocol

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
    /// Zero if the application ended before the launcher read its PID.
    package let processID: pid_t

    init(executable: String, launched: ControlLaunched, log: URL) {
        self.executable = executable
        unit = launched.unit
        processID = launched.processId
        logFile = log
    }

    /// Whether the client's main process still runs.
    package var isRunning: Bool {
        // kill(0, 0) checks the calling process group.
        guard processID > 0 else { return false }
        return kill(processID, 0) == 0 || errno == EPERM
    }

    /// What the client wrote to its standard output and error.
    package var log: String {
        (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
    }

    /// Send `signal` to the client's main process. The harness signals only
    /// through a pidfd whose process it verified, after opening it, runs in
    /// the client's unit, so a stale process ID never reaches another process.
    package func signal(_ signal: Int32) throws {
        let descriptor = nucleus_session_pidfd_open(processID)
        guard descriptor >= 0 else {
            throw TestSessionFailure("opening \(executable)'s pidfd failed: errno \(errno)")
        }
        defer { _ = close(descriptor) }
        let membership =
            (try? String(contentsOfFile: "/proc/\(processID)/cgroup", encoding: .utf8)) ?? ""
        guard membership.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/\(unit)")
        else {
            throw TestSessionFailure(
                "process \(processID) is not \(unit)'s: its cgroup is \(membership)")
        }
        guard nucleus_session_pidfd_send_signal(descriptor, signal) == 0 else {
            throw TestSessionFailure("signalling \(executable) failed: errno \(errno)")
        }
    }

    /// A report of the client for a failing test: whether it runs and its log.
    package var report: String {
        "--- \(executable) in \(unit) (\(isRunning ? "running" : "ended")) ---\n\(log)"
            + "--- end of \(executable) ---"
    }
}
