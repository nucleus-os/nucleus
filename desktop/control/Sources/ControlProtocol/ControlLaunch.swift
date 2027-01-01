/// An application for the session to start. The session runs it as a unit of
/// the user's systemd manager, `app-bitmeadow-<name>@<random>.service` in
/// `app-graphical.slice`, which outlives the shell and ends with the session.
package struct ControlLaunch: Codable, Equatable, Sendable {
    /// The application's identity, such as `org.gnome.Nautilus`, which names
    /// its unit; the executable's name names it when nil.
    package var appId: String?
    /// The executable, found on the session's `PATH` unless it is a path,
    /// then its arguments.
    package var command: [String]
    /// Variables to set over the session's application environment.
    package var environment: [String: String]
    /// A file to append the application's output to; its output goes to the
    /// journal when nil.
    package var logFile: String?

    package init(
        appId: String? = nil, command: [String], environment: [String: String] = [:],
        logFile: String? = nil
    ) {
        self.appId = appId
        self.command = command
        self.environment = environment
        self.logFile = logFile
    }
}

/// An application the session started.
package struct ControlLaunched: Codable, Equatable, Sendable {
    /// Its unit's name.
    package var unit: String
    /// Its main process, as the session's PID namespace numbers it; 0 when
    /// the application ended before the session saw it run.
    package var processId: Int32

    package init(unit: String, processId: Int32) {
        self.unit = unit
        self.processId = processId
    }
}
