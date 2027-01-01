#if os(Linux)
import Foundation
import Glibc
import Testing

/// A private session bus whose accessibility service starts and never
/// answers. An application on it connects, asks for the accessibility bus,
/// and hears nothing more, so its host loop waits with no timer and no bus
/// traffic to wake it. Without a bus the host retries its connection several
/// times a second.
final class SilentSessionBus {
    let address: String
    private let daemon = Process()
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bitmeadow-silent-bus-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        // The service outlives the daemon, so it ends by itself.
        try """
        [D-BUS Service]
        Name=org.a11y.Bus
        Exec=/usr/bin/sleep 30
        """.write(
            to: directory.appendingPathComponent("org.a11y.Bus.service"),
            atomically: true, encoding: .utf8)
        let configuration = directory.appendingPathComponent("session.conf")
        try """
        <busconfig>
          <type>session</type>
          <listen>unix:dir=\(directory.path)</listen>
          <auth>EXTERNAL</auth>
          <servicedir>\(directory.path)</servicedir>
          <policy context="default">
            <allow send_destination="*" eavesdrop="true"/>
            <allow eavesdrop="true"/>
            <allow own="*"/>
          </policy>
        </busconfig>
        """.write(to: configuration, atomically: true, encoding: .utf8)

        let output = Pipe()
        daemon.executableURL = URL(fileURLWithPath: "/usr/bin/dbus-daemon")
        daemon.arguments = [
            "--config-file=\(configuration.path)", "--nofork", "--nopidfile",
            "--print-address=1",
        ]
        daemon.standardOutput = output
        // The service inherits this, and must not hold the test's own open.
        daemon.standardError = FileHandle.nullDevice
        do {
            try daemon.run()
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        // The daemon prints its address once it listens, and the read ends
        // if it exits instead.
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        address = line.trimmingCharacters(in: .whitespacesAndNewlines)
        try #require(!address.isEmpty, "dbus-daemon did not start")
    }

    deinit {
        // The daemon can inherit a mask that blocks SIGTERM.
        if daemon.isRunning {
            kill(daemon.processIdentifier, SIGKILL)
            daemon.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: directory)
    }
}
#endif
