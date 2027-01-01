import Foundation
import Glibc
import LinuxDBus
import LinuxSessionC
internal import ControlProtocol

/// An application running as a unit of the user's systemd manager.
@MainActor
package final class TestClient {
    private let logFile: URL
    /// The executable, for reports.
    package let executable: String
    /// The unit the user manager runs the client in.
    package let unit: String
    /// Zero if the application ended before the launcher read its PID.
    package let processID: pid_t

    init(executable: String, launched: ControlLaunched, log: URL) {
        self.executable = executable
        unit = launched.unit
        processID = launched.processId
        logFile = log
    }

    /// Another compositor has no Bitmeadow launch connection. Give the
    /// application the same graphical slice and tie it to the test unit.
    package static func onExistingDisplay(
        _ socket: String, executable: String, arguments: [String],
        run: (TestClient) async throws -> Void
    ) async throws {
        let manager = try SystemdUserManager()
        let runner = bitmeadow_session_pidfd_open(getpid())
        guard runner >= 0 else { throw TestSessionFailure("opening test pidfd: errno \(errno)") }
        defer { _ = close(runner) }
        let owner = try manager.unit(ofProcess: runner)
        let name = "app-bitmeadow-display-test@\(UUID().uuidString).service"
        let log = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".log")
        try Data().write(to: log, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: log) }
        var environment = ProcessInfo.processInfo.environment
        environment["WAYLAND_DISPLAY"] = socket
        _ = try manager.start(
            .init(
                name: name, description: "Bitmeadow window timing",
                role: .application(partOf: owner.name),
                slice: "app-graphical.slice", executable: executable,
                arguments: [executable] + arguments,
                environment: environment.map { "\($0.key)=\($0.value)" }.sorted(),
                workingDirectory: FileManager.default.currentDirectoryPath,
                output: .appending(path: log.path)))
        let app: TestClient
        do {
            defer { try? manager.stop(name) }
            let unit = try manager.unit(named: name)
            let deadline = ContinuousClock.now + .seconds(30)
            while try manager.hasPendingJob(unit) {
                guard ContinuousClock.now < deadline else {
                    throw TestSessionFailure("starting \(name) timed out")
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            let launched = try ControlLaunched(
                unit: name, processId: manager.mainProcessID(of: unit))
            app = TestClient(executable: executable, launched: launched, log: log)
            try await run(app)
        }
        // StopUnit queues a job. Leave the display clear for the next test.
        let deadline = ContinuousClock.now + .seconds(10)
        while app.isRunning {
            guard ContinuousClock.now < deadline else {
                throw TestSessionFailure("stopping \(name) timed out\n\(app.report)")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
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
        let descriptor = bitmeadow_session_pidfd_open(processID)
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
        guard bitmeadow_session_pidfd_send_signal(descriptor, signal) == 0 else {
            throw TestSessionFailure("signalling \(executable) failed: errno \(errno)")
        }
    }

    /// A report of the client for a failing test: whether it runs and its log.
    package var report: String {
        "--- \(executable) in \(unit) (\(isRunning ? "running" : "ended")) ---\n\(log)"
            + "--- end of \(executable) ---"
    }
}
