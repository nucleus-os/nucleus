import Foundation
import Glibc
package import NucleusControlClient
import NucleusControlProtocol

/// Why a test session could not start or stop cleanly.
package struct TestSessionFailure: Error, CustomStringConvertible {
    package let description: String

    package init(_ description: String) {
        self.description = description
    }
}

/// A Nucleus session as it ships, on the test seat: `nucleus session` from
/// the runtime `collider run` assembles, displaying on a vkms device built for
/// it, rendering on the GPU's render node, and reading a uinput keyboard and
/// pointer, all assigned to the test seat so the desktop on `seat0` never sees
/// them. A test drives it through those devices and observes it through its
/// control socket.
///
/// ``run(connectors:_:)`` starts one, runs the test's body, and stops it,
/// whether the body returned or threw; a failure prints the session's log.
@MainActor
package final class TestSession {
    /// The seat the session and its devices belong to.
    package static let seat = "seat-nucleus-test"

    /// The session's keyboard and pointer.
    package let keyboard: TestSeatInputDevice
    package let pointer: TestSeatInputDevice
    /// The session's control socket.
    package let client: ControlClient
    /// The vkms device's primary node, which the session displays on.
    package let displayNode: String

    private let runtime: String
    private let connectors: Int
    private let directory: URL
    private let sessionID: String
    private let process: Process
    private var stopped = false

    /// Start a session on a vkms device with `connectors` connectors (1 to
    /// 4), run `body` with it, and stop it. The device and the input devices
    /// are gone, and no process of the session remains, when this returns or
    /// throws.
    package static func run<Result>(
        connectors: Int = 1,
        _ body: (TestSession) async throws -> Result
    ) async throws -> Result {
        let session = try await TestSession(connectors: connectors)
        let result: Result
        do {
            result = try await body(session)
        } catch {
            print(session.log)
            print(
                "--- frames at the failure ---\n\((try? session.client.send(.frames)).map { "\($0)" } ?? "<unanswered>")"
            )
            try? await session.stop()
            throw error
        }
        try await session.stop()
        return result
    }

    private init(connectors: Int) async throws {
        guard (1...4).contains(connectors) else {
            throw TestSessionFailure("a session has 1 to 4 connectors, not \(connectors)")
        }
        let environment = ProcessInfo.processInfo.environment
        guard let runtime = environment["NUCLEUS_TEST_SESSION_RUNTIME"],
            let renderNode = environment["NUCLEUS_TEST_DRM_RENDER_NODE"]
        else {
            throw TestSessionFailure(
                "NUCLEUS_TEST_SESSION_RUNTIME and NUCLEUS_TEST_DRM_RENDER_NODE are not set; "
                    + "session tests run in Collider's session-kms lane")
        }
        self.runtime = runtime
        self.connectors = connectors
        // libinput and the compositor read the devices when they start: a
        // sandboxed lane hears no udev announcement of a device added later.
        displayNode = try await Self.startVirtualDisplay(connectors: connectors)
        guard let keyboard = TestSeatInputDevice.keyboard(keys: Array(1...248)),
            let pointer = TestSeatInputDevice.pointer()
        else {
            try? await Self.stopVirtualDisplay(connectors: connectors)
            throw TestSessionFailure("uinput made no keyboard or pointer")
        }
        self.keyboard = keyboard
        self.pointer = pointer

        sessionID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nucleus-test-session-\(sessionID)")
        for path in ["", "home", "state"] {
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent(path), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        client = ControlClient(
            path: directory.appendingPathComponent("nucleus-\(sessionID)/control.sock").path)

        process = Process()
        process.executableURL = URL(fileURLWithPath: runtime + "/bin/nucleus")
        process.arguments = [
            "session", "--status-file", directory.appendingPathComponent("status").path,
            "--display-device", displayNode, "--render-device", renderNode, "--seat", Self.seat,
            "--startup-timeout-seconds", "60", "--", runtime + "/bin/NucleusCompositor",
        ]
        var variables = environment
        variables["XDG_RUNTIME_DIR"] = directory.path
        variables["HOME"] = directory.appendingPathComponent("home").path
        variables["NUCLEUS_SESSION_STATE_ROOT"] = directory.appendingPathComponent("state").path
        variables["NUCLEUS_SESSION_ID"] = sessionID
        variables["LIBSEAT_BACKEND"] = "noop"
        for name in [
            "WAYLAND_DISPLAY", "DISPLAY", "NUCLEUS_SESSION_RUNTIME_DIR", "NUCLEUS_CONTROL_SOCKET",
        ] {
            variables[name] = nil
        }
        process.environment = variables
        let logPath = directory.appendingPathComponent("session.log").path
        _ = FileManager.default.createFile(atPath: logPath, contents: nil)
        let log = try FileHandle(forWritingTo: URL(fileURLWithPath: logPath))
        process.standardOutput = log
        process.standardError = log
        do {
            try process.run()
            try await awaitMilestone("shellReady", timeoutSeconds: 90)
        } catch {
            print(self.log)
            try? await stop()
            throw error
        }
    }

    /// The session's log so far: the supervisor's, the compositor's, and the
    /// shell's output.
    package var log: String {
        let text =
            (try? String(
                contentsOf: directory.appendingPathComponent("session.log"), encoding: .utf8))
            ?? "<no log>"
        return "--- session \(sessionID) log ---\n\(text)--- end of session log ---"
    }

    /// The session's latest milestone from its status file.
    package var milestone: String? {
        guard
            let status = try? String(
                contentsOf: directory.appendingPathComponent("status"), encoding: .utf8)
        else { return nil }
        return status.split(separator: "\n").first { $0.hasPrefix("milestone=") }
            .map { String($0.dropFirst("milestone=".count)) }
    }

    private func awaitMilestone(_ wanted: String, timeoutSeconds: Double) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if milestone == wanted { return }
            if milestone == "failed" || !process.isRunning {
                throw TestSessionFailure(
                    "the session stopped before \(wanted): milestone \(milestone ?? "none")")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw TestSessionFailure("the session did not reach \(wanted) in \(timeoutSeconds) s")
    }

    /// Stop the session and remove its devices, then check that nothing of
    /// it remains: no process, no vkms device, no uinput device.
    package func stop() async throws {
        guard !stopped else { return }
        stopped = true
        if process.isRunning {
            kill(process.processIdentifier, SIGTERM)
            let deadline = Date().addingTimeInterval(20)
            while process.isRunning, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        var problems: [String] = []
        if process.isRunning {
            problems.append("the supervisor ignored SIGTERM for 20 s")
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
        let survivors = Self.processes(ofSession: sessionID)
        if !survivors.isEmpty {
            problems.append("session processes outlived it: \(survivors)")
            for survivor in survivors { kill(survivor, SIGKILL) }
        }
        do {
            try await Self.stopVirtualDisplay(connectors: connectors)
        } catch {
            problems.append("\(error)")
        }
        try? FileManager.default.removeItem(at: directory)
        if !problems.isEmpty {
            print(log)
            throw TestSessionFailure(problems.joined(separator: "; "))
        }
    }

    /// Processes whose environment names `sessionID`: the supervisor's
    /// children, and anything they started.
    package static func processes(ofSession sessionID: String) -> [pid_t] {
        let marker = Array("NUCLEUS_SESSION_ID=\(sessionID)".utf8)
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []
        return entries.compactMap { entry -> pid_t? in
            guard let pid = pid_t(entry), pid != getpid(),
                let environment = FileManager.default.contents(atPath: "/proc/\(entry)/environ")
            else { return nil }
            let found = environment.split(separator: 0).contains { Array($0) == marker }
            return found ? pid : nil
        }
    }

    // MARK: The virtual display

    private static func unit(_ connectors: Int) -> String { "nucleus-vkms@\(connectors).service" }

    /// The configfs device the unit builds.
    package static func virtualDisplayExists(connectors: Int) -> Bool {
        FileManager.default.fileExists(atPath: "/sys/kernel/config/vkms/nucleus-test-\(connectors)")
    }

    private static func startVirtualDisplay(connectors: Int) async throws -> String {
        try systemctl("start", unit(connectors))
        let pattern = "/sys/devices/faux/nucleus-test-\(connectors)/drm"
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let card = (try? FileManager.default.contentsOfDirectory(atPath: pattern))?
                .first(where: { $0.hasPrefix("card") })
            {
                let node = "/dev/dri/\(card)"
                let descriptor = unsafe open(node, O_RDWR | O_CLOEXEC)
                if descriptor >= 0 {
                    close(descriptor)
                    return node
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try? systemctl("stop", unit(connectors))
        throw TestSessionFailure(
            "the virtual display's primary node never became readable and writable")
    }

    private static func stopVirtualDisplay(connectors: Int) async throws {
        try systemctl("stop", unit(connectors))
        if virtualDisplayExists(connectors: connectors) {
            throw TestSessionFailure("the vkms device nucleus-test-\(connectors) remains")
        }
    }

    private static func systemctl(_ verb: String, _ unit: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/systemctl")
        process.arguments = ["--no-ask-password", verb, unit]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(
                decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw TestSessionFailure("systemctl \(verb) \(unit) failed: \(text)")
        }
    }
}
