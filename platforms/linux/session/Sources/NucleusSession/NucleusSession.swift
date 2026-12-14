import Foundation
import Glibc
import NucleusDiagnostics
import NucleusLinuxDBus
import NucleusLinuxReactor
import NucleusLinuxSessionC
import NucleusSessionProtocol

/// Run a session, then exit with its status.
///
/// A session runs in a cgroup its user's systemd manager delegated to it. When
/// this process already runs in a delegated unit, as the session's own service
/// and a test's unit do, it constructs the session environment, takes a cgroup
/// for the session under its own, and supervises the session on the main run
/// loop. Otherwise it launches the session as a delegated service and waits
/// for it: see ``SessionLauncher``.
///
/// `executableDirectory` holds the session's own executables and is put first
/// on the session's `PATH`. Call from the process's synchronous entry point,
/// before any thread starts: the supervisor blocks the session's signals so
/// every later thread inherits the mask.
@MainActor
package func runSession(_ options: SessionOptions, executableDirectory: String) -> Never {
    let log = NucleusLogger(subsystem: "session")
    let status = SessionStatusPublisher(path: options.statusFile)
    func fail(_ reason: SessionFailureReason, _ error: any Error) -> Never {
        log.error("\(error)")
        try? status.publish(
            SessionReadinessMessage(
                role: .supervisor, milestone: .failed, detail: reason.rawValue))
        exit(1)
    }

    let parentCgroup: String
    let manager: SystemdUserManager
    /// The delegated unit the session runs in, or nil to launch one.
    var delegatedUnit: SystemdUserManager.Unit?
    do {
        do {
            manager = try SystemdUserManager()
            let ownProcess = nucleus_session_pidfd_open(getpid())
            guard ownProcess >= 0 else {
                throw SessionLaunchFailure("opening this process's pidfd failed: errno \(errno)")
            }
            defer { _ = close(ownProcess) }
            do {
                let unit = try manager.unit(ofProcess: ownProcess)
                if try manager.isDelegated(unit) {
                    delegatedUnit = unit
                } else if unit.name.hasPrefix("nucleus-session-") {
                    // A session service the manager did not delegate would
                    // launch itself again without end.
                    fail(
                        .cgroupNotDelegated,
                        SessionLaunchFailure("\(unit.name) is not delegated"))
                }
            } catch let error where error.name == "org.freedesktop.systemd1.NoUnitForPID" {
                // A process outside the manager's tree, as a VT login's or a
                // system service's is, runs in no unit of the manager.
            }
        } catch {
            fail(.userManagerUnavailable, error)
        }
        guard delegatedUnit != nil else {
            do {
                exit(try SessionLauncher.run(manager: manager, sessionID: launchedSessionID()))
            } catch {
                fail(.userManagerUnavailable, error)
            }
        }
        do {
            parentCgroup = try SessionCgroup.current()
        } catch {
            fail(.cgroupNotDelegated, error)
        }
    }

    let environment: SessionEnvironment
    do {
        environment = try SessionEnvironment.construct(
            executableDirectory: executableDirectory, seat: options.configuration.seat)
    } catch {
        log.error("\(error)")
        exit(64)
    }
    let cgroup: SessionCgroup
    do {
        cgroup = try SessionCgroup(sessionID: environment.sessionID, under: parentCgroup)
    } catch {
        environment.removeRuntimeDirectory()
        fail(.cgroupNotDelegated, error)
    }
    let supervisor: SessionSupervisor
    do {
        supervisor = try SessionSupervisor(
            options: options, environment: environment, cgroup: cgroup,
            applications: ApplicationLauncher(
                manager: manager, sessionUnit: delegatedUnit?.name ?? ""))
    } catch {
        log.error("\(error)")
        cgroup.remove()
        environment.removeRuntimeDirectory()
        exit(1)
    }
    LinuxMainRunLoop.run { await supervisor.run() }
}

/// The ID the launched session runs under, as ``SessionEnvironment`` derives
/// it: `NUCLEUS_SESSION_ID`, the supplied runtime directory's name, or this
/// process's ID. It names the session's unit, so it is restricted to the
/// characters a unit name carries unescaped.
private func launchedSessionID() throws -> String {
    let environment = ProcessInfo.processInfo.environment
    let suppliedRuntime = environment["NUCLEUS_SESSION_RUNTIME_DIR"].map {
        ($0 as NSString).lastPathComponent
    }
    let sessionID =
        environment["NUCLEUS_SESSION_ID"]
        ?? suppliedRuntime.flatMap {
            $0.hasPrefix("nucleus-") ? String($0.dropFirst("nucleus-".count)) : nil
        }
        ?? String(getpid())
    let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
    guard !sessionID.isEmpty, sessionID.allSatisfy(allowed.contains) else {
        throw SessionLaunchFailure(
            "the session ID \(sessionID) must be letters, digits, '_', '.', or '-'")
    }
    return sessionID
}
