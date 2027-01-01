import Foundation
import Glibc
import LinuxSessionC
import VulkanDeviceLossLayer
package import BitmeadowConfig
package import DesktopControlClient
package import ControlProtocol
package import BitmeadowPresentation

/// Why a test session could not start or stop cleanly.
package struct TestSessionFailure: Error, CustomStringConvertible {
    package let description: String

    package init(_ description: String) {
        self.description = description
    }
}

/// What of the compositor's GPU work a test stops.
package enum RenderDeviceStall: String, Sendable {
    /// A queue submission never returns, as a driver call that hangs.
    case submission
    /// The work runs, but the driver reports none of it finished.
    case completion
}

/// Where a test session runs, as the lane names it in
/// `BITMEADOW_TEST_SESSION_TIER`.
package enum TestSessionTier: String, Sendable {
    /// vkms displays and uinput devices on the test seat, which the desktop
    /// on `seat0` never sees.
    case kms
    /// This machine's own GPU, connectors, and `seat0`, from a VT with a
    /// logind session, while the user's desktop waits on its own VT.
    case seat
}

/// A Bitmeadow session as it ships: `nucomp session` from the runtime
/// `collider run` assembles, rendering on the GPU's render node and reading a
/// uinput keyboard and pointer. A test drives it through those devices and
/// observes it through its control socket.
///
/// In the KMS tier it displays on one or two vkms devices built for it, and
/// it and its devices belong to the test seat. In the seat tier it runs from a free VT
/// through `bitmeadow-test-session@.service`, with a logind session on `seat0`,
/// displaying on the machine's own connectors; its devices exist only while
/// it is the seat's active session.
///
/// ``run(connectors:_:)`` starts one, runs the test's body, and stops it,
/// whether the body returned or threw; a failure prints the session's log.
@MainActor
package final class TestSession {
    /// The test seat this process has, which the KMS tier's session and
    /// devices belong to. A lane runs one process on each.
    nonisolated package static let seat =
        ProcessInfo.processInfo.environment["BITMEADOW_TEST_SEAT"] ?? "seat-bitmeadow-test-1"

    /// The seat's number, which starts the names of its devices.
    nonisolated static var seatNumber: Substring { seat.dropFirst("seat-bitmeadow-test-".count) }

    /// The tier the lane runs.
    nonisolated package static var tier: TestSessionTier {
        TestSessionTier(
            rawValue: ProcessInfo.processInfo.environment["BITMEADOW_TEST_SESSION_TIER"] ?? "")
            ?? .kms
    }

    /// Whether the run's timings are measurements, which only the machine's
    /// own display gives: there the GPU works for a display it drives. A
    /// test then collects enough samples for a distribution and judges how
    /// smoothly frames arrive. On virtual displays it judges behavior alone,
    /// from the few samples its checks need.
    nonisolated package static var measures: Bool { tier == .seat }

    /// Print a measurement where the run takes any.
    nonisolated package static func report(_ measurement: @autoclosure () -> String) {
        if measures { print(measurement()) }
    }

    /// Whether the user confirmed the run at the machine and can act on a
    /// test's request, such as unplugging a display.
    nonisolated package static var attended: Bool {
        ProcessInfo.processInfo.environment["BITMEADOW_TEST_ATTENDED"] == "1"
    }

    /// The session's keyboard and pointer.
    package private(set) var keyboard: TestSeatInputDevice
    package private(set) var pointer: TestSeatInputDevice
    /// The session's touchpad, touchscreen or pen, when the test asked for one.
    package let surface: TestSeatInputDevice?
    /// The session's control socket.
    package let client: ControlClient
    /// The vkms devices' primary nodes, which a KMS-tier session displays on,
    /// in the order the session names them; empty on the seat tier.
    package private(set) var displayNodes: [String] = []

    private let runtime: String
    /// Each vkms device's connector count, which names the device.
    private let devices: [Int]
    /// The names of the virtual displays' connectors, the first device's
    /// first, each device's in its order; empty on the seat tier. The kernel
    /// numbers connectors of one type across every device, so a session's
    /// first connector need not be `Virtual-1`. A configuration names them
    /// `@CONNECTOR-1@` onward.
    package private(set) var connectorNames: [String] = []
    private let directory: URL
    /// The directory the device-loss layer reads requests from, when the
    /// session's programs load it.
    private let deviceLossRequests: URL?
    private let sessionID: String
    private let supervisor: Supervisor
    private var stopped = false
    private(set) var clients: [TestClient] = []

    /// The GPU pipeline caches the last session that stopped cleanly wrote.
    /// A session starts with them, as a login starts with the caches the
    /// login before it left, so it compiles only what its build changed: a
    /// session with none spends about four seconds compiling before it is
    /// ready. They live in the temporary directory, so the first session
    /// after a restart of the machine starts without them.
    private static let keptPipelineCaches = FileManager.default.temporaryDirectory
        .appendingPathComponent("bitmeadow-session-pipelines")

    /// Where a session whose state is in `directory` keeps its pipeline caches.
    private static func pipelineCaches(in directory: URL) -> URL {
        directory.appendingPathComponent("state/cache/bitmeadow/pipelines")
    }

    /// Copy every pipeline cache in `source` into `destination`, each
    /// written beside its name and renamed onto it, so a reader never meets
    /// part of one. A cache that cannot be copied is left out: the session
    /// compiles what it lacks.
    private static func copyPipelineCaches(from source: URL, to destination: URL, as id: String) {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: source.path) else { return }
        try? files.createDirectory(at: destination, withIntermediateDirectories: true)
        for name in names where name.hasSuffix(".vkpipelines") {
            let staged = destination.appendingPathComponent(".\(name).\(id)")
            try? files.removeItem(at: staged)
            guard (try? files.copyItem(at: source.appendingPathComponent(name), to: staged)) != nil
            else { continue }
            if unsafe rename(staged.path, destination.appendingPathComponent(name).path) != 0 {
                try? files.removeItem(at: staged)
            }
        }
    }

    /// How the harness runs the session's supervisor.
    private enum Supervisor {
        /// A child of the test process.
        case child(TestProcess)
        /// The main process of a test session unit on a VT.
        case unit(OwnSeatSession)
    }

    /// Start a session on a vkms device with `connectors` connectors (1 to
    /// 4), run `body` with it, and stop it. The devices and the input
    /// devices are gone, and no process of the session remains, when this
    /// returns or throws.
    ///
    /// - Parameter secondDeviceConnectors: the connectors of a second vkms
    ///   device the session drives beside the first, copying from the same
    ///   GPU; a count other than `connectors`, which names each device. KMS
    ///   tier only.
    /// - Parameter configuration: the session's `config.json`, or nil for
    ///   the built-in configuration.
    /// - Parameter deviceLoss: whether the session's programs load the
    ///   device-loss layer, through which ``losingRenderDevice(_:)`` loses
    ///   the compositor's render device. KMS tier only.
    /// - Parameter surface: a touchpad, touchscreen or pen the session has
    ///   beside its keyboard and pointer.
    /// - Parameter unplugged: the connectors, counted as ``connectorNames``
    ///   lists them, that are already unplugged when the session starts;
    ///   ``plug(connector:)`` connects one. KMS tier only.
    package static func run<Result>(
        connectors: Int = 1,
        secondDeviceConnectors: Int? = nil,
        configuration: String? = nil,
        wallpaper: TestWallpaper = .solid,
        shell: String? = nil,
        deviceLoss: Bool = false,
        unplugged: Set<Int> = [],
        surface: TestSeatInputDevice.Surface? = nil,
        _ body: (TestSession) async throws -> Result
    ) async throws -> Result {
        let session = try await TestSession(
            devices: [connectors] + (secondDeviceConnectors.map { [$0] } ?? []),
            configuration: configuration, wallpaper: wallpaper, shell: shell,
            deviceLoss: deviceLoss, unplugged: unplugged, surface: surface)
        let result: Result
        do {
            result = try await body(session)
        } catch {
            print(session.log)
            for client in session.clients { print(client.report) }
            for node in session.displayNodes {
                print("--- holders of \(node): \(Self.holders(of: node)) ---")
            }
            print(
                "--- frames at the failure ---\n\((try? session.client.send(.frames)).map { "\($0)" } ?? "<unanswered>")"
            )
            try? await session.stop()
            throw error
        }
        try await session.stop()
        return result
    }

    private init(
        devices: [Int], configuration: String?, wallpaper pattern: TestWallpaper, shell: String?,
        deviceLoss: Bool, unplugged: Set<Int>, surface wanted: TestSeatInputDevice.Surface?
    ) async throws {
        guard devices.allSatisfy({ (1...4).contains($0) }) else {
            throw TestSessionFailure("a vkms device has 1 to 4 connectors, not \(devices)")
        }
        guard unplugged.allSatisfy({ (0..<devices.reduce(0, +)).contains($0) }) else {
            throw TestSessionFailure("the session has no connector among \(unplugged.sorted())")
        }
        guard Set(devices).count == devices.count else {
            throw TestSessionFailure(
                "a session's vkms devices each have a connector count of their own: \(devices)")
        }
        let environment = ProcessInfo.processInfo.environment
        guard let runtime = environment["BITMEADOW_TEST_SESSION_RUNTIME"],
            let renderNode = environment["BITMEADOW_TEST_DRM_RENDER_NODE"]
        else {
            throw TestSessionFailure(
                "BITMEADOW_TEST_SESSION_RUNTIME and BITMEADOW_TEST_DRM_RENDER_NODE are not set; "
                    + "session tests run in Collider's session-kms and session-seat lanes")
        }
        let tier = Self.tier
        if tier == .seat, devices != [1] || !unplugged.isEmpty {
            throw TestSessionFailure("the seat tier runs on the machine's own connectors")
        }
        // The layer stands between the compositor and its driver, which a
        // session on this machine's own display would measure.
        if tier == .seat, deviceLoss {
            throw TestSessionFailure("only a KMS-tier session loses its render device")
        }
        self.runtime = runtime
        self.devices = devices

        let made = try Self.makeSessionDirectory()
        sessionID = made.id
        directory = made.directory
        deviceLossRequests = deviceLoss ? directory.appendingPathComponent("device-loss") : nil
        Self.copyPipelineCaches(
            from: Self.keptPipelineCaches, to: Self.pipelineCaches(in: directory), as: sessionID)
        client = ControlClient(
            path: directory.appendingPathComponent("bitmeadow-\(sessionID)/control.sock").path)

        // A wallpaper of the harness's own, so nothing in the developer's home
        // reaches the session and captures have a known background.
        let wallpaper = directory.appendingPathComponent("wallpaper.bmp")
        try pattern.bitmap.write(to: wallpaper)
        // The role installs Xwayland, and a session started for a developer
        // always names it, so the session under test serves X11 clients too.
        var arguments = [
            "session", "--status-file", directory.appendingPathComponent("status").path,
            "--wallpaper", wallpaper.path, "--xwayland", "/usr/bin/Xwayland",
        ]
        var variables = Self.sessionVariables(
            environment, directory: directory, sessionID: sessionID)
        if let deviceLossRequests {
            try variables.merge(
                Self.deviceLossVariables(in: directory, requests: deviceLossRequests)
            ) { $1 }
        }
        if let shell {
            arguments += ["--shell", shell]
            variables["BITMEADOW_SESSION_FIXTURE_DIRECTORY"] = directory.path
        }

        switch tier {
        case .kms:
            // The session finds the keyboard and pointer when it starts, as it
            // finds devices present at login: a sandboxed lane hears no udev
            // announcement of a device added later.
            var displayNodes: [String] = []
            for connectors in devices {
                do {
                    displayNodes.append(try await Self.startVirtualDisplay(connectors: connectors))
                } catch {
                    for started in devices.prefix(displayNodes.count) {
                        try? await Self.stopVirtualDisplay(connectors: started)
                    }
                    throw error
                }
            }
            connectorNames = displayNodes.flatMap(Self.connectorNames(of:))
            do {
                for index in unplugged.sorted() {
                    try await Self.systemctl("start", Self.unplugUnit(index, devices: devices))
                }
            } catch {
                for connectors in devices {
                    try? await Self.stopVirtualDisplay(connectors: connectors)
                }
                throw error
            }
            if let configuration {
                try Self.write(configuration, naming: connectorNames, in: directory)
            }
            guard let keyboard = TestSeatInputDevice.keyboard(),
                let pointer = TestSeatInputDevice.pointer(),
                case let surface = wanted.flatMap({ TestSeatInputDevice.surface($0) }),
                wanted == nil || surface != nil
            else {
                for connectors in devices {
                    try? await Self.stopVirtualDisplay(connectors: connectors)
                }
                throw TestSessionFailure("uinput did not make the session's input devices")
            }
            self.displayNodes = displayNodes
            self.keyboard = keyboard
            self.pointer = pointer
            self.surface = surface
            // vkms renders nothing: the lane's GPU renders for each device.
            for node in displayNodes { arguments += ["--display-device", node] }
            arguments += ["--render-device", renderNode, "--seat", Self.seat]
            variables["LIBSEAT_BACKEND"] = "noop"
            arguments += [
                "--startup-timeout-seconds", "60", "--", runtime + "/bin/BitmeadowCompositor",
            ]
            supervisor = .child(
                try TestProcess(
                    executable: runtime + "/bin/nucomp", arguments: arguments,
                    environment: variables,
                    log: directory.appendingPathComponent("session.log")))
        case .seat:
            if let configuration { try Self.write(configuration, naming: [], in: directory) }
            arguments += [
                "--startup-timeout-seconds", "60", "--", runtime + "/bin/BitmeadowCompositor",
            ]
            let own = try await OwnSeatSession.start(
                executable: runtime + "/bin/nucomp", arguments: arguments,
                environment: variables, log: directory.appendingPathComponent("session.log"))
            // The devices exist only while the session is the seat's active
            // one, so the desktop waiting on its VT never reads them.
            guard
                let keyboard = TestSeatInputDevice.keyboard(onVT: own.vt),
                let pointer = TestSeatInputDevice.pointer(onVT: own.vt),
                case let surface = wanted.flatMap({
                    TestSeatInputDevice.surface($0, onVT: own.vt)
                }),
                wanted == nil || surface != nil
            else {
                _ = await own.stop()
                throw TestSessionFailure("uinput did not make the session's input devices")
            }
            self.keyboard = keyboard
            self.pointer = pointer
            self.surface = surface
            supervisor = .unit(own)
        }
        do {
            try await awaitMilestone("shellReady", timeoutSeconds: 90, failingOnExit: true)
            if case .unit = supervisor { try await awaitInputDevices() }
        } catch {
            print(self.log)
            try? await stop()
            throw error
        }
    }

    /// A new session's identity and the directory that holds its runtime
    /// files, home and state, each open to its owner alone.
    private static func makeSessionDirectory() throws -> (id: String, directory: URL) {
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bitmeadow-test-session-\(id)")
        for path in ["", "home", "state"] {
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent(path), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        return (id, directory)
    }

    /// The environment `nucomp session` runs in: the test's own, with the
    /// session's runtime directory, home and state in `directory`, and
    /// nothing that points at the developer's desktop.
    private static func sessionVariables(
        _ environment: [String: String], directory: URL, sessionID: String
    ) -> [String: String] {
        var variables = environment
        variables["XDG_RUNTIME_DIR"] = directory.path
        variables["HOME"] = directory.appendingPathComponent("home").path
        variables["BITMEADOW_SESSION_STATE_ROOT"] = directory.appendingPathComponent("state").path
        variables["BITMEADOW_SESSION_ID"] = sessionID
        for name in [
            "WAYLAND_DISPLAY", "DISPLAY", "BITMEADOW_SESSION_RUNTIME_DIR",
            "BITMEADOW_CONTROL_SOCKET",
        ] {
            variables[name] = nil
        }
        return variables
    }

    /// The environment that has the session's programs load the device-loss
    /// layer, through a manifest in `directory` that names the layer's
    /// library, and read their requests from `requests`.
    private static func deviceLossVariables(
        in directory: URL, requests: URL
    ) throws -> [String: String] {
        guard let library = unsafe vulkan_device_loss_layer_library() else {
            throw TestSessionFailure("the device-loss layer's library has no path")
        }
        let path = unsafe String(cString: library)
        guard path.hasPrefix("/") else {
            throw TestSessionFailure(
                "the device-loss layer's library is at \(path), not a full path")
        }
        let layers = directory.appendingPathComponent("vulkan-layers")
        for created in [layers, requests] {
            try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
        }
        let manifest: [String: Any] = [
            "file_format_version": "1.2.0",
            "layer": [
                "name": VULKAN_DEVICE_LOSS_LAYER_NAME, "type": "GLOBAL", "library_path": path,
                "api_version": "1.4.0", "implementation_version": "1",
                "description": "Loses a device when a session test asks",
            ],
        ]
        // The loader takes any key after "layer" for a second layer and
        // rejects the manifest, so "layer" sorts last.
        try JSONSerialization.data(withJSONObject: manifest, options: .sortedKeys)
            .write(to: layers.appendingPathComponent("device-loss.json"))
        return [
            "VK_ADD_LAYER_PATH": layers.path,
            "VK_LOADER_LAYERS_ENABLE": VULKAN_DEVICE_LOSS_LAYER_NAME,
            VULKAN_DEVICE_LOSS_DIRECTORY_VARIABLE: requests.path,
        ]
    }

    /// How `nucomp session` ended when it did not start, and what it printed.
    package struct RefusedStart {
        /// `exited N` or `killed by signal N`.
        package let termination: String
        /// The supervisor's and the compositor's output, as a terminal shows it.
        package let output: String
    }

    /// Run `nucomp session` on a vkms device of one connector, naming
    /// `renderDevice(displayNode)` to render for it, and wait for the session
    /// to end on its own, as one does whose devices the compositor refuses.
    /// A session still running after 60 s is stopped and fails the call. The
    /// vkms device is gone when this returns or throws. KMS tier only.
    package static func refusedStart(
        renderDevice: (_ displayNode: String) -> String
    ) async throws -> RefusedStart {
        let environment = ProcessInfo.processInfo.environment
        guard let runtime = environment["BITMEADOW_TEST_SESSION_RUNTIME"] else {
            throw TestSessionFailure(
                "BITMEADOW_TEST_SESSION_RUNTIME is not set; session tests run in Collider's "
                    + "session-kms lane")
        }
        let (sessionID, directory) = try makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("session.log")
        let displayNode = try await startVirtualDisplay(connectors: 1)
        var variables = sessionVariables(environment, directory: directory, sessionID: sessionID)
        variables["LIBSEAT_BACKEND"] = "noop"
        let process: TestProcess
        do {
            process = try TestProcess(
                executable: runtime + "/bin/nucomp",
                arguments: [
                    "session", "--display-device", displayNode,
                    "--render-device", renderDevice(displayNode), "--seat", seat,
                    "--startup-timeout-seconds", "60", "--", runtime + "/bin/BitmeadowCompositor",
                ],
                environment: variables, log: log)
        } catch {
            try? await stopVirtualDisplay(connectors: 1)
            throw error
        }
        let ended = await process.wait(seconds: 60)
        if !ended { await process.stop(grace: 20) }
        let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        try await stopVirtualDisplay(connectors: 1)
        guard ended, let termination = process.termination else {
            throw TestSessionFailure("the session ran for 60 s instead of refusing:\n\(output)")
        }
        return RefusedStart(termination: termination, output: output)
    }

    /// Wait until the compositor added the session's keyboard and pointer,
    /// which it hears of from udev in the seat tier.
    private func awaitInputDevices() async throws {
        let devices = [keyboard, pointer] + [surface].compactMap { $0 }
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let text =
                (try? String(
                    contentsOf: directory.appendingPathComponent("session.log"), encoding: .utf8))
                ?? ""
            if devices.allSatisfy({ text.contains("added \($0.name) ") }) {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw TestSessionFailure(
            "the compositor did not add each of \(devices.map(\.name))")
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

    private func awaitMilestone(
        _ wanted: String, timeoutSeconds: Double, failingOnExit: Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if milestone == wanted { return }
            if failingOnExit, milestone == "failed" || !isRunning {
                throw TestSessionFailure(
                    "the session stopped before \(wanted): milestone \(milestone ?? "none")")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw TestSessionFailure("the session did not reach \(wanted) in \(timeoutSeconds) s")
    }

    /// Stop the session and remove its devices, then check that nothing of
    /// it remains: no process, no vkms device, no uinput device. A seat-tier
    /// session hands the seat back to the session that was active before.
    package func stop() async throws {
        guard !stopped else { return }
        stopped = true
        var problems: [String] = []
        keyboard.remove()
        pointer.remove()
        surface?.remove()
        switch supervisor {
        case .child(let process):
            process.send(SIGTERM)
            if !(await process.wait(seconds: 20)) {
                // Where the supervisor's threads sleep, and what the
                // session still holds, name what it waits for.
                var held = [process.processID]
                if let cgroup { held += Self.processes(inCgroup: cgroup) }
                var seen = Set<pid_t>()
                let waiting = held.filter { seen.insert($0).inserted }.map(Self.describeWaiting)
                problems.append(
                    "the supervisor ignored SIGTERM for 20 s; it and its session: \(waiting)")
                await process.stop(grace: 0)
            }
        case .unit(let own):
            problems += await own.stop()
        }
        // The session ends the applications it launched.
        let ending = Date().addingTimeInterval(10)
        while clients.contains(where: \.isRunning), Date() < ending {
            try? await Task.sleep(for: .milliseconds(50))
        }
        for client in clients where client.isRunning {
            problems.append("\(client.executable) in \(client.unit) outlived the session")
        }
        // The session removes its cgroup as it ends. One that remains is
        // reported, and whatever it holds is killed through it.
        if let cgroup, Self.cgroupExists(cgroup) {
            let survivors = Self.processes(inCgroup: cgroup)
            problems.append(
                "the session left its cgroup \(cgroup) behind, holding "
                    + "\(survivors.map(Self.describe))")
            Self.removeCgroup(cgroup)
        }
        if case .child = supervisor {
            for connectors in devices {
                do {
                    try await Self.stopVirtualDisplay(connectors: connectors)
                } catch {
                    problems.append("\(error)")
                }
            }
        }
        // The session's log outlives it, for a test that failed after the
        // session itself stopped cleanly.
        let kept = FileManager.default.temporaryDirectory
            .appendingPathComponent("bitmeadow-session-logs")
        try? FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        let keptLog = kept.appendingPathComponent("\(sessionID).log")
        try? FileManager.default.removeItem(at: keptLog)
        try? FileManager.default.copyItem(
            at: directory.appendingPathComponent("session.log"), to: keptLog)
        print("session \(sessionID) log kept at \(keptLog.path)")
        // A session that stopped cleanly wrote its pipeline caches whole.
        if problems.isEmpty {
            Self.copyPipelineCaches(
                from: Self.pipelineCaches(in: directory), to: Self.keptPipelineCaches,
                as: sessionID)
        }
        // Read before the directory that holds it goes.
        let log = log
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            problems.append("the session left \(directory.path) behind: \(error)")
        }
        if !problems.isEmpty {
            print(log)
            throw TestSessionFailure(problems.joined(separator: "; "))
        }
    }

    private static let cgroupMount = "/sys/fs/cgroup"

    /// Every process in the cgroup `path` and the cgroups under it.
    package static func processes(inCgroup path: String) -> [pid_t] {
        let directory = cgroupMount + path
        var found =
            ((try? String(contentsOfFile: directory + "/cgroup.procs", encoding: .utf8)) ?? "")
            .split(separator: "\n").compactMap { pid_t($0) }
        for child in Self.childCgroups(of: path) {
            found += processes(inCgroup: child)
        }
        return found
    }

    private static func childCgroups(of path: String) -> [String] {
        let directory = cgroupMount + path
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        return entries.filter {
            var isDirectory: ObjCBool = false
            return unsafe FileManager.default.fileExists(
                atPath: directory + "/" + $0, isDirectory: &isDirectory) && isDirectory.boolValue
        }.map { path + "/" + $0 }
    }

    private static func cgroupExists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: cgroupMount + path)
    }

    /// Kill everything in the cgroup `path`, wait for it to empty, and remove
    /// it with the cgroups under it.
    private static func removeCgroup(_ path: String) {
        try? Data("1".utf8).write(
            to: URL(fileURLWithPath: cgroupMount + path + "/cgroup.kill"))
        let deadline = Date().addingTimeInterval(5)
        while !processes(inCgroup: path).isEmpty, Date() < deadline {
            usleep(10_000)
        }
        func remove(_ path: String) {
            for child in childCgroups(of: path) { remove(child) }
            _ = unsafe rmdir(cgroupMount + path)
        }
        remove(path)
    }

    /// The parent of `processID`, from `/proc/<pid>/stat`.
    private static func parentProcessID(of processID: pid_t) -> pid_t? {
        guard
            let stat = try? String(contentsOfFile: "/proc/\(processID)/stat", encoding: .utf8),
            let close = stat.lastIndex(of: ")")
        else { return nil }
        // After the command's closing parenthesis: state, then the parent.
        let fields = stat[stat.index(after: close)...].split(separator: " ")
        return fields.count > 1 ? pid_t(fields[1]) : nil
    }

    /// `pid (command) parent N: arguments`, for a report.
    static func describe(_ processID: pid_t) -> String {
        let command =
            (try? String(contentsOfFile: "/proc/\(processID)/comm", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
        let arguments =
            (FileManager.default.contents(atPath: "/proc/\(processID)/cmdline")
                .map {
                    String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "\0", with: " ")
                })
            ?? ""
        let parent = parentProcessID(of: processID).map(String.init) ?? "?"
        return "\(processID) (\(command)) parent \(parent): \(arguments.prefix(160))"
    }

    /// `describe`, with the kernel function each of the process's threads
    /// sleeps in, for a report of a process that did not exit.
    static func describeWaiting(_ processID: pid_t) -> String {
        let tasks =
            (try? FileManager.default.contentsOfDirectory(atPath: "/proc/\(processID)/task")) ?? []
        let channels = tasks.sorted().map { task in
            let channel =
                (try? String(
                    contentsOfFile: "/proc/\(processID)/task/\(task)/wchan", encoding: .utf8))
                ?? "?"
            return channel.isEmpty || channel == "0" ? "running" : channel
        }
        return describe(processID) + " threads in \(channels)"
    }

    // MARK: Clients and observation

    /// The runtime the session runs from, whose `bin` holds `nucomp`.
    package var runtimePrefix: String { runtime }

    /// The session's runtime directory, where its Wayland socket is.
    package var runtimeDirectory: String {
        directory.appendingPathComponent("bitmeadow-\(sessionID)").path
    }

    /// Where the session looks for its user's icon and cursor themes.
    package var iconsDirectory: URL { directory.appendingPathComponent("state/data/icons") }

    /// Replace the running session's `config.json`, which it reads again.
    package func configure(_ configuration: String) throws {
        try Self.write(configuration, naming: connectorNames, in: directory)
    }

    /// Write the `config.json` of the session in `directory`, with each
    /// `@CONNECTOR-1@` onward replaced by its connector's name.
    private static func write(
        _ configuration: String, naming connectors: [String], in directory: URL
    ) throws {
        var configuration = configuration
        for (index, name) in connectors.enumerated() {
            configuration = configuration.replacingOccurrences(
                of: "@CONNECTOR-\(index + 1)@", with: name)
        }
        let file = directory.appendingPathComponent("state/config/bitmeadow/config.json")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(configuration.utf8).write(to: file, options: .atomic)
    }

    /// Launch `executable` as an application of the session, which runs it
    /// in a unit of its own with the session's application environment and
    /// `environment` over it, and ends it with the session.
    package func launch(
        _ executable: String, arguments: [String] = [], environment extra: [String: String] = [:]
    ) throws -> TestClient {
        let log = directory.appendingPathComponent("client-\(clients.count).log")
        _ = FileManager.default.createFile(atPath: log.path, contents: nil)
        let response = try client.send(
            .launch(
                ControlLaunch(
                    command: [executable] + arguments, environment: extra, logFile: log.path)))
        guard case .launched(let launched) = response else {
            throw TestSessionFailure(
                "the session answered the launch of \(executable) with \(response)")
        }
        let launchedClient = TestClient(executable: executable, launched: launched, log: log)
        clients.append(launchedClient)
        return launchedClient
    }

    /// The session's windows.
    package func windows() throws -> [ControlWindow] {
        guard case .windows(let windows) = try client.send(.windows) else {
            throw TestSessionFailure("the session answered windows with something else")
        }
        return windows
    }

    /// Wait up to `timeoutSeconds` for a window `matching` and return it.
    package func awaitWindow(
        timeoutSeconds: Double = 20, _ matching: (ControlWindow) -> Bool
    ) async throws -> ControlWindow {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if let window = try windows().first(where: matching) { return window }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw TestSessionFailure(
            "no window matched in \(timeoutSeconds) s; windows: \((try? windows()) ?? [])")
    }

    /// The session's outputs.
    package func outputs() throws -> [ControlOutput] {
        guard case .outputs(let outputs) = try client.send(.outputs) else {
            throw TestSessionFailure("the session answered outputs with something else")
        }
        return outputs.outputs
    }

    /// The session's per-output frame counts and latest presentations.
    package func frames() throws -> [ControlOutputFrames] {
        guard case .frames(let frames) = try client.send(.frames) else {
            throw TestSessionFailure("the session answered frames with something else")
        }
        return frames
    }

    /// Wait until `output` presents nothing for `quiet` seconds: its clients
    /// have stopped committing and nothing on it animates. Throws when it is
    /// still presenting after `within` seconds, which an idle output never
    /// is.
    package func awaitQuiet(
        _ output: OutputID, quiet: TimeInterval = 0.5, within: TimeInterval = 10
    ) async throws {
        let deadline = Date().addingTimeInterval(within)
        var last = try frames().first { $0.output == output }?.presentedFrames
        var since = Date()
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            let now = try frames().first { $0.output == output }?.presentedFrames
            if now != last {
                last = now
                since = Date()
            } else if Date().timeIntervalSince(since) >= quiet {
                return
            }
        }
        throw TestSessionFailure(
            "output \(output.rawValue) still presented frames after \(Int(within)) seconds")
    }

    /// Run a key binding's action, as its key chord would.
    package func perform(_ action: BindAction) throws {
        let response = try client.send(.action(action))
        guard case .completed = response else {
            throw TestSessionFailure("the session answered \(action.name) with \(response)")
        }
    }

    /// Lose the compositor's render device while `drive` makes it draw. The
    /// compositor's next queue submission, once the work submitted before it
    /// finished, reports `VK_ERROR_DEVICE_LOST`, and so does every later use
    /// of that device, as when its driver loses it. Throws when the
    /// compositor submitted nothing before `drive` returned. A session
    /// started with `deviceLoss` only.
    package func losingRenderDevice<Value>(_ drive: () async throws -> Value) async throws
        -> Value
    {
        guard let deviceLossRequests else {
            throw TestSessionFailure("the session was started without the device-loss layer")
        }
        let request = deviceLossRequests.appendingPathComponent("BitmeadowCompositor").path
        guard FileManager.default.createFile(atPath: request, contents: nil) else {
            throw TestSessionFailure("could not ask for a device loss at \(request)")
        }
        defer { try? FileManager.default.removeItem(atPath: request) }
        let value = try await drive()
        guard !FileManager.default.fileExists(atPath: request) else {
            throw TestSessionFailure(
                "the compositor submitted no work while it was to lose its device")
        }
        return value
    }

    /// Stop the compositor's render device as `stall` names, from its next
    /// queue submission on, which takes the request. The process never gets
    /// the device back. A session started with `deviceLoss` only.
    package func stallRenderDevice(_ stall: RenderDeviceStall) throws {
        guard let deviceLossRequests else {
            throw TestSessionFailure("the session was started without the device-loss layer")
        }
        let request = deviceLossRequests.appendingPathComponent(
            "BitmeadowCompositor" + VULKAN_DEVICE_LOSS_STALL_SUFFIX
        ).path
        guard
            FileManager.default.createFile(atPath: request, contents: Data(stall.rawValue.utf8))
        else {
            throw TestSessionFailure("could not stall the render device at \(request)")
        }
    }

    /// Have the compositor's devices fail to import the DMA-BUF of every
    /// image `width` by `height` they create while `body` runs, as a driver
    /// fails that cannot take the buffer. A session started with
    /// `deviceLoss` only.
    package func refusingImports<Value>(
        width: Int, height: Int, _ body: () async throws -> Value
    ) async throws -> Value {
        guard let deviceLossRequests else {
            throw TestSessionFailure("the session was started without the device-loss layer")
        }
        let request = deviceLossRequests.appendingPathComponent(
            "BitmeadowCompositor" + VULKAN_DEVICE_LOSS_REFUSAL_SUFFIX
        ).path
        guard
            FileManager.default.createFile(
                atPath: request, contents: Data("\(width)x\(height)".utf8))
        else {
            throw TestSessionFailure("could not refuse imports at \(request)")
        }
        defer { try? FileManager.default.removeItem(atPath: request) }
        return try await body()
    }

    /// The `accel_speed` at which, under the flat profile, a unit of the
    /// test's pointer moves one pixel of a display at `scale`. At zero a unit
    /// is a point. The hair over keeps rounding inside the pixel aimed at.
    package nonisolated static func pixelPointerSpeed(at scale: Double) -> Double {
        1 / scale - 1 + 1e-9
    }

    /// Capture `output` from `source`.
    package func capture(
        _ output: OutputID, source: ControlCaptureSource = .writeback
    ) throws -> TestCapture {
        switch try client.capture(ControlCaptureRequest(output: output, source: source)) {
        case .success(let (capture, pixels)): return TestCapture(capture, pixels: pixels)
        case .failure(let failure):
            throw TestSessionFailure("\(source.rawValue) capture of \(output) failed: \(failure)")
        }
    }

    /// The session's cgroup, which its status file records.
    package var cgroup: String? {
        guard
            let status = try? String(
                contentsOf: directory.appendingPathComponent("status"), encoding: .utf8)
        else { return nil }
        return status.split(separator: "\n").first { $0.hasPrefix("cgroup=") }
            .map { String($0.dropFirst("cgroup=".count)) }
    }

    /// The logind session a seat-tier session's unit logged in on; nil on the
    /// KMS tier, whose sessions have none.
    package var logindSession: String? {
        guard case .unit(let own) = supervisor else { return nil }
        return own.logindSession
    }

    /// The environment of the session's `executable`, from `/proc`.
    package func environment(of executable: String) -> [String: String]? {
        guard let processID = processID(of: executable),
            let data = FileManager.default.contents(atPath: "/proc/\(processID)/environ")
        else { return nil }
        var environment: [String: String] = [:]
        for entry in data.split(separator: 0) {
            let text = String(decoding: entry, as: UTF8.self)
            guard let equals = text.firstIndex(of: "=") else { continue }
            environment[String(text[..<equals])] = String(text[text.index(after: equals)...])
        }
        return environment
    }

    /// Every process in the session's cgroup: the supervisor, the session
    /// bus, the compositor, the shell, and whatever they started.
    package var sessionProcesses: [pid_t] {
        cgroup.map { Self.processes(inCgroup: $0) } ?? []
    }

    /// Every process in the leaf of the session's cgroup for `role`:
    /// `supervisor`, `bus`, `compositor`, or `shell`.
    package func processes(inLeaf role: String) -> [pid_t] {
        cgroup.map { Self.processes(inCgroup: $0 + "/" + role) } ?? []
    }

    /// The process ID of the session's `role` (`BitmeadowCompositor`,
    /// `BitmeadowShell`), from the processes in the session's cgroup.
    package func processID(of executable: String) -> pid_t? {
        sessionProcesses.first {
            (try? String(contentsOfFile: "/proc/\($0)/comm", encoding: .utf8))?
                .hasPrefix(String(executable.prefix(15))) == true
        }
    }

    /// Send `signal` to the session's `executable` (`BitmeadowCompositor`,
    /// `BitmeadowShell`) and return its process ID. The harness signals only
    /// through a pidfd whose process it verified, after opening it, runs in
    /// the session's cgroup, so a stale or mistaken process ID can never
    /// reach a process the session does not own.
    @discardableResult
    package func signal(_ executable: String, _ signal: Int32) throws -> pid_t {
        guard let cgroup, let processID = processID(of: executable) else {
            throw TestSessionFailure("the session runs no \(executable)")
        }
        let descriptor = bitmeadow_session_pidfd_open(processID)
        guard descriptor >= 0 else {
            throw TestSessionFailure("opening \(executable)'s pidfd failed: errno \(errno)")
        }
        defer { _ = close(descriptor) }
        let membership =
            (try? String(contentsOfFile: "/proc/\(processID)/cgroup", encoding: .utf8)) ?? ""
        guard membership.hasPrefix("0::\(cgroup)/") else {
            throw TestSessionFailure(
                "process \(processID) is not the session's: its cgroup is \(membership)")
        }
        guard bitmeadow_session_pidfd_send_signal(descriptor, signal) == 0 else {
            throw TestSessionFailure("signalling \(executable) failed: errno \(errno)")
        }
        return processID
    }

    /// Wait for the status file to record `milestone`.
    package func awaitMilestone(_ wanted: String, timeoutSeconds: Double = 30) async throws {
        try await awaitMilestone(wanted, timeoutSeconds: timeoutSeconds, failingOnExit: false)
    }

    /// The failure reason the status file records, once the session failed.
    package var failureReason: String? {
        guard
            let status = try? String(
                contentsOf: directory.appendingPathComponent("status"), encoding: .utf8)
        else { return nil }
        return status.split(separator: "\n").first { $0.hasPrefix("reason=") }
            .map { String($0.dropFirst("reason=".count)) }
    }

    /// Whether the supervisor is still running.
    package var isRunning: Bool {
        switch supervisor {
        case .child(let process): process.isRunning
        case .unit(let own): own.isRunning
        }
    }

    // MARK: The machine's own seat

    /// Switch to the session that was active before this one with the keys a
    /// person presses for it, then remove this session's input devices.
    /// Seat tier only.
    package func switchAway() async throws {
        guard case .unit(let own) = supervisor else {
            throw TestSessionFailure("only a seat-tier session switches VTs")
        }
        // Ctrl+Alt+F1 to F10, whose evdev codes follow one another.
        guard let terminal = try await OwnSeatSession.terminal(of: own.previousSession),
            (1...10).contains(terminal)
        else {
            throw TestSessionFailure("no key switches to session \(own.previousSession)")
        }
        let chord = [29, 56, UInt16(58 + terminal)] as [UInt16]
        for key in chord { keyboard.press(key) }
        for key in chord.reversed() { keyboard.release(key) }
        try await OwnSeatSession.awaitActive(own.previousSession)
        keyboard.remove()
        pointer.remove()
        surface?.remove()
    }

    /// Make the session the seat's active one again, as switching back to its
    /// VT does, and give it a new keyboard and pointer. Seat tier only.
    package func switchBack() async throws {
        guard case .unit(let own) = supervisor else {
            throw TestSessionFailure("only a seat-tier session switches VTs")
        }
        let log = directory.appendingPathComponent("session.log")
        let logged = { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
        let start = Date()
        let offset = logged().utf8.count
        try await OwnSeatSession.activate(own.logindSession)
        let activated = Date().timeIntervalSince(start)
        guard let keyboard = TestSeatInputDevice.keyboard(onVT: own.vt),
            let pointer = TestSeatInputDevice.pointer(onVT: own.vt)
        else { throw TestSessionFailure("uinput made no keyboard or pointer") }
        self.keyboard = keyboard
        self.pointer = pointer
        // When the session answered the switch back, for a failure's report.
        var marks: [(String, TimeInterval)] = [("activated", activated)]
        let watched = [
            ("logged", ""), ("outputs applied", "applied outputs="),
            ("keyboard added", "added \(keyboard.name) "),
        ]
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let added = String(logged().utf8.dropFirst(offset)) ?? ""
            for (mark, text) in watched where !marks.contains(where: { $0.0 == mark }) {
                if text.isEmpty ? !added.isEmpty : added.contains(text) {
                    marks.append((mark, Date().timeIntervalSince(start)))
                }
            }
            if added.contains("added \(keyboard.name) ") { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        let timeline = marks.map { "\($0.0) at \(Int($0.1 * 1000)) ms" }.joined(separator: ", ")
        let lines = (String(logged().utf8.dropFirst(offset)) ?? "").split(separator: "\n")
        throw TestSessionFailure(
            "the compositor did not add the new keyboard after switching back: \(timeline); "
                + "logged since: \(lines.suffix(30).joined(separator: "\n"))")
    }

    /// The processes holding `node` open, as `pid comm`.
    package static func holders(of node: String) -> [String] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []
        return entries.compactMap { entry -> String? in
            guard pid_t(entry) != nil,
                let descriptors = try? FileManager.default.contentsOfDirectory(
                    atPath: "/proc/\(entry)/fd")
            else { return nil }
            let holds = descriptors.contains {
                (try? FileManager.default.destinationOfSymbolicLink(
                    atPath: "/proc/\(entry)/fd/\($0)")) == node
            }
            guard holds else { return nil }
            let name = (try? String(contentsOfFile: "/proc/\(entry)/comm", encoding: .utf8)) ?? "?"
            return "\(entry) \(name.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }

    /// The color of the session's solid wallpaper.
    nonisolated package static let wallpaperColor = TestColor(red: 0x20, green: 0x24, blue: 0x2C)

    // MARK: The virtual display

    private static func unit(_ connectors: Int) -> String {
        "bitmeadow-vkms@\(seatNumber)-\(connectors).service"
    }

    /// The configfs device the unit builds.
    package static func virtualDisplayExists(connectors: Int) -> Bool {
        FileManager.default.fileExists(
            atPath: "/sys/kernel/config/vkms/bitmeadow-test-\(seatNumber)-\(connectors)")
    }

    /// The connectors of the device at `node`, but its writeback ones, in
    /// the kernel's numbering.
    private static func connectorNames(of node: String) -> [String] {
        let card = (node as NSString).lastPathComponent
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/sys/class/drm")) ?? []
        return entries.filter { $0.hasPrefix(card + "-") && !$0.contains("-Writeback-") }
            .map { String($0.dropFirst(card.count + 1)) }
            .sorted {
                let a = Int($0.split(separator: "-").last ?? "") ?? 0
                let b = Int($1.split(separator: "-").last ?? "") ?? 0
                return a < b
            }
    }

    private static func startVirtualDisplay(connectors: Int) async throws -> String {
        try await systemctl("start", unit(connectors))
        let pattern = "/sys/devices/faux/bitmeadow-test-\(seatNumber)-\(connectors)/drm"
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
        try? await systemctl("stop", unit(connectors))
        throw TestSessionFailure(
            "the virtual display's primary node never became readable and writable")
    }

    private static func stopVirtualDisplay(connectors: Int) async throws {
        // An unplugged connector's unit outlives the device it unplugged.
        for index in 0..<connectors {
            try await systemctl(
                "stop", "bitmeadow-vkms-unplug@\(seatNumber)-\(connectors)-\(index).service")
        }
        try await systemctl("stop", unit(connectors))
        if virtualDisplayExists(connectors: connectors) {
            throw TestSessionFailure(
                "the vkms device bitmeadow-test-\(seatNumber)-\(connectors) remains")
        }
    }

    private static func systemctl(_ verb: String, _ unit: String) async throws {
        let log = FileManager.default.temporaryDirectory
            .appendingPathComponent("bitmeadow-test-systemctl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: log) }
        let process = try TestProcess(
            executable: "/usr/bin/systemctl", arguments: ["--no-ask-password", verb, unit],
            environment: ProcessInfo.processInfo.environment, log: log)
        guard await process.wait(seconds: 30) else {
            await process.stop(grace: 1)
            throw TestSessionFailure("systemctl \(verb) \(unit) did not finish in 30 s")
        }
        guard process.termination == "exited 0" else {
            let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            throw TestSessionFailure(
                "systemctl \(verb) \(unit) \(process.termination ?? "failed"): \(text)")
        }
    }

    /// Unplug the session's connector `index`, counted as ``connectorNames``
    /// lists them, which the kernel announces as a hotplug;
    /// ``plug(connector:)`` reconnects it.
    package func unplug(connector index: Int) async throws {
        try await Self.systemctl("start", Self.unplugUnit(index, devices: devices))
    }

    /// Reconnect a connector ``unplug(connector:)`` disconnected, or one the
    /// session started with unplugged.
    package func plug(connector index: Int) async throws {
        try await Self.systemctl("stop", Self.unplugUnit(index, devices: devices))
    }

    /// The unit that unplugs connector `index` of the vkms `devices`: that of
    /// the device it belongs to, by its place there.
    private static func unplugUnit(_ index: Int, devices: [Int]) throws -> String {
        var local = index
        for connectors in devices {
            if local < connectors {
                return "bitmeadow-vkms-unplug@\(seatNumber)-\(connectors)-\(local).service"
            }
            local -= connectors
        }
        throw TestSessionFailure("the session has no connector \(index)")
    }
}
