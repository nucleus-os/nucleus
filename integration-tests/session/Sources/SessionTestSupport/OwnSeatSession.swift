import Foundation
import Glibc

/// A session supervisor run on the machine's own seat: a login at a free VT
/// through `nucleus-test-session@.service`, which opens a logind session on
/// `seat0` and runs the script the harness wrote for that VT, made the seat's
/// active session while the user's own waits on its VT.
@MainActor
struct OwnSeatSession {
    /// The seat the session runs on.
    static let seat = "seat0"

    /// The VT the unit logs in on.
    let vt: Int
    /// The logind session the unit opened.
    let logindSession: String
    /// The seat's active session before this one, which gets the seat back.
    let previousSession: String
    /// The script the unit's launcher runs.
    let script: URL
    /// The unit's main process: the launcher, which execs the script, which
    /// execs the supervisor.
    let mainProcess: pid_t

    /// Whether the unit's main process still runs.
    var isRunning: Bool {
        guard kill(mainProcess, 0) == 0,
            let stat = try? String(contentsOfFile: "/proc/\(mainProcess)/stat", encoding: .utf8),
            let close = stat.lastIndex(of: ")")
        else { return false }
        return !stat[stat.index(after: close)...].hasPrefix(" Z")
    }

    /// The unit running the session.
    var unit: String { Self.unit(vt) }

    private static func unit(_ vt: Int) -> String { "nucleus-test-session@\(vt).service" }

