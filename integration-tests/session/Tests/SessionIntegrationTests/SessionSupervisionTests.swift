import Foundation
import Glibc
import ControlProtocol
import SessionTestSupport
import Testing

extension SessionTests {
    /// The supervisor keeps a session alive through a shell crash, and ends it
    /// with its typed reason when the compositor keeps crashing.
    @MainActor
    @Suite
    struct SessionSupervisionTests {
        /// What an output shows with nothing on it.
        private static let blank = TestColor(red: 0, green: 0, blue: 0)

        /// Applications run in units of their own, whether the shell or a
        /// `launch` request started them: a shell crash leaves them running
        /// with their windows, and the session's end ends them.
        @Test func killingTheShellRelaunchesItAndTheApplicationsStay() async throws {
            var processes: [pid_t] = []
            try await TestSession.run { session in
                // The shell runs a key binding's launch.
                try session.perform(
                    .launch(
                        appIDs: [],
                        command: [Kitty.executable] + Kitty.arguments(title: "kitty-from-shell")))
                _ = try Kitty.launch(in: session, title: "kitty-supervision")
                let window = try await session.awaitWindow { $0.title == "kitty-supervision" }
                let fromShell = try await session.awaitWindow { $0.title == "kitty-from-shell" }
                let units = [window.unit, fromShell.unit].compactMap { $0 }
                #expect(units.count == 2 && Set(units).count == 2, "units: \(units)")
                #expect(
                    units.allSatisfy {
                        $0.hasPrefix("app-nucleus-kitty@") && $0.hasSuffix(".service")
                    },
                    "units: \(units)")
                processes = [window.processId, fromShell.processId].compactMap { $0 }
                #expect(processes.count == 2)
                let shell = try session.signal("NucleusShell", SIGKILL)

                let deadline = Date().addingTimeInterval(30)
                var relaunched: pid_t?
                while Date() < deadline {
                    if let current = session.processID(of: "NucleusShell"), current != shell {
                        relaunched = current
                        break
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(relaunched != nil, "the supervisor relaunched the shell")
                try await session.awaitMilestone("shellReady")
                #expect(session.isRunning)
                let windows = try session.windows().map(\.id)
                #expect(windows.contains(window.id) && windows.contains(fromShell.id))
                #expect(processes.allSatisfy { kill($0, 0) == 0 }, "both applications run")
            }
            #expect(
                processes.allSatisfy { kill($0, 0) == -1 && errno == ESRCH },
                "the session's end ended both applications")
        }

        /// A locked session whose shell or compositor dies shows its lock
        /// screen again while someone types, which keeps the idle timer from
        /// locking it anew. Until then its displays show nothing.
        @Test(arguments: ["NucleusShell", "NucleusCompositor"])
        func aLockedSessionLocksAgainWhenItsProcessIsReplaced(_ name: String) async throws {
            try await TestSession.run(configuration: DeviceLossTests.locking) { session in
                let output = try #require(try session.outputs().first(where: \.enabled)?.id)
                // Only a virtual display writes back what it shows.
                let source: ControlCaptureSource =
                    TestSession.tier == .kms ? .writeback : .composited
                let window = try DeliveryClient(
                    session, width: 560, height: 400, verifyPixels: false,
                    fill: DeviceLossTests.idleColor)
                try await session.awaitQuiet(output)
                let desktop = try session.capture(output, source: source)
                try #require(DeviceLossTests.showsWindows(desktop), "the window is not shown")
                var locked = desktop
                var deadline = Date().addingTimeInterval(20)
                while DeviceLossTests.showsWindows(locked), Date() < deadline {
                    try await Task.sleep(for: .milliseconds(250))
                    try await session.awaitQuiet(output)
                    locked = try session.capture(output, source: source)
                }
                try #require(!DeviceLossTests.showsWindows(locked), "the session did not lock")
                // Points beside the bar and the window, where the desktop, the
                // lock screen and a blank display all differ.
                let points = stride(from: 40, to: desktop.height, by: 24).map { (4, $0) }
                    .filter { point in
                        let shown = [desktop, locked].map { $0.color(x: point.0, y: point.1) }
                        return !shown[0].isNear(shown[1], tolerance: 10)
                            && shown.allSatisfy { !$0.isNear(Self.blank, tolerance: 10) }
                    }
                try #require(
                    !points.isEmpty,
                    """
                    the lock screen is not told from the desktop: \
                    \(desktop.keep(named: "lock-desktop")), \(locked.keep(named: "lock-locked"))
                    """)
                func shows(_ expected: TestCapture, _ capture: TestCapture) -> Bool {
                    points.allSatisfy {
                        capture.color(x: $0.0, y: $0.1)
                            .isNear(expected.color(x: $0.0, y: $0.1), tolerance: 4)
                    }
                }

                // The replacement is ready while the session is locked, so
                // the supervisor does not give up on it, and shows its lock
                // screen by then.
                try session.signal(name, SIGKILL)
                deadline = Date().addingTimeInterval(20)
                var isReady = false
                while !isReady, Date() < deadline {
                    session.keyboard.strike(42)
                    isReady = session.log.contains("locked=true")
                    // A new compositor names its outputs anew. A virtual
                    // display asked for its own output as it starts can stop
                    // answering, so these read the composition.
                    if let output = try? session.outputs().first(where: \.enabled)?.id,
                        let capture = try? session.capture(output, source: .composited)
                    {
                        #expect(
                            !shows(desktop, capture) && !DeviceLossTests.showsWindows(capture),
                            "the desktop showed: \(capture.keep(named: "lock-replaced"))")
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                #expect(isReady, "the replacement shell did not take the lock over")
                let current = try #require(try session.outputs().first(where: \.enabled)?.id)
                try await session.awaitQuiet(current)
                let returned = try session.capture(current, source: source)
                #expect(
                    shows(locked, returned),
                    "the lock screen did not return: \(returned.keep(named: "lock-returned"))")
                #expect(session.isRunning)
                withExtendedLifetime(window) {}
            }
        }

