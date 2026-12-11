import Foundation
import Glibc
import NucleusControlProtocol
import NucleusSessionTestSupport
import Testing

extension SessionTests {
    /// The supervisor keeps a session alive through a shell crash, and ends it
    /// with its typed reason when the compositor keeps crashing.
    @MainActor
    @Suite
    struct SessionSupervisionTests {
        @Test func killingTheShellRelaunchesItAndTheWindowsStay() async throws {
            try await TestSession.run { session in
                _ = try Kitty.launch(in: session, title: "kitty-supervision")
                let window = try await session.awaitWindow { $0.title == "kitty-supervision" }
                let shell = try #require(session.processID(of: "NucleusShell"))
                kill(shell, SIGKILL)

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
                #expect(try session.windows().contains { $0.id == window.id })
            }
        }

        @Test func aCompositorExitingAgainWithinItsWindowEndsTheSession() async throws {
            try await TestSession.run { session in
                let first = try #require(session.processID(of: "NucleusCompositor"))
                let firstGeneration = session.processes(inLeaf: "compositor")
                #expect(firstGeneration.contains(first))
                kill(first, SIGKILL)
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
                kill(relaunched, SIGKILL)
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