    /// Start `executable` with `arguments` and `environment` on a free VT,
    /// writing its output to `log`, and make its logind session the seat's
    /// active one. On failure nothing of it remains and the seat is handed
    /// back.
    static func start(
        executable: String, arguments: [String], environment: [String: String], log: URL
    ) async throws -> OwnSeatSession {
        let previous = try await activeSession()
        guard !previous.isEmpty else {
            throw TestSessionFailure("\(seat) has no active session to hand back afterwards")
        }
        let vt = try await freeVT()
        let script = try writeScript(
            vt: vt, executable: executable, arguments: arguments, environment: environment,
            log: log)
        do {
            try await run("/usr/bin/systemctl", ["--no-ask-password", "start", unit(vt)])
            let main = try await output(
                "/usr/bin/systemctl", ["show", unit(vt), "--property=MainPID", "--value"]
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let mainProcess = pid_t(main), mainProcess > 0 else {
                throw TestSessionFailure("\(unit(vt)) has no main process: \(main)")
            }
            let session = try await awaitLogindSession(onVT: vt)
            try await activate(session)
            return OwnSeatSession(
                vt: vt, logindSession: session, previousSession: previous, script: script,
                mainProcess: mainProcess)
        } catch {
            try? await run("/usr/bin/systemctl", ["--no-ask-password", "stop", unit(vt)])
            try? await activate(previous)
            try? FileManager.default.removeItem(at: script)
            throw error
        }
    }

    /// Stop the unit, which stops the supervisor and then anything left in
    /// it, and hand the seat back. Returns what went wrong.
    func stop() async -> [String] {
        var problems: [String] = []
        do {
            try await Self.run("/usr/bin/systemctl", ["--no-ask-password", "stop", unit])
        } catch {
            problems.append("\(error)")
        }
        do {
            try await Self.activate(previousSession)
        } catch {
            problems.append("\(error)")
        }
        try? FileManager.default.removeItem(at: script)
        return problems
    }

    /// The seat's active logind session.
    static func activeSession() async throws -> String {
        try await output(
            "/usr/bin/loginctl", ["show-seat", seat, "--property=ActiveSession", "--value"]
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Make `session` the seat's active one, as switching to its VT does, and
    /// wait until it is.
    static func activate(_ session: String) async throws {
        try await run("/usr/bin/loginctl", ["activate", session])
        try await awaitActive(session)
    }

    /// The virtual terminal of logind's `session`, if it has one.
    static func terminal(of session: String) async throws -> Int? {
        try await sessions().first { $0.id == session }?.vt
    }

    /// Wait until `session` is the seat's active one.
    static func awaitActive(_ session: String) async throws {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if try await activeSession() == session { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw TestSessionFailure("\(seat) did not make session \(session) active in 10 s")
    }

    /// The first VT from 8 that no logind session holds.
    private static func freeVT() async throws -> Int {
        let held = Set(try await sessions().compactMap(\.vt))
        guard let vt = (8...63).first(where: { !held.contains($0) }) else {
            throw TestSessionFailure("every VT from 8 to 63 holds a session")
        }
        return vt
    }

    /// Each logind session's ID and the VT its TTY is, if it has one.
    private static func sessions() async throws -> [(id: String, vt: Int?)] {
        let text = try await output("/usr/bin/loginctl", ["list-sessions", "--json=short"])
        guard
            let entries = try JSONSerialization.jsonObject(with: Data(text.utf8))
                as? [[String: Any]]
        else { throw TestSessionFailure("loginctl list-sessions printed no JSON list: \(text)") }
        return entries.compactMap { entry in
            guard let id = entry["session"] as? String else { return nil }
            let tty = entry["tty"] as? String ?? ""
            return (id, tty.hasPrefix("tty") ? Int(tty.dropFirst(3)) : nil)
        }
    }

    /// Wait for the logind session the unit opens on `vt`.
    private static func awaitLogindSession(onVT vt: Int) async throws -> String {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let session = try await sessions().first(where: { $0.vt == vt }) {
                return session.id
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw TestSessionFailure("\(unit(vt)) opened no logind session on tty\(vt) in 10 s")
    }

    /// Write the script the unit's launcher runs for `vt`, into the directory
    /// the launcher reads: one of this user's, which only this user can write.
    /// It keeps the logind session's own variables and takes the test's for
    /// everything else, so the session finds the runtime as a child would.
    private static func writeScript(
        vt: Int, executable: String, arguments: [String], environment: [String: String], log: URL
    ) throws -> URL {
        let directory = URL(fileURLWithPath: "/tmp/nucleus-seat-test-\(getuid())")
        var info = stat()
        if unsafe lstat(directory.path, &info) != 0 {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
        } else if info.st_mode & S_IFMT != S_IFDIR || info.st_uid != getuid()
            || info.st_mode & 0o777 != 0o700
        {
            throw TestSessionFailure(
                "\(directory.path) must be a directory of this user's with mode 700")
        }
        // The logind session's own: what pam_systemd and the unit set.
        let kept: Set<String> = [
            "XDG_SESSION_ID", "XDG_SESSION_TYPE", "XDG_SESSION_CLASS", "XDG_SEAT", "XDG_VTNR",
            "DBUS_SESSION_BUS_ADDRESS", "LIBSEAT_BACKEND", "NUCLEUS_TEST_SEAT", "PWD", "OLDPWD",
            "SHLVL", "_",
        ]
        func quoted(_ text: String) -> String {
            "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        func isName(_ name: String) -> Bool {
            guard let first = name.unicodeScalars.first,
                first == "_" || CharacterSet.letters.contains(first)
            else { return false }
            return name.unicodeScalars.allSatisfy {
                $0 == "_" || ($0.isASCII && CharacterSet.alphanumerics.contains($0))
            }
        }
        var lines = ["#!/bin/sh", "unset LIBSEAT_BACKEND NUCLEUS_TEST_SEAT"]
        for (name, value) in environment.sorted(by: { $0.key < $1.key })
        where !kept.contains(name) && isName(name) {
            lines.append("export \(name)=\(quoted(value))")
        }
        lines.append(
            "exec " + ([executable] + arguments).map(quoted).joined(separator: " ")
                + " >\(quoted(log.path)) 2>&1")
        let script = directory.appendingPathComponent("tty\(vt)")
        try FileManager.default.removeItem(atPath: script.path, ifPresent: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }

    /// Run a command, failing with its output unless it exits 0.
    private static func run(_ executable: String, _ arguments: [String]) async throws {
        _ = try await output(executable, arguments)
    }

    /// Run a command and return its standard output and error, failing
    /// unless it exits 0.
    private static func output(_ executable: String, _ arguments: [String]) async throws -> String {
        let log = FileManager.default.temporaryDirectory
            .appendingPathComponent("nucleus-test-command-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: log) }
        let process = try TestProcess(
            executable: executable, arguments: arguments,
            environment: ProcessInfo.processInfo.environment, log: log)
        guard await process.wait(seconds: 45) else {
            await process.stop(grace: 1)
            throw TestSessionFailure("\(executable) \(arguments) did not finish in 45 s")
        }
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        guard process.termination == "exited 0" else {
            throw TestSessionFailure(
                "\(executable) \(arguments.joined(separator: " ")) \(process.termination ?? "failed"): \(text)"
            )
        }
        return text
    }
}

extension FileManager {
    fileprivate func removeItem(atPath path: String, ifPresent: Bool) throws {
        guard fileExists(atPath: path) else { return }
        try removeItem(atPath: path)
    }
}
