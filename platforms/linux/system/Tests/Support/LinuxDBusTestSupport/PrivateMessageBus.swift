import Foundation
import Glibc
@testable package import LinuxDBus

/// A message bus of the test's own. It starts no services and nothing else
/// connects to it, so what a test sees there it put there. A bus that does
/// not start throws: a test never passes for want of one.
///
/// The daemon ends with this owner, which must outlive its connections.
@MainActor
package final class PrivateMessageBus {
    package let address: String
    private let daemon: pid_t
    private let directory: URL

    package init() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bitmeadow-bus-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        do {
            (daemon, address) = try Self.start(in: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        self.directory = directory
    }

    isolated deinit {
        Self.stop(daemon)
        try? FileManager.default.removeItem(at: directory)
    }

    /// A client connection, which believes this is the `kind` bus.
    package func connect(as kind: DBusBus = .session) throws -> DBusConnection {
        DBusConnection(kind, testing: try open())
    }

    /// A transport connection, for the peer that serves a test's objects.
    package func open() throws -> SDBusConnection {
        try SDBusConnection(address: address)
    }

    private static func start(in directory: URL) throws -> (daemon: pid_t, address: String) {
        let configuration = directory.appendingPathComponent("bus.conf")
        try """
        <busconfig>
          <type>session</type>
          <listen>unix:dir=\(directory.path)</listen>
          <auth>EXTERNAL</auth>
          <policy context="default">
            <allow send_destination="*" eavesdrop="true"/>
            <allow eavesdrop="true"/>
            <allow own="*"/>
          </policy>
        </busconfig>
        """.write(to: configuration, atomically: true, encoding: .utf8)

        var ends: [Int32] = [-1, -1]
        guard unsafe pipe(&ends) == 0 else {
            throw DBusError(errno: -errno, while: "opening the test bus's output")
        }
        defer { close(ends[0]) }
        // The daemon keeps only the copy that is its standard output.
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        let daemon: pid_t
        do {
            defer { close(ends[1]) }
            daemon = try spawn(
                [
                    "/usr/bin/dbus-daemon", "--config-file=\(configuration.path)",
                    "--nofork", "--nopidfile", "--print-address=1",
                ], output: ends[1])
        }
        // The daemon prints its address once it listens, and the read ends
        // if it exits instead.
        let address = readLine(from: ends[0])
        guard !address.isEmpty else {
            stop(daemon)
            throw DBusError(
                name: "cloud.bitmeadow.DBus.Error.NoTestBus", message: "dbus-daemon did not start")
        }
        return (daemon, address)
    }

    /// Foundation's `Process` leaks a little on each run, which would fail the
    /// address sanitizer's lane, and it waits for an exit by polling.
    private static func spawn(_ command: [String], output: Int32) throws -> pid_t {
        var actions = unsafe posix_spawn_file_actions_t()
        unsafe posix_spawn_file_actions_init(&actions)
        defer { unsafe posix_spawn_file_actions_destroy(&actions) }
        unsafe posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO)

        var arguments = unsafe command.map { unsafe strdup($0) }
        unsafe arguments.append(nil)
        defer { for unsafe argument in unsafe arguments { unsafe free(argument) } }
        var environment: [UnsafeMutablePointer<CChar>?] = unsafe [nil]
        var process: pid_t = 0
        let result = unsafe posix_spawn(
            &process, command[0], &actions, nil, &arguments, &environment)
        guard result == 0 else {
            throw DBusError(errno: -result, while: "starting \(command[0])")
        }
        return process
    }

    private static func readLine(from descriptor: Int32) -> String {
        var line: [UInt8] = []
        var byte: UInt8 = 0
        while true {
            let count = unsafe read(descriptor, &byte, 1)
            if count < 0 && errno == EINTR { continue }
            guard count == 1, byte != UInt8(ascii: "\n") else { break }
            line.append(byte)
        }
        return String(decoding: line, as: UTF8.self)
    }

    private static func stop(_ daemon: pid_t) {
        // The daemon can inherit a mask that blocks SIGTERM.
        kill(daemon, SIGKILL)
        while waitpid(daemon, nil, 0) < 0 && errno == EINTR {}
    }
}
