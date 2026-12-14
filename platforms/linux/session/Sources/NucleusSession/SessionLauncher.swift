import Foundation
import Glibc
import NucleusLinuxDBus
import NucleusLinuxSessionC

/// Runs a session the caller's cgroup cannot hold: a greeter's or a VT
/// login's process lives in logind's session scope, which root owns and the
/// user's manager cannot take processes from.
///
/// The launcher asks the user's systemd manager to start this same command as
/// the delegated service `nucleus-session-<id>.service` in `session.slice`,
/// with the launcher's environment, standard output, and standard error, then
/// waits for the service to end and exits with its status. A signal that
/// would end the launcher stops the service instead, which ends the session
/// in order. The compositor reaches the login's logind session through the
/// `XDG_SESSION_ID` the service inherits.
@MainActor
enum SessionLauncher {
    /// The slice systemd's desktop conventions put a session's own services in.
    private static let slice = "session.slice"
    /// How often the launcher rereads the service's state when the manager
    /// sends nothing, so a missed wakeup costs at most this long.
    private static let pollMilliseconds: Int32 = 1_000

    /// Start the session's service, wait for it, and return its exit status.
    static func run(manager: SystemdUserManager, sessionID: String) throws -> Int32 {
        let signals = nucleus_session_create_signal_fd()
        guard signals >= 0 else {
            throw SessionLaunchFailure("blocking the session's signals failed: errno \(errno)")
        }
        defer { _ = close(signals) }

        var environment = ProcessInfo.processInfo.environment
        environment["NUCLEUS_SESSION_ID"] = sessionID
        let service = SystemdUserManager.TransientService(
            name: "nucleus-session-\(sessionID).service",
            description: "Nucleus session \(sessionID)",
            role: .session,
            slice: slice,
            executable: try executablePath(),
            arguments: CommandLine.arguments,
            environment: environment.map { "\($0.key)=\($0.value)" }.sorted(),
            workingDirectory: FileManager.default.currentDirectoryPath,
            output: .descriptors(output: STDOUT_FILENO, error: STDERR_FILENO))
        // A session of this ID that failed before stays loaded until reset.
        try? manager.resetFailed(service.name)
        try manager.subscribe()
        _ = try manager.start(service)
        let unit = try manager.unit(named: service.name)

        var stopping = false
        while true {
            do {
                if !(try manager.hasPendingJob(unit)) {
                    switch try manager.activeState(of: unit) {
                    case "inactive":
                        // A service ends inactive only when it ended cleanly.
                        return (try? manager.exit(of: unit).shellStatus) ?? 0
                    case "failed":
                        let status = try manager.exit(of: unit).shellStatus
                        try? manager.resetFailed(unit.name)
                        return status == 0 ? 1 : status
                    default:
                        break
                    }
                }
            } catch  where error.unitIsGone {
                // The manager collects a service that ended cleanly.
                return 0
            }
            var descriptors = [
                pollfd(fd: manager.fileDescriptor, events: manager.pollEvents, revents: 0),
                pollfd(fd: signals, events: Int16(POLLIN), revents: 0),
            ]
            _ = unsafe Glibc.poll(&descriptors, 2, pollMilliseconds)
            if descriptors[1].revents & Int16(POLLIN) != 0 {
                while nucleus_session_consume_signal(signals) >= 0 {}
                if !stopping {
                    stopping = true
                    try manager.stop(unit.name)
                }
            }
            try manager.process()
        }
    }

    private static func executablePath() throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = unsafe readlink("/proc/self/exe", &buffer, buffer.count - 1)
        guard count > 0 else {
            throw SessionLaunchFailure("reading /proc/self/exe failed: errno \(errno)")
        }
        return String(decoding: buffer[0..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

struct SessionLaunchFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
