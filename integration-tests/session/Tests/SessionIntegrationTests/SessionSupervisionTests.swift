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
