import Foundation
import Glibc
import NucleusConfig
import ControlProtocol
import SessionTestSupport
import Testing

extension SessionTests {
    /// What a session is made of and what it gives the programs it launches:
    /// its process tree, the environment the session contract requires, and
    /// a shell that idles once settled and animates at the display's rate.
    @MainActor
    @Suite(.kmsTier)
    struct SessionEnvironmentTests {
        @Test(arguments: [false, true])
        func nativeFrameResponse(installedShell: Bool) async throws {
            let products = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent()
            let shell =
                installedShell ? nil : products.appendingPathComponent("SessionFixture").path
            let config = """
                {"config_version": 1, "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
                """
            try await TestSession.run(configuration: config, shell: shell) { session in
                let app = try session.launch(
                    products.appendingPathComponent("LinuxHostFixtureApp").path,
                    arguments: ["--frame-response"])
                let window = try await session.awaitWindow {
                    $0.processId == app.processID && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                let x = Int(window.frame.x + window.frame.width / 2)
                let y = Int(window.frame.y + window.frame.height / 2)
                session.pointer.move(dx: -10_000, dy: -10_000)
                session.pointer.move(dx: Int32(x), dy: Int32(y))
                try await session.awaitQuiet(output)
                print("Response target \(window.frame) at \(x),\(y)")
                for sequence in 1...(TestSession.measures ? 23 : 6) {
                    // Hold the displayed attachment without replacing it. The previous
                    // frame has already presented, so this cannot delay its response.
                    if sequence == 5 { try await Task.sleep(for: .milliseconds(500)) }
                    let injected = DispatchTime.now().uptimeNanoseconds
                    session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                    let prefix = "response \(sequence) "
                    let deadline = ContinuousClock.now + .seconds(5)
                    while !app.log.contains(prefix), ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    let line = try #require(
                        app.log.split(separator: "\n").first { $0.hasPrefix(prefix) })
                    let times = line.split(separator: " ").compactMap { UInt64($0) }
                    try #require(times.count == 3 && times[1] >= injected && times[2] >= times[1])
                    if sequence == 2 { #expect(times[2] - times[1] >= 500_000_000) }
                    try await session.awaitQuiet(output, quiet: 0.1)
                    let shown = try #require(
                        try session.frames().first { $0.output == output }?.latest)
                    try #require(shown.presentationNanoseconds >= times[2])
                    let image = try session.capture(output, source: .composited)
                    try #require(x >= 0 && y >= 0 && x < image.width && y < image.height)
                    let color = image.color(x: x, y: y)
                    let expected =
                        sequence.isMultiple(of: 2)
                        ? TestColor(red: 31, green: 54, blue: 107)
                        : TestColor(red: 107, green: 54, blue: 31)
                    try #require(color.isNear(expected, tolerance: 1), "\(color)")
                    print(
                        "Native response shell=\(installedShell) seq=\(sequence) input=\(injected) handler=\(times[1]) handlerEnd=\(times[2]) latest=\(shown.presentationNanoseconds) pixel=\(color)"
                    )
                }
            }
        }

        /// The fixture acknowledges its configuration and readiness but draws
        /// no surfaces. An ordinary client still gets a working desktop.
        @Test func aSelectedShellReplacesTheNativeUI() async throws {
            let products = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent()
            let fixture = products.appendingPathComponent("SessionFixture")
            try await TestSession.run(shell: fixture.path) { session in
                #expect(session.processID(of: "SessionFixture") != nil)
                #expect(session.processID(of: "NucleusShell") == nil)
                let app = try session.launch(
                    products.appendingPathComponent("LinuxHostFixtureApp").path)
                let window = try await session.awaitWindow {
                    $0.processId == app.processID && $0.focused
                }
                #expect(window.title == "Linux host fixture")
                let deadline = Date().addingTimeInterval(10)
                while !app.log.contains("thread main window first"), Date() < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(app.log.contains("thread main window first"), "\(app.log)")
                #expect(session.processID(of: "NucleusShell") == nil)
            }
        }

        @Test func aMissingSelectionRecoversWithTheInstalledNativeShell() async throws {
            try await TestSession.run(shell: "/nonexistent/nucleus-test/MissingShell") { session in
                #expect(session.processID(of: "NucleusShell") != nil)
                #expect(session.processID(of: "NucleusCompositor") != nil)
            }
        }

