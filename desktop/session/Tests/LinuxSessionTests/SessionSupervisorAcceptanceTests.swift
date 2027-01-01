import Foundation
import Glibc
import DesktopControlClient
import ControlProtocol
import BitmeadowPresentation
import IPCTransport
import BitmeadowSessionProtocol
import Testing

/// A session that `nucomp session` runs with fixture children, in a
/// directory that stands in for the login's runtime directory and home.
private final class SupervisorFixture {
    let directory: URL
    let controlCLI: URL
    let child: URL
    let statusFile: URL
    let configuration: SessionConfiguration
    let sessionID: String
    private var supervisorProcess: Process?

    init(configuration: SessionConfiguration = .defaults) throws {
        let products = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
        let child = products.appendingPathComponent("SessionFixture")
        let controlCLI = products.appendingPathComponent("nucomp")
        guard FileManager.default.isExecutableFile(atPath: child.path),
            FileManager.default.isExecutableFile(atPath: controlCLI.path)
        else {
            throw CocoaError(.fileNoSuchFile)
        }
        // Leave space in sockaddr_un for the session's nested sockets
        // under the runner's per-test temporary directory.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("session-\(UUID().uuidString)")
        for path in ["home", "state/config/bitmeadow"] {
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent(path),
                withIntermediateDirectories: true)
        }
        self.directory = directory
        self.controlCLI = controlCLI
        self.child = child
        self.statusFile = directory.appendingPathComponent("status")
        self.configuration = configuration
        sessionID = String(
            UUID().uuidString
                .replacingOccurrences(of: "-", with: "")
                .prefix(8))
    }

    func launch(
        compositorMode: String = "ready-wait",
        shellMode: String = "ready-wait",
        startupTimeoutSeconds: Int = 3
    ) throws -> Process {
        let process = Process()
        process.executableURL = controlCLI
        process.arguments =
            [
                "session", "--status-file", statusFile.path,
            ] + configurationArguments + [
                "--startup-timeout-seconds", String(startupTimeoutSeconds),
                "--shell", child.path,
                "--", child.path,
            ]
        var environment = ProcessInfo.processInfo.environment
        environment["BITMEADOW_SESSION_FIXTURE_DIRECTORY"] = directory.path
        environment["BITMEADOW_SESSION_FIXTURE_COMPOSITOR_MODE"] = compositorMode
        environment["BITMEADOW_SESSION_FIXTURE_SHELL_MODE"] = shellMode
        environment["BITMEADOW_SESSION_FIXTURE_COMMAND"] = controlCLI.path
        environment["XDG_RUNTIME_DIR"] = directory.path
        environment["HOME"] = directory.appendingPathComponent("home").path
        environment["BITMEADOW_SESSION_STATE_ROOT"] = directory.appendingPathComponent("state").path
        environment["BITMEADOW_SESSION_ID"] = sessionID
        process.environment = environment
        let log = directory.appendingPathComponent("supervisor.log")
        _ = FileManager.default.createFile(atPath: log.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: log)
        process.standardOutput = logHandle
        process.standardError = logHandle
        try process.run()
        supervisorProcess = process
        return process
    }

    func path(_ name: String) -> URL {
        directory.appendingPathComponent(name)
    }

    var controlSocketPath: String {
        directory
            .appendingPathComponent("bitmeadow-\(sessionID)")
            .appendingPathComponent("control.sock").path
    }

    func waitForFile(_ name: String, iterations: Int = 500) -> Bool {
        let path = path(name).path
        for _ in 0..<iterations {
            if FileManager.default.fileExists(atPath: path) { return true }
            if supervisorProcess?.isRunning == false { return false }
            usleep(10_000)
        }
        return false
    }

    func release(_ role: String) throws {
        try Data().write(to: path("release-\(role)"), options: .atomic)
    }

    func processID(_ role: String) throws -> pid_t {
        let value = try String(contentsOf: path("\(role)-pid"), encoding: .utf8)
        return try #require(pid_t(value))
    }

    func announcedProcessID(
        after message: String,
        iterations: Int = 500
    ) throws -> pid_t {
        for _ in 0..<iterations {
            if let log = try? String(
                contentsOf: path("supervisor.log"),
                encoding: .utf8),
                let line = log.split(separator: "\n").last(where: {
                    $0.contains(message)
                }),
                let suffix = line.range(of: message).map({ line[$0.upperBound...] }),
                let processID = pid_t(suffix)
            {
                return processID
            }
            usleep(10_000)
        }
        throw CocoaError(.fileNoSuchFile)
    }

    func controlSocketIdentity() throws -> (device: UInt64, inode: UInt64) {
        var metadata = stat()
        guard unsafe lstat(controlSocketPath, &metadata) == 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        return (UInt64(metadata.st_dev), UInt64(metadata.st_ino))
    }

    /// The supervisor's status file: one `key=value` line per field.
    /// The supervisor's status once it reaches `expected`, or its last status
    /// when it does not within `iterations` polls: the supervisor writes it
    /// after it handles a child's message, which can trail the child's own
    /// side effects.
    /// Wait for the status file to hold `expected`'s fields; the fields it
    /// holds then.
    func waitForStatus(
        _ expected: [String: String], iterations: Int = 500
    ) -> [String: String]? {
        func matches(_ current: [String: String]?) -> Bool {
            expected.allSatisfy { current?[$0.key] == $0.value }
        }
        for _ in 0..<iterations {
            let current = status()
            if matches(current) || supervisorProcess?.isRunning == false { return current }
            usleep(10_000)
        }
        return status()
    }

    func status() -> [String: String]? {
        guard let text = try? String(contentsOf: statusFile, encoding: .utf8) else {
            return nil
        }
        var fields: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let separator = line.firstIndex(of: "=") else { continue }
            fields[String(line[..<separator])] = String(line[line.index(after: separator)...])
        }
        return fields
    }

    /// The supervisor flags that carry this fixture's configuration.
    var configurationArguments: [String] {
        var arguments = [
            "--output-scale", String(configuration.outputScale),
        ]
        if configuration.enableVulkanValidation { arguments.append("--vulkan-validation") }
        if configuration.traceProtocol { arguments.append("--trace-protocol") }
        if configuration.traceDrmDemand { arguments.append("--trace-drm-demand") }
        for path in configuration.displayDevicePaths { arguments += ["--display-device", path] }
        if let path = configuration.renderDevicePath { arguments += ["--render-device", path] }
        if configuration.seat != SessionConfiguration.defaultSeat {
            arguments += ["--seat", configuration.seat]
        }
        if let path = configuration.wallpaperPath { arguments += ["--wallpaper", path] }
        if let path = configuration.xwaylandExecutablePath { arguments += ["--xwayland", path] }
        return arguments
    }

    /// Replace the session's configuration document, as an editor saves it.
    func writeConfiguration(_ source: String) throws {
        try Data(source.utf8).write(
            to: directory.appendingPathComponent("state/config/bitmeadow/config.json"),
            options: .atomic)
    }

    /// The contents of `name` once `predicate` accepts them.
    func waitForText(
        _ name: String,
        iterations: Int = 500,
        where predicate: (String) -> Bool = { _ in true }
    ) -> String? {
        for _ in 0..<iterations {
            if let text = try? String(contentsOf: path(name), encoding: .utf8),
                predicate(text)
            {
                return text
            }
            usleep(10_000)
        }
        return nil
    }

    /// What `nucomp session` logged so far.
    var sessionLog: String {
        (try? String(contentsOf: path("supervisor.log"), encoding: .utf8)) ?? "<unavailable>"
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    func runCLI(_ arguments: [String]) throws -> (
        status: Int32,
        stdout: String,
        stderr: String
    ) {
        let process = Process()
        process.executableURL = controlCLI
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["BITMEADOW_CONTROL_SOCKET"] = controlSocketPath
        process.environment = environment
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(
                decoding:
                    output.fileHandleForReading.readDataToEndOfFile(),
                as: UTF8.self),
            String(
                decoding:
                    errors.fileHandleForReading.readDataToEndOfFile(),
                as: UTF8.self)
        )
    }
}

