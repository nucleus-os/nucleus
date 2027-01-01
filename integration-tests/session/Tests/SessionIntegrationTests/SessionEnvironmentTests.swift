import Foundation
import Glibc
import BitmeadowConfig
import ControlProtocol
import SessionTestSupport
import Testing

extension SessionTests {
    /// What a session is made of and what it gives the programs it launches:
    /// its process tree, the environment the session contract requires, and
    /// a shell that idles once settled.
    @MainActor
    @Suite(.kmsTier)
    struct SessionEnvironmentTests {
        /// The fixture acknowledges its configuration and readiness but draws
        /// no surfaces. An ordinary client still gets a working desktop.
        @Test func aSelectedShellReplacesTheNativeUI() async throws {
            let products = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent()
            let fixture = products.appendingPathComponent("SessionFixture")
            try await TestSession.run(shell: fixture.path) { session in
                #expect(session.processID(of: "SessionFixture") != nil)
                #expect(session.processID(of: "BitmeadowShell") == nil)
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
                #expect(session.processID(of: "BitmeadowShell") == nil)
            }
        }

        @Test func aMissingSelectionRecoversWithTheInstalledNativeShell() async throws {
            try await TestSession.run(shell: "/nonexistent/bitmeadow-test/MissingShell") {
                session in
                #expect(session.processID(of: "BitmeadowShell") != nil)
                #expect(session.processID(of: "BitmeadowCompositor") != nil)
            }
        }

        /// Before anything is launched, the supervisor's children are the
        /// session bus, the accessibility bus, the compositor, and the shell,
        /// and no other Bitmeadow program runs; each bus starts the services
        /// asked of it.
        @Test func theSupervisorRunsTheBusesTheCompositorAndTheShell() async throws {
            try await TestSession.run { session in
                let supervisor = try #require(session.processID(of: "nucomp"))
                // The seat tier's unit logs in through PAM, whose session
                // keeper systemd forks beside the program it runs.
                let children = Self.children(of: supervisor).filter { $0.name != "(sd-pam)" }
                #expect(
                    children.map(\.name).sorted()
                        == ["BitmeadowComposit", "BitmeadowShell", "dbus-daemon", "dbus-daemon"],
                    "the supervisor's children: \(children)")
                let others = session.sessionProcesses.filter {
                    $0 != supervisor && !children.map(\.pid).contains($0)
                }.map(Self.name(of:)).filter { $0.lowercased().hasPrefix("bitmeadow") }
                #expect(others.isEmpty, "more Bitmeadow programs: \(others)")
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
                    membership.contains("/app-graphical.slice/app-bitmeadow-sh@"),
                    "the helper's cgroup: \(membership)")
            }
            if let helper {
                #expect(
                    kill(helper, 0) == -1 && errno == ESRCH, "the helper ended with the session")
            }
        }

        /// A program the session launches finds the environment the session
        /// contract requires: `nucomp session --validate` passes in it.
        @Test func aLaunchedProgramValidatesTheSessionContract() async throws {
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("bitmeadow-validate-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: file) }
            try await TestSession.run { session in
                let nucomp = session.runtimePrefix + "/bin/nucomp"
                try session.perform(
                    .launch(
                        appIDs: [],
                        command: [
                            "sh", "-c",
                            "'\(nucomp)' session --validate > '\(file.path).part' 2>&1; echo \"exit $?\" >> '\(file.path).part'; mv '\(file.path).part' '\(file.path)'",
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
                #expect(report.hasSuffix("exit 0\n"), "nucomp session --validate: \(report)")
            }
        }

        /// Settled, the shell uses no CPU and the output presents nothing.
        @Test func theShellIdlesOnceSettled() async throws {
            try await TestSession.run { session in
                let output = try #require(try session.outputs().first(where: \.enabled)?.id)
                let shell = try #require(session.processID(of: "BitmeadowShell"))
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
            }
        }

        /// The menu bar's height in the pixels of an output at scale 1.
        private static let barHeight = 28

        /// Switching one output's workspace redraws that output only. The
        /// window that goes gives up the keyboard, which the other output's
        /// menu bar shows and nothing else there does, and takes it back with
        /// its workspace.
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
                let before = try session.capture(other, source: .composited)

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
                let after = try session.capture(other, source: .composited)
                let changedRows = (0..<before.height).filter { y in
                    (0..<before.width).contains {
                        before.color(x: $0, y: y) != after.color(x: $0, y: y)
                    }
                }
                #expect(!changedRows.isEmpty, "the bar still shows the window as active")
                #expect(
                    changedRows.allSatisfy { $0 < Self.barHeight },
                    "\(before.keep(named: "switch-before")) \(after.keep(named: "switch-after"))")
                #expect(
                    composedOnOther.count <= 2,
                    "the other output composed \(composedOnOther.count) frames for the switch")
                _ = try await session.awaitWindow { $0.id == window.id && !$0.focused }
                try session.perform(.activateWorkspace(1))
                _ = try await session.awaitWindow {
                    $0.id == window.id && $0.output == switched && $0.focused
                }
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
