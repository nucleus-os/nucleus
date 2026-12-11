import Foundation
import Glibc

/// A child process the harness starts with `posix_spawn` and reaps with
/// `waitpid` itself, so its exit is known exactly and a wait never depends
/// on another thread noticing it.
@MainActor @safe final class TestProcess {
    /// The process ID.
    let processID: pid_t
    private var exit: Int32?

    /// Start `executable` with `arguments` and `environment`, writing its
    /// standard output and error to `log`.
    init(executable: String, arguments: [String], environment: [String: String], log: URL) throws {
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
        processID = pid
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
