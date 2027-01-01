import Foundation
import Glibc

/// A child process the harness starts with `posix_spawn` and reaps with
/// `waitpid` itself, so its exit is known exactly and a wait never depends
/// on another thread noticing it. Foundation's `Process` can miss an exit, and
/// then waits forever.
@MainActor @safe package final class TestProcess {
    /// The process ID.
    let processID: pid_t
    private var exit: Int32?

    /// Start `executable` with `arguments` and `environment`, writing its
    /// standard output and error to `log`.
    init(executable: String, arguments: [String], environment: [String: String], log: URL) throws {
        processID = try Self.spawn(
            executable: executable, arguments: arguments, environment: environment, log: log)
    }

    /// Run a command and return its standard output and error, failing
    /// unless it exits 0 within 45 seconds.
    @discardableResult
    package static func output(
        _ executable: String, _ arguments: [String]
    ) async throws -> String {
        let log = FileManager.default.temporaryDirectory
            .appendingPathComponent("bitmeadow-test-command-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: log) }
        let process = try TestProcess(
            executable: executable, arguments: arguments,
            environment: ProcessInfo.processInfo.environment, log: log)
        guard await process.wait(seconds: 45) else {
            await process.stop(grace: 1)
            throw TestSessionFailure("\(executable) \(arguments) did not finish in 45 s")
        }
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        guard process.termination == "exited 0" else {
            throw TestSessionFailure(
                "\(executable) \(arguments.joined(separator: " ")) \(process.termination ?? "failed"): \(text)"
            )
        }
        return text
    }

    /// Run a command that ends by itself, for a test's condition, which
    /// cannot await. The status it exits with; nil if it did not start or a
    /// signal ended it.
    nonisolated package static func exitStatus(
        _ executable: String, _ arguments: [String]
    ) -> Int32? {
        guard
            let pid = try? spawn(
                executable: executable, arguments: arguments,
                environment: ProcessInfo.processInfo.environment,
                log: URL(fileURLWithPath: "/dev/null"))
        else { return nil }
        var status: Int32 = 0
        while unsafe waitpid(pid, &status, 0) != pid {
            guard errno == EINTR else { return nil }
        }
        return status & 0x7f == 0 ? (status >> 8) & 0xff : nil
    }

    nonisolated private static func spawn(
        executable: String, arguments: [String], environment: [String: String], log: URL
    ) throws -> pid_t {
        let output = unsafe open(log.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard output >= 0 else {
            throw TestSessionFailure("opening \(log.path) failed: errno \(errno)")
        }
        defer { close(output) }
        var actions = unsafe posix_spawn_file_actions_t()
        unsafe posix_spawn_file_actions_init(&actions)
        defer { unsafe posix_spawn_file_actions_destroy(&actions) }
        unsafe posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        unsafe posix_spawn_file_actions_adddup2(&actions, output, 1)
        unsafe posix_spawn_file_actions_adddup2(&actions, output, 2)
        let argv = unsafe ([executable] + arguments).map { unsafe strdup($0) } + [nil]
        let envp = unsafe environment.map { unsafe strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for unsafe pointer in unsafe argv { unsafe free(pointer) }
            for unsafe pointer in unsafe envp { unsafe free(pointer) }
        }
        var pid: pid_t = 0
        let status = unsafe posix_spawn(&pid, executable, &actions, nil, argv, envp)
        guard status == 0 else {
            throw TestSessionFailure("starting \(executable) failed: errno \(status)")
        }
        return pid
    }

    /// Whether the process still runs; reaps it once it exited.
    var isRunning: Bool {
        if exit != nil { return false }
        var status: Int32 = 0
        let result = unsafe waitpid(processID, &status, WNOHANG)
        if result == processID || (result < 0 && errno == ECHILD) {
            exit = status
            return false
        }
        return true
    }

    /// How the process ended, once it did: `exited N` or `killed by signal N`.
    var termination: String? {
        guard !isRunning, let status = exit else { return nil }
        let signal = status & 0x7f
        return signal == 0 ? "exited \((status >> 8) & 0xff)" : "killed by signal \(signal)"
    }

    /// Send `signal`, unless the process was already reaped.
    func send(_ signal: Int32) {
        if isRunning { kill(processID, signal) }
    }

    /// Wait up to `seconds` for the process to end; whether it did.
    func wait(seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while isRunning {
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// SIGTERM, then SIGKILL after `grace` seconds, then reap.
    func stop(grace: Double) async {
        send(SIGTERM)
        if await wait(seconds: grace) { return }
        send(SIGKILL)
        _ = await wait(seconds: 10)
    }
}
