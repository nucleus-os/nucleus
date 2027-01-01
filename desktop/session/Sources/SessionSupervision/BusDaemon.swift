import Glibc
import LinuxSessionC

/// A D-Bus daemon of the session's, which `nucomp session` starts before its
/// children and stops after them: the private session bus, and the
/// accessibility bus.
///
/// It listens on an address in the session's runtime directory, which every
/// child inherits. The daemon runs in the session cgroup's `bus` leaf, with
/// the session's environment, so the services it activates run in the
/// session; the supervisor ends it after the children it serves.
final class BusDaemon {
    /// How long the daemon may take to start listening.
    private static let startupTimeoutMilliseconds: Int32 = 5_000
    private static let addressDescriptor: Int32 = 3

    let processID: pid_t
    /// Readable once the daemon exits.
    let exitDescriptor: Int32
    /// The address the daemon listens on.
    let address: String
    private var exited = false

    /// Start the daemon listening on `socket`, a path, in `cgroup`, a cgroup
    /// directory descriptor, with the session configuration or with
    /// `configFile`.
    init(socket: String, cgroup: Int32, configFile: String?) throws {
        let address = "unix:path=\(socket)"
        var addressPipe: [Int32] = [-1, -1]
        guard unsafe pipe(&addressPipe) == 0,
            fcntl(addressPipe[0], F_SETFD, FD_CLOEXEC) == 0,
            fcntl(addressPipe[1], F_SETFD, FD_CLOEXEC) == 0
        else {
            throw BusDaemonFailure("creating the bus address pipe failed: errno \(errno)")
        }
        defer { _ = close(addressPipe[0]) }

        var actions = unsafe posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
        unsafe posix_spawn_file_actions_init(&actions)
        unsafe posix_spawnattr_init(&attributes)
        defer {
            unsafe posix_spawn_file_actions_destroy(&actions)
            unsafe posix_spawnattr_destroy(&attributes)
        }
        unsafe posix_spawn_file_actions_adddup2(&actions, addressPipe[1], Self.addressDescriptor)
        var defaultSignals = sigset_t()
        var emptyMask = sigset_t()
        unsafe sigemptyset(&defaultSignals)
        unsafe sigemptyset(&emptyMask)
        for signal in [SIGCHLD, SIGINT, SIGQUIT, SIGTERM, SIGHUP, SIGPIPE] {
            unsafe sigaddset(&defaultSignals, signal)
        }
        unsafe posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        unsafe posix_spawnattr_setsigmask(&attributes, &emptyMask)
        unsafe posix_spawnattr_setflags(
            &attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        guard unsafe bitmeadow_session_spawnattr_setcgroup(&attributes, cgroup) == 0 else {
            _ = close(addressPipe[1])
            throw BusDaemonFailure("placing dbus-daemon in its cgroup failed")
        }

        let arguments = [
            "dbus-daemon", configFile.map { "--config-file=\($0)" } ?? "--session",
            "--nofork", "--nopidfile", "--address=\(address)",
            "--print-address=\(Self.addressDescriptor)",
        ]
        let storage: [UnsafeMutablePointer<CChar>?] =
            unsafe arguments.map { unsafe strdup($0) } + [nil]
        defer { unsafe storage.forEach { unsafe free($0) } }
        var exitDescriptor: Int32 = -1
        let spawned = storage.withUnsafeBufferPointer { buffer in
            unsafe bitmeadow_session_pidfd_spawnp(
                &exitDescriptor, buffer[0]!, &actions, &attributes,
                UnsafeMutablePointer(mutating: buffer.baseAddress!), environ)
        }
        _ = close(addressPipe[1])
        guard spawned == 0 else {
            throw BusDaemonFailure("starting dbus-daemon failed: errno \(spawned)")
        }
        self.processID = bitmeadow_session_pidfd_getpid(exitDescriptor)
        self.exitDescriptor = exitDescriptor
        self.address = address

        // The daemon prints its address once it is listening.
        var poll = pollfd(fd: addressPipe[0], events: Int16(POLLIN), revents: 0)
        var printed = [UInt8](repeating: 0, count: 512)
        let ready = unsafe Glibc.poll(&poll, 1, Self.startupTimeoutMilliseconds)
        let count = ready > 0 ? unsafe read(addressPipe[0], &printed, printed.count) : 0
        guard count > 0 else {
            terminate()
            throw BusDaemonFailure(
                ready == 0
                    ? "dbus-daemon did not start listening within its startup deadline"
                    : "dbus-daemon exited before listening")
        }
    }

    deinit { _ = close(exitDescriptor) }

    /// Reap the daemon if it has exited; whether it has.
    func reap() -> Bool {
        if exited { return true }
        var status: Int32 = 0
        let waited = unsafe waitpid(processID, &status, WNOHANG)
        exited = waited == processID || (waited < 0 && errno == ECHILD)
        return exited
    }

    /// Stop the daemon: terminate it, wait up to a second, then kill it.
    func terminate() {
        guard !reap() else { return }
        _ = bitmeadow_session_pidfd_send_signal(exitDescriptor, SIGTERM)
        var poll = pollfd(fd: exitDescriptor, events: Int16(POLLIN), revents: 0)
        _ = unsafe Glibc.poll(&poll, 1, 1_000)
        guard !reap() else { return }
        _ = bitmeadow_session_pidfd_send_signal(exitDescriptor, SIGKILL)
        while waitpid(processID, nil, 0) < 0, errno == EINTR {}
        exited = true
    }
}

struct BusDaemonFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
