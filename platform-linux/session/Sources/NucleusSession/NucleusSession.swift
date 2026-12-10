import Glibc
import NucleusDiagnostics
import NucleusLinuxReactor

/// Construct the session environment and run a session in it on the main run
/// loop, then exit with the session's status.
///
/// `executableDirectory` holds the session's own executables and is put first
/// on the session's `PATH`. Call from the process's synchronous entry point,
/// before any thread starts: the supervisor blocks the session's signals so
/// every later thread inherits the mask.
@MainActor
package func runSession(_ options: SessionOptions, executableDirectory: String) -> Never {
    let environment: SessionEnvironment
    do {
        environment = try SessionEnvironment.construct(
            executableDirectory: executableDirectory, seat: options.configuration.seat)
    } catch {
        NucleusLogger(subsystem: "session").error("\(error)")
        exit(64)
    }
    let supervisor: SessionSupervisor
    do {
        supervisor = try SessionSupervisor(options: options, environment: environment)
    } catch {
        NucleusLogger(subsystem: "session").error("\(error)")
        environment.removeRuntimeDirectory()
        exit(1)
    }
    LinuxMainRunLoop.run { await supervisor.run() }
}