/// Run `busctl` with `arguments`; its output, or a thrown description of
/// its failure.
private func busctl(_ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/busctl")
    process.arguments = arguments
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let errorText = String(
        decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw BusctlFailure(description: "busctl \(arguments.joined(separator: " ")): \(errorText)")
    }
    return text
}

private struct BusctlFailure: Error, CustomStringConvertible {
    let description: String
}

private func waitForExit(_ process: Process, iterations: Int = 500) -> Bool {
    for _ in 0..<iterations {
        if !process.isRunning {
            process.waitUntilExit()
            return true
        }
        usleep(10_000)
    }
    return false
}

private func stop(_ process: Process) {
    guard process.isRunning else {
        process.waitUntilExit()
        return
    }
    _ = kill(process.processIdentifier, SIGTERM)
    if !waitForExit(process, iterations: 300) {
        _ = kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
    }
}

private func processIsGone(_ processID: pid_t) -> Bool {
    errno = 0
    return kill(processID, 0) != 0 && errno == ESRCH
}

@Suite struct SessionSupervisorAcceptanceTests {
    @Test func compositorReadinessGatesShellAndBothReceiveOneConfiguration()
        throws
    {
        let configuration = try SessionConfiguration(
            outputScale: 1.75,
            enableVulkanValidation: true,
            displayDevicePaths: ["/dev/dri/card7", "/dev/dri/card8"],
            renderDevicePath: "/dev/dri/renderD129",
            seat: "seat-bitmeadow-test",
            wallpaperPath: "/tmp/acceptance-wallpaper.jpeg")
        let fixture = try SupervisorFixture(configuration: configuration)
        defer { fixture.remove() }
        let process = try fixture.launch(compositorMode: "wait-before-ready")
        defer { stop(process) }

        #expect(fixture.waitForFile("compositor-pid"))
        usleep(100_000)
        #expect(
            !FileManager.default.fileExists(
                atPath: fixture.path("shell-pid").path))
        try fixture.release("compositor")
        #expect(fixture.waitForFile("shell-ready"))
        let status = fixture.waitForStatus(["milestone": "shellReady", "role": "shell"])
        #expect(status?["milestone"] == "shellReady" && status?["role"] == "shell")
        // Each role runs in its own leaf of the session's cgroup.
        let cgroup = try #require(status?["cgroup"])
        #expect(cgroup.hasSuffix("/bitmeadow-session-\(fixture.sessionID)"))
        for role in ["compositor", "shell"] {
            let membership = try String(
                contentsOfFile: "/proc/\(try fixture.processID(role))/cgroup", encoding: .utf8)
            #expect(membership == "0::\(cgroup)/\(role)/1\n", "\(role): \(membership)")
        }