        /// Before anything is launched, the supervisor's children are the
        /// session bus, the accessibility bus, the compositor, and the shell,
        /// and no other Nucleus program runs; each bus starts the services
        /// asked of it.
        @Test func theSupervisorRunsTheBusesTheCompositorAndTheShell() async throws {
            try await TestSession.run { session in
                let supervisor = try #require(session.processID(of: "nucleus"))
                // The seat tier's unit logs in through PAM, whose session
                // keeper systemd forks beside the program it runs.
                let children = Self.children(of: supervisor).filter { $0.name != "(sd-pam)" }
                #expect(
                    children.map(\.name).sorted()
                        == ["NucleusComposit", "NucleusShell", "dbus-daemon", "dbus-daemon"],
                    "the supervisor's children: \(children)")
                let others = session.sessionProcesses.filter {
                    $0 != supervisor && !children.map(\.pid).contains($0)
                }.map(Self.name(of:)).filter { $0.lowercased().hasPrefix("nucleus") }
                #expect(others.isEmpty, "more Nucleus programs: \(others)")
            }
        }

        /// An application the session launches lives in its unit, a helper
        /// it detached into a session of its own included, and ends with the
        /// session.
        @Test func aDetachedHelperStaysInItsApplicationsUnitAndEndsWithTheSession()
            async throws
        {
            let duration = "3600.\(UInt32.random(in: 100_000...999_999))"
            var helper: pid_t?
            try await TestSession.run { session in
                try session.perform(
                    .launch(
                        appIDs: [],
                        command: [
                            "sh", "-c", "setsid sleep \(duration) < /dev/null > /dev/null 2>&1 &",
                        ]))
                let deadline = Date().addingTimeInterval(20)
                while helper == nil, Date() < deadline {
                    helper = Self.process(withArguments: ["sleep", duration])
                    if helper == nil { try await Task.sleep(for: .milliseconds(50)) }
                }
                let found = try #require(helper, "the helper started")
                let membership = try String(
                    contentsOfFile: "/proc/\(found)/cgroup", encoding: .utf8)
                #expect(
                    membership.contains("/app-graphical.slice/app-nucleus-sh@"),
                    "the helper's cgroup: \(membership)")
            }
            if let helper {
                #expect(
                    kill(helper, 0) == -1 && errno == ESRCH, "the helper ended with the session")
            }
        }

        /// A program the session launches finds the environment the session
        /// contract requires: `nucleus session --validate` passes in it.
        @Test func aLaunchedProgramValidatesTheSessionContract() async throws {
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("nucleus-validate-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: file) }
            try await TestSession.run { session in
                let nucleus = session.runtimePrefix + "/bin/nucleus"
                try session.perform(
                    .launch(
                        appIDs: [],
                        command: [
                            "sh", "-c",
                            "'\(nucleus)' session --validate > '\(file.path).part' 2>&1; echo \"exit $?\" >> '\(file.path).part'; mv '\(file.path).part' '\(file.path)'",
                        ]))
                let deadline = Date().addingTimeInterval(20)
                var report = ""
                while Date() < deadline {
                    if let text = try? String(contentsOf: file, encoding: .utf8) {
                        report = text
                        break
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(report.hasSuffix("exit 0\n"), "nucleus session --validate: \(report)")
            }
        }

        /// Settled, the shell uses no CPU and the output presents nothing; the
        /// hotkey overlay it is asked for is on screen within 100 ms, which
        /// reads as at once.
        @Test func theShellIdlesOnceSettledAndAnswersAtOnce() async throws {
            try await TestSession.run { session in
                let output = try #require(try session.outputs().first(where: \.enabled)?.id)
                let shell = try #require(session.processID(of: "NucleusShell"))
                try await session.awaitQuiet(output, quiet: 1)
                // The bar's clock redraws on each minute: the window starts
                // with the next minute more than its length away.
                let intoMinute = Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                if intoMinute > 55 {
                    try await Task.sleep(for: .seconds(60.5 - intoMinute))
                    try await session.awaitQuiet(output, quiet: 1)
                }

                let recorder = TestEventRecorder(session.client)
                try await recorder.awaitWatching()
                let before = Self.cpuTicks(of: shell)
                try await Task.sleep(for: .seconds(3))
                let used = Self.cpuTicks(of: shell) - before
                let presented = recorder.stop().filter { $0.kind == .framePresented }
                #expect(
                    presented.isEmpty,
                    "a settled session presented \(presented.count) frames in 3 s")
                #expect(used <= 2, "the settled shell used \(used * 10) ms of CPU in 3 s")

                let overlay = TestEventRecorder(session.client)
                try await overlay.awaitWatching()
                let asked = Date()
                try session.perform(.toggleHotkeyOverlay)
                _ = try await overlay.awaitEvent(timeoutSeconds: 1) {
                    $0.kind == .framePresented && $0.output == output
                        && $0.presentation?.composition != nil
                }
                let answered = Date().timeIntervalSince(asked)
                _ = overlay.stop()
                // The overlay maps a new surface: the shell asks for it, the
                // compositor configures it, the shell draws its first frame,
                // and the compositor's next frame shows it, three refreshes
                // at 60 Hz. 100 ms is the bound under which a response reads
                // as instantaneous.
                #expect(
                    answered <= 0.1,
                    "the hotkey overlay took \(Int(answered * 1000)) ms to show")
                try session.perform(.dismissHotkeyOverlay)
            }
        }

        /// Switching one output's workspace redraws that output only: the
        /// other presents nothing new, and its window stays.
        @Test func aWorkspaceSwitchOnOneOutputLeavesTheOther() async throws {
            try await TestSession.run(connectors: 2) { session in
                let outputs = try session.outputs().filter(\.enabled)
                try #require(outputs.count == 2)
                _ = try Kitty.launch(in: session, title: "workspace-switch")
                let window = try await session.awaitWindow {
                    $0.title == "workspace-switch" && $0.focused && !$0.animating
                }
                let switched = try #require(window.output)
                let other = try #require(outputs.first { $0.id != switched }?.id)
                try await session.awaitQuiet(other, quiet: 1)

                let recorder = TestEventRecorder(session.client)
                try await recorder.awaitWatching()
                try session.perform(.activateWorkspace(2))
                _ = try await recorder.awaitEvent(timeoutSeconds: 2) {
                    $0.kind == .framePresented && $0.output == switched
                }
                try await Task.sleep(for: .milliseconds(500))
                let composedOnOther = recorder.stop().filter {
                    $0.kind == .framePresented && $0.output == other
                        && $0.presentation?.composition != nil
                }
                #expect(
                    composedOnOther.isEmpty,
                    "the other output composed \(composedOnOther.count) frames for the switch")
                try session.perform(.activateWorkspace(1))
                _ = try await session.awaitWindow { $0.id == window.id && $0.output == switched }
            }
        }

        /// Wait until `output` has presented nothing for a second.
        /// The processes whose parent is `parent`, with their 15-character
        /// names.
        private static func children(of parent: pid_t) -> [(pid: pid_t, name: String)] {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []
            return entries.compactMap { entry in
                guard let pid = pid_t(entry), let fields = statFields(pid), fields.count > 1,
                    pid_t(fields[1]) == parent
                else { return nil }
                return (pid, name(of: pid))
            }
        }

        /// The process whose command line is `arguments`.
        private static func process(withArguments arguments: [String]) -> pid_t? {
            let wanted = Array(arguments.joined(separator: "\0").utf8) + [0]
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []
            return entries.lazy.compactMap { entry -> pid_t? in
                guard let pid = pid_t(entry),
                    let line = FileManager.default.contents(atPath: "/proc/\(entry)/cmdline"),
                    Array(line) == wanted
                else { return nil }
                return pid
            }.first
        }

        private static func name(of pid: pid_t) -> String {
            ((try? String(contentsOfFile: "/proc/\(pid)/comm", encoding: .utf8)) ?? "?")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// The fields of `/proc/PID/stat` after the command name: state,
        /// parent, and on.
        private static func statFields(_ pid: pid_t) -> [Substring]? {
            guard let text = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
                let close = text.lastIndex(of: ")")
            else { return nil }
            return text[text.index(after: close)...].split(separator: " ")
        }

        /// The CPU time `pid` has used, in clock ticks of 10 ms.
        private static func cpuTicks(of pid: pid_t) -> Int {
            // utime and stime are stat's 14th and 15th fields: the 12th and
            // 13th after the command name.
            guard let fields = statFields(pid), fields.count > 12 else { return 0 }
            return (Int(fields[11]) ?? 0) + (Int(fields[12]) ?? 0)
        }
    }
}
