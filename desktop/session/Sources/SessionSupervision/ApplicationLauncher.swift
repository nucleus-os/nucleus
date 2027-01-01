import Foundation
import Glibc
import ControlProtocol
import BitmeadowDiagnostics
import LinuxDBus
import LinuxReactor

/// Starts the session's applications as units of the user's systemd manager.
///
/// Each runs as `app-bitmeadow-<name>@<random>.service` in
/// `app-graphical.slice`, the names systemd's desktop conventions give an
/// application's unit and the desktop portals read its identity from. The
/// manager starts it, so no application runs outside its unit, and it is
/// `PartOf=` the unit that contains the session, which ends it with the
/// session. It runs until its last process ends, so a launcher that forks
/// the application and exits leaves it running.
@MainActor
final class ApplicationLauncher {
    static let token: UInt64 = 1 << 58
    private static let startTimeoutNanoseconds: UInt64 = 30_000_000_000

    private struct PendingLaunch {
        let name: String
        let job: String
        var result: String?
        let deadlineNanoseconds: UInt64
        let completion: @MainActor (ControlResponse) -> Void
    }

    private let manager: SystemdUserManager
    private let sessionUnit: String
    private var pending: [PendingLaunch] = []
    /// Every unit this session started, which ``stopAll()`` stops.
    private var launched: [String] = []
    /// The X11 display the compositor serves, which applications get as
    /// `DISPLAY`.
    var x11Display: Int32?

    /// Launch applications through `manager`, as part of `sessionUnit`.
    init(manager: SystemdUserManager, sessionUnit: String) throws {
        self.manager = manager
        self.sessionUnit = sessionUnit
        // Subscribe before starting any job. A failed service can be
        // collected before we get a chance to read its properties.
        try manager.subscribe()
    }

    /// The manager's descriptor to poll. A synchronous call reads what the
    /// manager sent meanwhile into the connection's queue, where no poll sees
    /// it, so what is queued is read, and the launches it decided settled,
    /// first.
    func interest() -> LinuxReactorInterest {
        while drain() { settle() }
        return LinuxReactorInterest(
            token: Self.token, fileDescriptor: manager.fileDescriptor,
            events: Int16(POLLIN) | manager.pollEvents)
    }

    /// When the earliest pending launch gives up.
    var wakeAfterNanoseconds: UInt64? {
        pending.map(\.deadlineNanoseconds).min().map {
            $0 > Self.now() ? $0 - Self.now() : 0
        }
    }

    /// Read what the manager sent and settle every launch it decided;
    /// whether `event` was the manager's.
    @discardableResult
    func handle(_ event: LinuxReactorEvent) -> Bool {
        guard event.token == Self.token else { return false }
        drain()
        settle()
        return true
    }

    /// Read everything the manager sent; whether anything arrived.
    @discardableResult
    private func drain() -> Bool {
        do {
            return try manager.process { [self] path, name, result in
                if let index = pending.firstIndex(where: { $0.job == path && $0.name == name }) {
                    pending[index].result = result
                }
            }
        } catch {
            BitmeadowLogger(subsystem: "session").warning(
                "reading the user manager failed: \(error)")
        }
        return false
    }

    /// Settle launches that ran out of time.
    func expire() { settle() }

    func launch(
        _ request: ControlLaunch, completion: @escaping @MainActor (ControlResponse) -> Void
    ) {
        do {
            guard let first = request.command.first, !first.isEmpty else {
                throw LaunchFailure(.invalidRequest, "the launch command is empty")
            }
            var environment = applicationEnvironment()
            environment.merge(request.environment) { $1 }
            let executable = try Self.resolve(first, path: environment["PATH"] ?? "")
            let name =
                request.appId.flatMap { $0.isEmpty ? nil : $0 }
                ?? (first as NSString).lastPathComponent
            let unit = Self.unitName(application: name)
            let job = try manager.start(
                SystemdUserManager.TransientService(
                    name: unit,
                    description: name,
                    role: .application(partOf: sessionUnit),
                    slice: "app-graphical.slice",
                    executable: executable,
                    arguments: request.command,
                    environment: environment.map { "\($0.key)=\($0.value)" }.sorted(),
                    workingDirectory: environment["HOME"] ?? "/",
                    output: request.logFile.map { .appending(path: $0) } ?? .journal))
            launched.append(unit)
            pending.append(
                PendingLaunch(
                    name: unit, job: job,
                    deadlineNanoseconds: Self.now() + Self.startTimeoutNanoseconds,
                    completion: completion))
            settle()
        } catch let failure as LaunchFailure {
            completion(.error(ControlFailure(code: failure.code, message: failure.message)))
        } catch {
            completion(.error(ControlFailure(code: .rejected, message: "\(error)")))
        }
    }