        let compositorConfiguration = try String(
            contentsOf: fixture.path("compositor-configuration"),
            encoding: .utf8)
        let shellConfiguration = try String(
            contentsOf: fixture.path("shell-configuration"),
            encoding: .utf8)
        #expect(compositorConfiguration == String(describing: configuration))
        #expect(shellConfiguration == String(describing: configuration))
        let compositorLive = try String(
            contentsOf: fixture.path("compositor-live-configuration"),
            encoding: .utf8)
        let shellLive = try String(
            contentsOf: fixture.path("shell-live-configuration"),
            encoding: .utf8)
        #expect(compositorLive == shellLive)
        #expect(compositorLive.hasSuffix(":1"))
        let compositorDisplay = try String(
            contentsOf: fixture.path("compositor-wayland-display"),
            encoding: .utf8)
        let shellDisplay = try String(
            contentsOf: fixture.path("shell-wayland-display"),
            encoding: .utf8)
        #expect(compositorDisplay != "<missing>")
        #expect(shellDisplay == compositorDisplay)

        let client = ControlClient(path: fixture.controlSocketPath)
        guard case .version(let version) = try client.send(.version) else {
            Issue.record("expected version response")
            return
        }
        #expect(version.configurationService.available)
        #expect(
            version.configurationService.version
                == "bitmeadow-configuration-schema 1")
        #expect(version.renderServer.version == "fixture-render-server 1")
        guard
            case .configuration(let current) =
                try client.send(.configuration)
        else {
            Issue.record("expected configuration response")
            return
        }
        #expect(current.configuredGeneration == 1)
        #expect(current.renderServerAppliedGeneration == 1)
        #expect(current.canonicalSource.contains("\"config_version\""))
        let outputResponse = try client.send(.outputs)
        guard case .outputs(let outputs) = outputResponse else {
            let log =
                (try? String(
                    contentsOf: fixture.path("supervisor.log"),
                    encoding: .utf8)) ?? "<unavailable>"
            Issue.record(
                "expected outputs response, got \(outputResponse); log: \(log)")
            return
        }
        #expect(outputs.outputs.map(\.name) == ["fixture-output"])
        #expect(outputs.appliedConfigurationGeneration == 1)
        guard case .binds(let binds) = try client.send(.binds) else {
            Issue.record("expected binds response")
            return
        }
        #expect(!binds.binds.isEmpty)
        #expect(binds.appliedConfigurationGeneration == 1)
        #expect(try client.send(.action(.closeWindow)) == .completed)
    }

    @Test func observationRequestsReachTheCompositor() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))
        let client = ControlClient(path: fixture.controlSocketPath)

        guard case .windows(let windows) = try client.send(.windows) else {
            Issue.record("expected windows response")
            return
        }
        #expect(windows.map(\.appId) == ["fixture.window"])
        #expect(windows.first?.frame == ControlRect(x: 10, y: 20, width: 300, height: 200))
        guard case .frames(let frames) = try client.send(.frames) else {
            Issue.record("expected frames response")
            return
        }
        #expect(frames.map(\.repaintWakes) == [4])
        #expect(frames.map(\.presentedFrames) == [3])

        let output = OutputID(rawValue: 1)
        let captured = try client.capture(ControlCaptureRequest(output: output, source: .writeback))
        guard case .success(let (capture, pixels)) = captured else {
            Issue.record("expected a capture, got \(captured)")
            return
        }
        #expect(capture.format == "XRGB8888")
        #expect(pixels == [0, 0, 255, 255, 255, 0, 0, 255])
        let missing = try client.capture(
            ControlCaptureRequest(output: OutputID(rawValue: 9), source: .composited))
        guard case .failure(let failure) = missing else {
            Issue.record("expected a capture failure")
            return
        }
        #expect(failure.code == .rejected)

        var first: ControlEvent?
        let ended = try client.watch(ControlWatch()) { event in
            first = event
            return false
        }
        #expect(ended == nil)
        #expect(first?.kind == .windowMapped)
        #expect(first?.window?.id == 7)

        let image = fixture.path("capture.ppm").path
        let cli = try fixture.runCLI(["msg", "capture", "1", image])
        #expect(cli.status == 0, "\(cli.stderr)")
        #expect(
            try Data(contentsOf: URL(fileURLWithPath: image))
                == Data(Array("P6\n2 1\n255\n".utf8) + [255, 0, 0, 0, 0, 255]))
        let listed = try fixture.runCLI(["msg", "windows", "--json"])
        #expect(listed.status == 0)
        #expect(listed.stdout.contains(#""appId":"fixture.window""#))

        // A recording writes its frames back to back and a timeline that
        // counts the frame it lost, beside the session's events.
        let recording = fixture.path("recording").path
        let recorded = try fixture.runCLI(["msg", "record", "1", recording, "--seconds", "1"])
        #expect(recorded.status == 0, "\(recorded.stderr)")
        #expect(
            try Data(contentsOf: URL(fileURLWithPath: recording + "/frames.bgra"))
                == Data(
                    [UInt8](repeating: 10, count: 16) + [UInt8](repeating: 20, count: 16)
                        + [UInt8](repeating: 40, count: 16)))
        let timeline =
            try JSONSerialization.jsonObject(
                with: Data(contentsOf: URL(fileURLWithPath: recording + "/timeline.json")))
            as? [String: Any]
        let recordedFrames = timeline?["frames"] as? [[String: Any]]
        #expect(recordedFrames?.compactMap { $0["frame"] as? Int } == [1, 2, 4])
        #expect(timeline?["lostFrames"] as? Int == 1)
        #expect(
            (timeline?["events"] as? [[String: Any]])?.first?["kind"] as? String
                == "window-mapped")
    }

    /// A watcher that stops reading is cut off with `watchOverflow` once its
    /// socket fills, and the session keeps answering everyone else.
    @Test func aWatcherThatFallsBehindIsEndedWithOverflow() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))
        let client = ControlClient(path: fixture.controlSocketPath)

        let slow = try PacketConnection.connect(path: fixture.controlSocketPath)
        try slow.send(
            ControlCoding.packet(
                ControlRequestEnvelope(
                    requestID: ControlRequestID(rawValue: 5),
                    request: .watch(ControlWatch(framesPerSecond: 1_000)))))
        // Leave the stream unread until the session has filled the socket.
        var answered = 0
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if case .windows = try client.send(.windows) { answered += 1 }
            usleep(50_000)
            if answered >= 20 { break }
        }
        #expect(answered >= 20)

        var last: ControlResponse?
        while let packet = try? slow.receive(maximumBytes: 1 << 20, maximumDescriptors: 0) {
            last = try ControlCoding.decoder().decode(
                ControlResponseEnvelope.self, from: Data(packet.bytes)
            ).response
            if case .error = last { break }
        }
        guard case .error(let failure) = last else {
            Issue.record(
                "expected the stream to end with an error, got \(String(describing: last))")
            return
        }
        #expect(failure.code == .watchOverflow)
        guard case .version = try client.send(.version) else {
            Issue.record("the session stopped answering")
            return
        }
    }

    @Test func malformedAndUnauthorizedPeersCannotDisruptTheBroker() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))

        let garbage = try PacketConnection.connect(
            path: fixture.controlSocketPath)
        try garbage.send(Array("not json".utf8))
        #expect(throws: (any Error).self) {
            _ = try garbage.receive(
                maximumBytes: 64 * 1024,
                maximumDescriptors: 0)
        }

        let oversized = try PacketConnection.connect(
            path: fixture.controlSocketPath)
        try oversized.send([UInt8](repeating: 0x7b, count: 64 * 1024 + 1))
        #expect(throws: (any Error).self) {
            _ = try oversized.receive(
                maximumBytes: 64 * 1024,
                maximumDescriptors: 0)
        }

        let descriptorBearing = try PacketConnection.connect(
            path: fixture.controlSocketPath)
        let descriptorEnvelope = ControlRequestEnvelope(
            requestID: ControlRequestID(rawValue: 91),
            request: .version)
        let duplicate = dup(STDIN_FILENO)
        defer { if duplicate >= 0 { _ = close(duplicate) } }
        try descriptorBearing.send(
            ControlCoding.packet(descriptorEnvelope),
            descriptors: [duplicate])
        let descriptorReply = try descriptorBearing.receive(
            maximumBytes: 64 * 1024,
            maximumDescriptors: 0)
        let decodedDescriptorReply = try ControlCoding.decoder().decode(
            ControlResponseEnvelope.self,
            from: Data(descriptorReply.bytes))
        #expect(
            decodedDescriptorReply.response
                == .error(
                    ControlFailure(
                        code: .invalidRequest,
                        message: "request carried unexpected descriptors")))

        let unsupported = try PacketConnection.connect(
            path: fixture.controlSocketPath)
        try unsupported.send(
            ControlCoding.packet(
                ControlRequestEnvelope(
                    protocolVersion: ControlProtocolVersion.current + 1,
                    requestID: ControlRequestID(rawValue: 92),
                    request: .version)))
        let unsupportedReply = try unsupported.receive(
            maximumBytes: 64 * 1024,
            maximumDescriptors: 0)
        let decodedUnsupported = try ControlCoding.decoder().decode(
            ControlResponseEnvelope.self,
            from: Data(unsupportedReply.bytes))
        guard
            case .error(let unsupportedFailure) =
                decodedUnsupported.response
        else {
            Issue.record("expected unsupported-version failure")
            return
        }
        #expect(unsupportedFailure.code == .unsupportedVersion)

        let client = ControlClient(path: fixture.controlSocketPath)
        #expect(
            try client.send(.replaceConfiguration("{}"))
                == .error(
                    ControlFailure(
                        code: .unauthorized,
                        message: "request requires an elevated capability")))
        #expect(
            try client.send(
                .replaceConfiguration("{}"), capabilityDescriptor: duplicate)
                == .error(
                    ControlFailure(
                        code: .unauthorized,
                        message: "elevated capability was not granted")))
        guard case .version = try client.send(.version) else {
            Issue.record("broker stopped after invalid peer traffic")
            return
        }
    }

    @Test func supervisorGrantedCapabilityAuthorizesOneMutationPath() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch(shellMode: "elevated-replace")
        defer { stop(process) }
        #expect(fixture.waitForFile("elevated-replace-result"))
        let result = try String(
            contentsOf: fixture.path("elevated-replace-result"),
            encoding: .utf8)
        #expect(result == "completed")

        let client = ControlClient(path: fixture.controlSocketPath)
        guard
            case .configuration(let snapshot) =
                try client.send(.configuration)
        else {
            Issue.record("expected configuration after elevated replacement")
            return
        }
        #expect(snapshot.configuredGeneration == 2)
        #expect(snapshot.renderServerAppliedGeneration == 1)
        #expect(snapshot.canonicalSource.contains("\"config_version\""))
    }

    @Test func commandLineClientIsAOneShotTypedPresentationClient() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))

        let version = try fixture.runCLI(["msg", "version"])
        #expect(version.status == 0)
        #expect(version.stdout.contains("fixture-render-server 1"))
        #expect(version.stderr.isEmpty)

        let configuration = try fixture.runCLI(["msg", "config"])
        #expect(configuration.status == 0)
        #expect(configuration.stdout.contains("\"config_version\""))

        let action = try fixture.runCLI(["msg", "close-window"])
        #expect(action.status == 0)
        #expect(action.stdout.isEmpty)
    }

    /// Every `nucomp msg` subcommand's exit code and output, which scripts
    /// depend on. The bodies of `config` and `binds` follow the defaults, so
    /// they are checked by content; the test prints the complete transcript
    /// between markers so two builds can be compared byte for byte.
    @Test func everyMessageSubcommandKeepsItsOutput() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        try fixture.writeConfiguration(#"{"input":{"keyboard":{"repeat_rate":51}}}"#)
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))

        var transcript = ""
        var complete = ""
        func record(_ arguments: [String]) throws {
            let result = try fixture.runCLI(["msg"] + arguments)
            let command =
                "$ nucomp msg \(arguments.joined(separator: " "))\n"
                + "status \(result.status)\n"
            complete += command + "stdout:\n\(result.stdout)stderr:\n\(result.stderr)"
            switch arguments.first {
            case "config":
                #expect(result.stdout.contains(#""repeat_rate" : 51"#))
                #expect(result.stdout.hasPrefix("{\n") && result.stdout.hasSuffix("}\n"))
                transcript += command + "stdout: canonical configuration\n"
            case "binds":
                #expect(result.stdout.hasPrefix("Super+T\tlaunch\n"))
                #expect(result.stdout.contains("Ctrl+Alt+Left\ttile\n"))
                transcript += command + "stdout: active bindings\n"
            default:
                transcript += command + "stdout:\n\(result.stdout)"
            }
            transcript += "stderr:\n\(result.stderr)"
        }
        for arguments in [
            [], ["version"], ["config"], ["reload"], ["outputs"], ["binds"],
            ["close-window"], ["minimize-window"], ["activate-window", "7"],
            ["activate-window", "8"], ["workspace", "2"], ["workspace", "0"],
            ["move-to-workspace", "3"], ["tile", "left"], ["tile", "sideways"],
        ] {
            try record(arguments)
        }
        try fixture.writeConfiguration("{")
        try record(["reload"])
        try record(["config"])
        print("BEGIN MESSAGE TRANSCRIPT\n\(complete)END MESSAGE TRANSCRIPT")
        #expect(transcript == Self.messageTranscript, "\(transcript)")
    }

    private static let messageTranscript = """
        $ nucomp msg 
        status 0
        stdout:
        control 2; render fixture-render-server 1
        stderr:
        $ nucomp msg version
        status 0
        stdout:
        control 2; render fixture-render-server 1
        stderr:
        $ nucomp msg config
        status 0
        stdout: canonical configuration
        stderr:
        $ nucomp msg reload
        status 0
        stdout:
        stderr:
        $ nucomp msg outputs
        status 0
        stdout:
        fixture-output\t1920x1080@60.0Hz\tscale 1.0\tat 0,0
        \tmode: 1920x1080@60.0Hz
        \trequested HDR false VRR auto
        stderr:
        $ nucomp msg binds
        status 0
        stdout: active bindings
        stderr:
        $ nucomp msg close-window
        status 0
        stdout:
        stderr:
        $ nucomp msg minimize-window
        status 0
        stdout:
        stderr:
        $ nucomp msg activate-window 7
        status 0
        stdout:
        stderr:
        $ nucomp msg activate-window 8
        status 64
        stdout:
        stderr:
        Error: compositor [rejected]: no window 8
        Usage: nucomp <subcommand>
          See 'nucomp --help' for more information.
        $ nucomp msg workspace 2
        status 0
        stdout:
        stderr:
        $ nucomp msg workspace 0
        status 64
        stdout:
        stderr:
        Error: workspace index is 1-based; got 0
        Usage: nucomp msg workspace <index>
          See 'nucomp msg workspace --help' for more information.
        $ nucomp msg move-to-workspace 3
        status 0
        stdout:
        stderr:
        $ nucomp msg tile left
        status 0
        stdout:
        stderr:
        $ nucomp msg tile sideways
        status 64
        stdout:
        stderr:
        Error: unknown direction 'sideways'; expected one of left, right, top, \
        bottom, top-left, top-right, bottom-left, bottom-right, maximize
        Usage: nucomp <subcommand>
          See 'nucomp --help' for more information.
        $ nucomp msg reload
        status 0
        stdout:
        unclosed '{'
        stderr:
        $ nucomp msg config
        status 0
        stdout: canonical configuration
        stderr:

        """

    @Test func shellExitRestartsTheShellWithoutReplacingTheBroker()
        throws
    {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch(
            shellMode: "exit-after-session-ready-once")
        defer { stop(process) }
        #expect(fixture.waitForFile("compositor-pid"))
        let compositorPID = try fixture.processID("compositor")
        #expect(fixture.waitForFile("shell-restarted"))
        var attachmentCount = 0
        for _ in 0..<500 {
            if let source = try? String(
                contentsOf: fixture.path("shell-attachment-count"),
                encoding: .utf8),
                let count = Int(source),
                count >= 2
            {
                attachmentCount = count
                break
            }
            usleep(10_000)
        }
        #expect(attachmentCount >= 2)
        #expect(try fixture.processID("compositor") == compositorPID)
        let replacementShellPID = try fixture.processID("shell")
        #expect(
            fixture.waitForFile(
                "shell-policy-endpoint-\(replacementShellPID)"))
        // The replacement starts into a fresh leaf: no child is ever started
        // into a cgroup that was killed, which some kernels kill at birth.
        let cgroup = try #require(fixture.status()?["cgroup"])
        let membership = try String(
            contentsOfFile: "/proc/\(replacementShellPID)/cgroup", encoding: .utf8)
        #expect(membership == "0::\(cgroup)/shell/2\n", "\(membership)")
        #expect(!FileManager.default.fileExists(atPath: "/sys/fs/cgroup\(cgroup)/shell/1"))
        #expect(process.isRunning)
        guard
            case .version = try ControlClient(
                path: fixture.controlSocketPath
            ).send(.version)
        else {
            Issue.record("control broker did not survive shell restart")
            return
        }
    }

    @Test func compositorExitReattachesANewRenderOwner() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch(
            compositorMode:
                "exit-after-session-ready-once-with-restart-delay")
        defer { stop(process) }
        #expect(fixture.waitForFile("compositor-exited-once"))
        let socketIdentity = try fixture.controlSocketIdentity()
        var observedAbsence = false
        for _ in 0..<100 {
            let response = try ControlClient(
                path: fixture.controlSocketPath
            ).send(.outputs)
            if case .error(let failure) = response,
                failure.code == .ownerUnavailable
            {
                observedAbsence = true
                break
            }
            usleep(2_000)
        }
        #expect(observedAbsence)
        let restarted = fixture.waitForFile("compositor-restarted")
        if !restarted {
            let log =
                (try? String(
                    contentsOf: fixture.path("supervisor.log"),
                    encoding: .utf8)) ?? "<unavailable>"
            Issue.record("render owner did not restart; log: \(log)")
        }
        #expect(restarted)
        #expect(process.isRunning)
        let replacementSocketIdentity = try fixture.controlSocketIdentity()
        #expect(replacementSocketIdentity.device == socketIdentity.device)
        #expect(replacementSocketIdentity.inode == socketIdentity.inode)
        guard
            case .version(let version) = try ControlClient(
                path: fixture.controlSocketPath
            ).send(.version)
        else {
            Issue.record("control broker did not survive render restart")
            return
        }
        #expect(version.renderServer.available)
        guard
            case .outputs(let outputs) = try ControlClient(
                path: fixture.controlSocketPath
            ).send(.outputs)
        else {
            Issue.record("the relaunched compositor did not answer")
            return
        }
        #expect(outputs.outputs.map(\.name) == ["fixture-output"])
    }

    /// The lock is the last thing the compositor says before it dies, behind
    /// messages the supervisor has not read.
    @Test func aCompositorReplacingOneThatDiedLockedStartsLocked() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch(compositorMode: "lock-and-exit-once")
        defer { stop(process) }
        try #require(fixture.waitForText("compositor-lock") == "unlocked")
        #expect(
            fixture.waitForText("compositor-lock") { $0 == "locked" } != nil,
            "\(fixture.sessionLog)")
        #expect(process.isRunning)
    }

    @Test func anEditReachesBothChildrenWithoutARelaunch() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))
        let compositorPID = try fixture.processID("compositor")
        let shellPID = try fixture.processID("shell")
        let initial = try #require(fixture.waitForText("compositor-live-configuration"))
        #expect(initial.hasSuffix(":1"))

        try fixture.writeConfiguration(#"{"input":{"keyboard":{"repeat_rate":51}}}"#)

        let epoch = initial.dropLast(2)
        let edited = String(epoch) + ":2"
        #expect(fixture.waitForText("compositor-live-configuration") { $0 == edited } != nil)
        #expect(fixture.waitForText("shell-live-configuration") { $0 == edited } != nil)
        #expect(try fixture.processID("compositor") == compositorPID)
        #expect(try fixture.processID("shell") == shellPID)
    }

    @Test func anInvalidEditKeepsTheLastGenerationInBothChildren() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        try fixture.writeConfiguration(#"{"input":{"keyboard":{"repeat_rate":51}}}"#)
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))
        let valid = try #require(fixture.waitForText("shell-live-configuration"))

        try fixture.writeConfiguration("{")

        for role in ["compositor", "shell"] {
            let diagnostics = fixture.waitForText("\(role)-configuration-diagnostics")
            #expect(diagnostics?.hasPrefix(valid + ":") == true, "\(role)")
            #expect(diagnostics?.hasSuffix(":0") == false, "\(role)")
            #expect(fixture.waitForText("\(role)-live-configuration") == valid, "\(role)")
        }
    }

    @Test func relaunchedChildrenReceiveTheCurrentGeneration() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))
        let initial = try #require(fixture.waitForText("shell-live-configuration"))
        try fixture.writeConfiguration(#"{"input":{"keyboard":{"repeat_rate":51}}}"#)
        let edited = String(initial.dropLast(2)) + ":2"
        #expect(fixture.waitForText("compositor-live-configuration") { $0 == edited } != nil)
        #expect(fixture.waitForText("shell-live-configuration") { $0 == edited } != nil)

        // A relaunched shell subscribes to the edited generation.
        let shellPID = try fixture.processID("shell")
        try FileManager.default.removeItem(at: fixture.path("shell-live-configuration"))
        try #require(kill(shellPID, SIGKILL) == 0)
        try #require(fixture.waitForText("shell-live-configuration") == edited)
        let replacementShellPID = try fixture.processID("shell")
        try #require(replacementShellPID != shellPID)

        // A relaunched compositor, and the shell relaunched with it, do too.
        let compositorPID = try fixture.processID("compositor")
        for role in ["compositor", "shell"] {
            try FileManager.default.removeItem(at: fixture.path("\(role)-live-configuration"))
        }
        try #require(kill(compositorPID, SIGKILL) == 0)
        #expect(fixture.waitForText("compositor-live-configuration") == edited)
        #expect(fixture.waitForText("shell-live-configuration") == edited)
        #expect(try fixture.processID("compositor") != compositorPID)
        #expect(try fixture.processID("shell") != replacementShellPID)
        #expect(process.isRunning, "\(fixture.sessionLog)")
    }

    @Test(arguments: [
        ("shell", SessionFailureReason.shellExitedRepeatedly),
        ("compositor", SessionFailureReason.compositorExitedRepeatedly),
    ])
    func aChildThatExitsAfterEveryStartEndsTheSession(
        _ role: String, _ reason: SessionFailureReason
    ) throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process =
            role == "shell"
            ? try fixture.launch(shellMode: "exit-after-ready")
            : try fixture.launch(compositorMode: "exit-after-peer-ready")
        defer { stop(process) }
        try #require(waitForExit(process, iterations: 1_000), "the session ended")
        let log =
            (try? String(contentsOf: fixture.path("supervisor.log"), encoding: .utf8)) ?? ""
        #expect(process.terminationStatus == 1)
        #expect(fixture.status()?["milestone"] == "failed")
        #expect(fixture.status()?["reason"] == String(describing: reason), "\(log)")
        let starts = log.split(separator: "\n").filter { $0.contains("spawned \(role) pid=") }
        // The last compositor died, so another run clears what it left on the
        // displays. One the session itself ended is judged by its status.
        if role == "compositor" {
            #expect(fixture.waitForFile("display-color", iterations: 1))
            #expect(starts.count == 3, "\(role) started \(starts.count) times")
        } else {
            #expect(starts.count == 2, "\(role) started \(starts.count) times")
        }
    }

    /// A compositor whose user quit is not replaced: the session ends, as a
    /// success.
    @Test func quittingTheCompositorEndsTheSession() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch(compositorMode: "quit-after-peer-ready")
        defer { stop(process) }
        try #require(waitForExit(process, iterations: 1_000), "the session ended")
        #expect(process.terminationStatus == 0)
        #expect(fixture.status()?["milestone"] == "terminating")
        let starts = fixture.sessionLog.split(separator: "\n").filter {
            $0.contains("spawned compositor pid=")
        }
        #expect(starts.count == 1, "\(fixture.sessionLog)")
    }

    @Test func launchedClientsSeeTheSessionContract() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))
        #expect(
            fixture.waitForText("shell-session-validation")
                == "status 0\nnucomp session: the environment matches the session contract\n")
    }

    /// `nucomp msg launch` starts an application in a unit of its own,
    /// with the session's environment, its output in the log it names; the
    /// session's end ends it.
    @Test func aLaunchRunsTheApplicationInItsOwnUnitUntilTheSessionEnds() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))
        let log = fixture.path("launched.log").path
        let launched = try fixture.runCLI([
            "msg", "launch", "--app-id", "cloud.bitmeadow.Test-Sleeper", "--env",
            "BITMEADOW_TEST_MARK=marked",
            "--log", log, "--", "sh", "-c",
            "echo \"$BITMEADOW_SESSION_ID $BITMEADOW_TEST_MARK\"; exec sleep 600",
        ])
        #expect(launched.status == 0, "\(launched.stderr)")
        let fields = launched.stdout.split(whereSeparator: \.isWhitespace)
        try #require(fields.count == 2, "\(launched.stdout)")
        let unit = String(fields[0])
        let processID = try #require(pid_t(fields[1]))
        try #require(processID > 0, "the sleeper must still be running: \(launched.stdout)")
        #expect(unit.hasPrefix("app-bitmeadow-cloud.bitmeadow.Test\\x2dSleeper@"))
        #expect(unit.hasSuffix(".service"))
        let membership = try String(contentsOfFile: "/proc/\(processID)/cgroup", encoding: .utf8)
        #expect(membership.hasSuffix("/app-graphical.slice/\(unit)\n"), "\(membership)")
        #expect(
            fixture.waitForText("launched.log", where: { !$0.isEmpty })
                == "\(fixture.sessionID) marked\n")

        stop(process)
        var ended = false
        for _ in 0..<500 where !ended {
            ended = kill(processID, 0) == -1 && errno == ESRCH
            if !ended { usleep(10_000) }
        }
        #expect(ended, "the session's end ended the application")
    }

    @Test func aLaunchWithUnopenableOutputFails() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        try #require(fixture.waitForFile("shell-ready"))
        // A directory cannot be opened for append. The manager may
        // collect this failed unit before the next property read.
        let failed = try fixture.runCLI([
            "msg", "launch", "--log", fixture.directory.path, "--", "true",
        ])
        #expect(failed.status != 0)
        #expect(failed.stdout.isEmpty)
        let ended = try fixture.runCLI(["msg", "launch", "true"])
        #expect(ended.status == 0, "\(ended.stderr)")
    }

    @Test func aLaunchWithAMissingInterpreterFails() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        try #require(fixture.waitForFile("shell-ready"))

        // The executable passes path lookup. Only execve discovers the missing interpreter.
        let script = fixture.path("broken-script")
        try "#!/no-such-bitmeadow-interpreter\n".write(
            to: script, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let failed = try fixture.runCLI(["msg", "launch", script.path])
        #expect(failed.status != 0)
        #expect(failed.stdout.isEmpty)
    }

    @Test func aLaunchOfAMissingExecutableFails() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))
        let missing = try fixture.runCLI(["msg", "launch", "bitmeadow-no-such-program"])
        #expect(missing.status != 0)
        #expect(missing.stderr.contains("is not on the session's PATH"), "\(missing.stderr)")
    }

    /// The session runs its own accessibility bus: `org.a11y.Bus` on the
    /// session bus names it, and the AT-SPI registry it activates runs in the
    /// session's cgroup, not as a unit of the user's systemd manager.
    @Test func theAccessibilityBusAndItsRegistryRunInTheSession() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))
        let runtime = fixture.path("bitmeadow-\(fixture.sessionID)").path
        let accessibilityBus = "unix:path=\(runtime)/at-spi-bus"

        let address = try busctl([
            "--address=unix:path=\(runtime)/bus", "call", "org.a11y.Bus", "/org/a11y/bus",
            "org.a11y.Bus", "GetAddress",
        ])
        #expect(address == "s \"\(accessibilityBus)\"\n")
        let enabled = try busctl([
            "--address=unix:path=\(runtime)/bus", "get-property", "org.a11y.Bus",
            "/org/a11y/bus", "org.a11y.Status", "IsEnabled",
        ])
        #expect(enabled == "b false\n")

        // A call activates the registry; its process is the bus's child.
        _ = try busctl([
            "--address=\(accessibilityBus)", "call", "org.a11y.atspi.Registry",
            "/org/a11y/atspi/registry", "org.freedesktop.DBus.Peer", "Ping",
        ])
        let owner = try busctl([
            "--address=\(accessibilityBus)", "call", "org.freedesktop.DBus",
            "/org/freedesktop/DBus", "org.freedesktop.DBus",
            "GetConnectionUnixProcessID", "s", "org.a11y.atspi.Registry",
        ])
        let fields = owner.split(whereSeparator: \.isWhitespace)
        let registry = try #require(fields.count == 2 ? pid_t(fields[1]) : nil, "\(owner)")
        let busDaemon = try fixture.announcedProcessID(after: "accessibility bus ready pid=")
        let cgroup = try String(contentsOfFile: "/proc/\(registry)/cgroup", encoding: .utf8)
        let busCgroup = try String(contentsOfFile: "/proc/\(busDaemon)/cgroup", encoding: .utf8)
        #expect(cgroup == busCgroup, "registry in \(cgroup), bus in \(busCgroup)")
    }

    @Test func theSessionBusExitingEndsTheSession() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        #expect(fixture.waitForFile("shell-ready"))
        let runtime = fixture.path("bitmeadow-\(fixture.sessionID)")
        #expect(FileManager.default.fileExists(atPath: runtime.appendingPathComponent("bus").path))

        _ = kill(try fixture.announcedProcessID(after: "session bus ready pid="), SIGKILL)

        try #require(waitForExit(process, iterations: 1_000), "the session ended")
        #expect(process.terminationStatus == 1)
        #expect(
            fixture.status()?["reason"] == "the session bus exited",
            "\((try? String(contentsOf: fixture.path("supervisor.log"), encoding: .utf8)) ?? "")")
        #expect(!FileManager.default.fileExists(atPath: runtime.path))
    }

    @Test func aFailedPortalMountLeavesNoRuntimeDirectory() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        defer { stop(process) }
        try #require(fixture.waitForFile("shell-ready"))
        let runtime = fixture.path("bitmeadow-\(fixture.sessionID)")
        try FileManager.default.createDirectory(
            at: runtime.appendingPathComponent("doc"), withIntermediateDirectories: false)
        _ = kill(process.processIdentifier, SIGTERM)
        try #require(waitForExit(process, iterations: 1_000))
        #expect(process.terminationStatus == 128 + SIGTERM)
        #expect(!FileManager.default.fileExists(atPath: runtime.path))
    }

    @Test func supervisorSignalRetiresBothProcessGroups() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        #expect(fixture.waitForFile("shell-ready"))
        let compositorPID = try fixture.processID("compositor")
        let shellPID = try fixture.processID("shell")

        _ = kill(process.processIdentifier, SIGTERM)
        #expect(waitForExit(process))
        #expect(process.terminationStatus == 128 + SIGTERM)
        #expect(processIsGone(compositorPID))
        #expect(processIsGone(shellPID))
    }

    @Test func malformedReadinessFailsTheSessionWithoutOrphans() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch(shellMode: "malformed-readiness")
        #expect(fixture.waitForFile("shell-pid"))
        let compositorPID = try fixture.processID("compositor")
        let shellPID = try fixture.processID("shell")
        #expect(waitForExit(process))
        #expect(process.terminationStatus == 1)
        #expect(fixture.status()?["milestone"] == "failed")
        #expect(
            fixture.status()?["reason"]
                == String(describing: SessionFailureReason.shellReadinessInvalid))
        #expect(processIsGone(compositorPID))
        #expect(processIsGone(shellPID))
    }

    @Test func startupDeadlinePreventsAnInfiniteCompositorStall() throws {
        let fixture = try SupervisorFixture()
        defer { fixture.remove() }
        let process = try fixture.launch(
            compositorMode: "wait-before-ready",
            startupTimeoutSeconds: 1)
        #expect(fixture.waitForFile("compositor-pid"))
        let compositorPID = try fixture.processID("compositor")
        #expect(waitForExit(process, iterations: 300))
        #expect(process.terminationStatus == 1)
        #expect(
            !FileManager.default.fileExists(
                atPath: fixture.path("shell-pid").path))
        #expect(fixture.status()?["milestone"] == "failed")
        #expect(
            fixture.status()?["reason"]
                == String(describing: SessionFailureReason.compositorStartupTimedOut))
        #expect(processIsGone(compositorPID))
    }
}
