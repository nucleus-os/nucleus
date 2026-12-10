#if os(Linux)
import Glibc
import NucleusRenderServerTestSupport
import Testing

/// A client process connected to a test compositor the way a session hands
/// one its connection: one end of a socket pair is attached to the
/// compositor's Wayland runtime, and the other becomes the child's descriptor
/// 3, named by `WAYLAND_SOCKET`. Everything the child writes to its standard
/// output and error collects in its transcript, which failures print.
@MainActor
final class SpawnedClient {
    let child: pid_t
    private let outputDescriptor: Int32
    private(set) var transcript = ""
    private(set) var exitStatus: Int32?
    private var finished = false

    /// Spawns `path` with `arguments` and the test's environment, less its
    /// own Wayland connection, plus `environment`.
    init(
        fixture: WaylandRouterTestFixture, path: String, arguments: [String] = [],
        environment extra: [String] = []
    ) throws {
        var sockets: [Int32] = [-1, -1]
        try #require(
            unsafe socketpair(
                AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0,
                &sockets) == 0)
        try #require(fixture.runtime.attachClient(fileDescriptor: sockets[0]))
        var output: [Int32] = [-1, -1]
        try #require(unsafe pipe2(&output, O_CLOEXEC | O_NONBLOCK) == 0)
        defer {
            close(sockets[1])
            close(output[1])
        }

        var actions = unsafe posix_spawn_file_actions_t()
        unsafe posix_spawn_file_actions_init(&actions)
        defer { unsafe posix_spawn_file_actions_destroy(&actions) }
        unsafe posix_spawn_file_actions_adddup2(&actions, sockets[1], 3)
        unsafe posix_spawn_file_actions_adddup2(&actions, output[1], STDOUT_FILENO)
        unsafe posix_spawn_file_actions_adddup2(&actions, output[1], STDERR_FILENO)

        var environment = Self.environment.filter {
            !$0.hasPrefix("WAYLAND_DISPLAY=") && !$0.hasPrefix("WAYLAND_SOCKET=")
        }
        environment.append("WAYLAND_SOCKET=3")
        environment += extra
        let argv = unsafe ([path] + arguments).map { unsafe strdup($0) } + [nil]
        let envp = unsafe environment.map { unsafe strdup($0) } + [nil]
        defer {
            for unsafe pointer in unsafe argv { unsafe free(pointer) }
            for unsafe pointer in unsafe envp { unsafe free(pointer) }
        }
        var pid: pid_t = 0
        let result = unsafe posix_spawn(&pid, path, &actions, nil, argv, envp)
        try #require(result == 0, "posix_spawn \(path) failed: \(result)")
        child = pid
        outputDescriptor = output[0]
    }

    isolated deinit {
        if !finished { _ = finish() }
    }

    /// Collect what the child wrote and whether it exited, without waiting.
    func poll() {
        transcript += Self.readAvailable(outputDescriptor)
        guard exitStatus == nil else { return }
        var status: Int32 = 0
        if unsafe waitpid(child, &status, WNOHANG) == child {
            exitStatus = status
        }
    }

    func terminate() {
        kill(child, SIGTERM)
    }

    /// Reap the child, killing it if it has not exited, and return
    /// everything it wrote.
    func finish() -> String {
        guard !finished else { return transcript }
        finished = true
        if exitStatus == nil {
            kill(child, SIGKILL)
            var status: Int32 = 0
            _ = unsafe waitpid(child, &status, 0)
            exitStatus = status
        }
        transcript += Self.readAvailable(outputDescriptor)
        close(outputDescriptor)
        return transcript
    }

    private static func readAvailable(_ descriptor: Int32) -> String {
        var collected: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes {
                unsafe read(descriptor, $0.baseAddress, $0.count)
            }
            guard count > 0 else { break }
            collected += buffer[0..<count]
        }
        return String(decoding: collected, as: UTF8.self)
    }

    /// The test process's environment as `NAME=value` strings.
    private static var environment: [String] {
        var entries: [String] = []
        var cursor = unsafe environ
        while let entry = unsafe cursor.pointee {
            entries.append(unsafe String(cString: entry))
            unsafe cursor += 1
        }
        return entries
    }
}

/// `CLOCK_MONOTONIC` now, in nanoseconds.
func monotonicNanoseconds() -> UInt64 {
    var value = timespec(tv_sec: 0, tv_nsec: 0)
    unsafe clock_gettime(CLOCK_MONOTONIC, &value)
    return UInt64(value.tv_sec) * 1_000_000_000 + UInt64(value.tv_nsec)
}
#endif