    /// Stop every application this session started that still runs.
    func stopAll() {
        for unit in launched {
            try? manager.stop(unit)
        }
        launched.removeAll()
    }

    /// Answer each launch whose start job finished: the manager ran its
    /// executable, or it failed. An application that already ended, which
    /// the manager collected, answers with process ID 0.
    private func settle() {
        let now = Self.now()
        pending = pending.filter { launch in
            let name = launch.name
            do {
                guard let result = launch.result else {
                    guard now >= launch.deadlineNanoseconds else { return true }
                    try? manager.stop(name)
                    throw LaunchFailure(.rejected, "\(name) did not start in time")
                }
                guard result == "done" else {
                    throw LaunchFailure(.rejected, "\(name) start job ended with \(result)")
                }
                let unit = try manager.unit(named: name)
                launch.completion(
                    .launched(
                        ControlLaunched(
                            unit: unit.name, processId: try manager.mainProcessID(of: unit))))
            } catch let failure as LaunchFailure {
                launch.completion(
                    .error(ControlFailure(code: failure.code, message: failure.message)))
            } catch let error as DBusError where error.unitIsGone {
                launch.completion(.launched(ControlLaunched(unit: name, processId: 0)))
            } catch {
                launch.completion(
                    .error(
                        ControlFailure(
                            code: .rejected, message: "\(name) could not be read: \(error)")))
            }
            return false
        }
    }

    /// The session's environment, which its own children inherit, as an
    /// application gets it: with the compositor's X11 display, the user's
    /// login shell, and none of the variables the manager gives each of its
    /// units.
    private func applicationEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        for name in [
            "NOTIFY_SOCKET", "INVOCATION_ID", "JOURNAL_STREAM", "MANAGERPID",
            "SYSTEMD_EXEC_PID", "LISTEN_PID", "LISTEN_FDS", "LISTEN_FDNAMES", "WAYLAND_SOCKET",
            "DISPLAY",
        ] {
            environment[name] = nil
        }
        if let x11Display { environment["DISPLAY"] = ":\(x11Display)" }
        if let shell = Self.loginShell() { environment["SHELL"] = shell }
        return environment
    }

    /// The unit name for an application: its name escaped as systemd
    /// escapes a unit name's part, so a `-` cannot read as a slice
    /// separator, and a random instance.
    static func unitName(application: String) -> String {
        var escaped = ""
        for byte in application.utf8.prefix(128) {
            let character = Character(UnicodeScalar(byte))
            if character.isASCII,
                character.isLetter || character.isNumber || character == ":"
                    || character == "_" || (character == "." && !escaped.isEmpty)
            {
                escaped.append(character)
            } else {
                escaped += String(format: "\\x%02x", byte)
            }
        }
        let instance = String(UInt64.random(in: 0...UInt64.max), radix: 16)
        return "app-bitmeadow-\(escaped)@\(instance).service"
    }

    /// The executable `command` names: a path as given, or the first match
    /// on `path`.
    static func resolve(_ command: String, path: String) throws -> String {
        if command.contains("/") {
            guard command.hasPrefix("/") else {
                throw LaunchFailure(.invalidRequest, "\(command) is not an absolute path")
            }
            guard unsafe access(command, X_OK) == 0 else {
                throw LaunchFailure(.rejected, "\(command) is not executable")
            }
            return command
        }
        for directory in path.split(separator: ":") where directory.hasPrefix("/") {
            let candidate = "\(directory)/\(command)"
            var metadata = stat()
            if unsafe access(candidate, X_OK) == 0, unsafe stat(candidate, &metadata) == 0,
                metadata.st_mode & S_IFMT == S_IFREG
            {
                return candidate
            }
        }
        throw LaunchFailure(.rejected, "\(command) is not on the session's PATH")
    }

    private static func loginShell() -> String? {
        guard let record = unsafe getpwuid(getuid()), let shell = unsafe record.pointee.pw_shell
        else { return nil }
        let value = unsafe String(cString: shell)
        return value.isEmpty ? nil : value
    }

    private static func now() -> UInt64 {
        var time = timespec(tv_sec: 0, tv_nsec: 0)
        unsafe clock_gettime(CLOCK_MONOTONIC, &time)
        return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }
}

private struct LaunchFailure: Error {
    let code: ControlErrorCode
    let message: String

    init(_ code: ControlErrorCode, _ message: String) {
        self.code = code
        self.message = message
    }
}
