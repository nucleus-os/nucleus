import Glibc
import NucleusLinuxSessionC

/// The session's private D-Bus daemon, which `nucleus session` starts before
/// its children and stops after them.
///
/// It listens on `bus` in the session's runtime directory, and every child
/// inherits that address. The daemon runs in its own process group, so a
/// terminal's interrupt reaches the session's signal handling rather than the
/// bus, which must outlive the children it serves.
final class SessionBus {
    /// How long the daemon may take to start listening.
    private static let startupTimeoutMilliseconds: Int32 = 5_000
    private static let addressDescriptor: Int32 = 3

    let processID: pid_t
    /// Readable once the daemon exits.
    let exitDescriptor: Int32
    /// The address every child inherits as `DBUS_SESSION_BUS_ADDRESS`.
    let address: String
    private var exited = false

    /// Start the daemon with the session configuration, or with `configFile`.
    init(runtimeDirectory: String, configFile: String?) throws {
        let address = "unix:path=\(runtimeDirectory)/bus"
        var addressPipe: [Int32] = [-1, -1]
        guard unsafe pipe(&addressPipe) == 0,
            fcntl(addressPipe[0], F_SETFD, FD_CLOEXEC) == 0,
            fcntl(addressPipe[1], F_SETFD, FD_CLOEXEC) == 0
        else {
            throw SessionBusFailure("creating the bus address pipe failed: errno \(errno)")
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
        unsafe posix_spawnattr_setpgroup(&attributes, 0)
        unsafe posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETPGROUP))

        let arguments = [
            "dbus-daemon", configFile.map { "--config-file=\($0)" } ?? "--session",
            "--nofork", "--nopidfile", "--address=\(address)",
            "--print-address=\(Self.addressDescriptor)",
        ]
        let storage: [UnsafeMutablePointer<CChar>?] =
            unsafe arguments.map { unsafe strdup($0) } + [nil]
        defer { unsafe storage.forEach { unsafe free($0) } }
        var processID = pid_t()
        let spawned = storage.withUnsafeBufferPointer { buffer in
            unsafe posix_spawnp(
                &processID, buffer[0]!, &actions, &attributes,
                UnsafeMutablePointer(mutating: buffer.baseAddress!), environ)
        }
        _ = close(addressPipe[1])
        guard spawned == 0 else {
            throw SessionBusFailure("starting dbus-daemon failed: errno \(spawned)")
        }
        let exitDescriptor = nucleus_session_pidfd_open(processID)
        guard exitDescriptor >= 0 else {
            let error = errno
            Self.kill(processID)
            throw SessionBusFailure("watching dbus-daemon failed: errno \(error)")
        }
        self.processID = processID
        self.exitDescriptor = exitDescriptor
        self.address = address

        // The daemon prints its address once it is listening.
        var poll = pollfd(fd: addressPipe[0], events: Int16(POLLIN), revents: 0)
        var printed = [UInt8](repeating: 0, count: 512)
        let ready = unsafe Glibc.poll(&poll, 1, Self.startupTimeoutMilliseconds)
        let count = ready > 0 ? unsafe read(addressPipe[0], &printed, printed.count) : 0
        guard count > 0 else {
            terminate()
            throw SessionBusFailure(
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

    /// Stop the daemon: terminate its process group, wait up to a second,
    /// then kill it.
    func terminate() {
        guard !reap() else { return }
        _ = Glibc.kill(-processID, SIGTERM)
        var poll = pollfd(fd: exitDescriptor, events: Int16(POLLIN), revents: 0)
        _ = unsafe Glibc.poll(&poll, 1, 1_000)
        guard !reap() else { return }
        Self.kill(processID)
        exited = true
    }

    private static func kill(_ processID: pid_t) {
        _ = Glibc.kill(-processID, SIGKILL)
        while waitpid(processID, nil, 0) < 0, errno == EINTR {}
    }
}

struct SessionBusFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