        /// Ctrl+Alt+Backspace ends the session the first time it is pressed.
        @Test func theQuitKeysEndTheSession() async throws {
            try await TestSession.run { session in
                let compositor = session.processID(of: "NucleusCompositor")
                let chord: [UInt16] = [29, 56, 14]
                for key in chord { session.keyboard.press(key) }
                for key in chord.reversed() { session.keyboard.release(key) }
                try await session.awaitMilestone("terminating")
                let exited = Date().addingTimeInterval(20)
                while session.isRunning, Date() < exited {
                    let current = session.processID(of: "NucleusCompositor")
                    #expect(current == nil || current == compositor, "a compositor replaced it")
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(!session.isRunning, "the supervisor ended the session")
            }
        }

        /// A thread that does not come back from its driver holds up neither
        /// the quit keys nor the end of the session.
        @Test(.enabled(if: TestSession.tier == .kms), arguments: [false, true])
        func theQuitKeysEndASessionWhoseOwnerHangs(display: Bool) async throws {
            try await TestSession.run { session in
                let hold = try await ThreadHold.idle(
                    display ? .display(session.displayNodes[0]) : .renderer, in: session)
                defer { hold.release() }
                let chord: [UInt16] = [29, 56, 14]
                for key in chord { session.keyboard.press(key) }
                for key in chord.reversed() { session.keyboard.release(key) }
                var deadline = Date().addingTimeInterval(10)
                var gaveUp = false
                while !gaveUp, Date() < deadline {
                    gaveUp = session.log.contains("abandoned a thread stuck in its driver")
                    try await Task.sleep(for: .milliseconds(20))
                }
                try #require(gaveUp, "the compositor waits for the thread")
                // The kernel reports the process's exit only once nothing
                // traces a thread of it.
                hold.release()
                deadline = Date().addingTimeInterval(10)
                while session.isRunning, Date() < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(!session.isRunning, "the supervisor ended the session")
                #expect(!session.log.contains("replacing"), "the session relaunched a process")
            }
        }

        @Test func aCompositorExitingAgainWithinItsWindowEndsTheSession() async throws {
            try await TestSession.run { session in
                let firstGeneration = session.processes(inLeaf: "compositor")
                let first = try session.signal("NucleusCompositor", SIGKILL)
                #expect(firstGeneration.contains(first))
                let deadline = Date().addingTimeInterval(30)
                var second: pid_t?
                while Date() < deadline, second == nil {
                    if let current = session.processID(of: "NucleusCompositor"), current != first {
                        second = current
                    } else {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                }
                let relaunched = try #require(second, "the supervisor relaunched the compositor")
                // Nothing the first compositor started outlives it.
                let remaining = Set(session.processes(inLeaf: "compositor"))
                    .intersection(firstGeneration)
                #expect(remaining.isEmpty, "the first compositor's processes remain: \(remaining)")
                // The new compositor owns the display: it presents.
                var presenting = false
                let presented = Date().addingTimeInterval(30)
                while !presenting, Date() < presented {
                    if let frames = try? session.frames(), !frames.isEmpty,
                        frames.allSatisfy({ $0.presentedFrames > 0 })
                    {
                        presenting = true
                    } else {
                        try await Task.sleep(for: .milliseconds(50))
                    }
                }
                #expect(presenting, "the relaunched compositor presents on the display")
                #expect(try session.signal("NucleusCompositor", SIGKILL) == relaunched)
                try await session.awaitMilestone("failed")
                #expect(
                    session.failureReason == "compositor exited again within its relaunch window")
                let exited = Date().addingTimeInterval(20)
                while session.isRunning, Date() < exited {
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(!session.isRunning, "the supervisor ended the session")
            }
        }
    }
}
