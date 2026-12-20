import Foundation
import DesktopControlClient
import ControlProtocol
import SessionTestSupport
import Testing

private struct Planted: Error {}

extension SessionTests {
    /// `nucomp session` on the test seat's vkms display: it starts, presents,
    /// answers its control socket, and stops without leaving anything behind.
    @MainActor
    @Suite(.kmsTier)
    struct SessionLifecycleTests {
        /// Repeat it with `--repeat` to look for a rarer leak.
        @Test func aSessionStartsAndStopsCleanlyEachTime() async throws {
            for cycle in 1...5 {
                try await TestSession.run { session in
                    let frames = try await Self.firstPresentation(of: session)
                    #expect(frames.count == 1, "cycle \(cycle)")
                }
                Self.expectNothingRemains(connectors: 1, cycle: cycle)
            }
        }

        @Test func aTestFailingMidSessionStillStopsIt() async throws {
            await #expect(throws: Planted.self) {
                try await TestSession.run { _ in throw Planted() }
            }
            Self.expectNothingRemains(connectors: 1, cycle: 0)
        }

        /// A device the compositor refuses ends the session before it takes
        /// the seat, and whoever ran `nucomp session` reads why on its
        /// terminal.
        @Test func aRefusedRenderDeviceEndsTheSessionWithItsReason() async throws {
            // vkms has no GPU of its own, so its primary node renders nothing.
            var named = ""
            let refused = try await TestSession.refusedStart { display in
                named = display
                return display
            }
            #expect(refused.termination != "exited 0", "\(refused.output)")
            #expect(
                refused.output.contains("cannot start: \(named) is not a GPU's DRM render node"),
                "\(refused.output)")
            Self.expectNothingRemains(connectors: 1, cycle: 0)
        }

        @Test func theControlSocketObservesTheRunningSession() async throws {
            try await TestSession.run(connectors: 2) { session in
                let frames = try await Self.firstPresentation(of: session)
                #expect(frames.count == 2)
                for output in frames {
                    #expect(output.refreshNanoseconds > 0)
                }
                guard case .outputs(let outputs) = try session.client.send(.outputs) else {
                    Issue.record("expected outputs")
                    return
                }
                #expect(outputs.outputs.count == 2)
                guard case .windows = try session.client.send(.windows) else {
                    Issue.record("expected windows")
                    return
                }

                let output = try #require(outputs.outputs.first)
                for source in [ControlCaptureSource.composited, .writeback] {
                    let result = try session.client.capture(
                        ControlCaptureRequest(output: output.id, source: source))
                    guard case .success(let (capture, pixels)) = result else {
                        Issue.record("\(source.rawValue) capture failed: \(result)")
                        continue
                    }
                    #expect(capture.width > 0 && capture.height > 0)
                    #expect(pixels.count == Int(capture.stride) * Int(capture.height))
                }

                // A quiet desktop owes no new presentation. Subscribe first,
                // then cause visible work rather than waiting for a clock tick.
                let recorder = TestEventRecorder(session.client, framesPerSecond: 30)
                defer { _ = recorder.stop() }
                try await recorder.awaitWatching()
                try session.perform(.toggleHotkeyOverlay)
                let presented = try await recorder.awaitEvent { $0.kind == .framePresented }
                #expect(presented.presentation != nil)
            }
            Self.expectNothingRemains(connectors: 2, cycle: 0)
        }

        /// The session's outputs once each has presented a frame.
        private static func firstPresentation(
            of session: TestSession
        ) async throws -> [ControlOutputFrames] {
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                if case .frames(let frames) = try session.client.send(.frames), !frames.isEmpty,
                    frames.allSatisfy({ $0.presentedFrames > 0 })
                {
                    return frames
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw TestSessionFailure("no output presented a frame in 20 s")
        }

        private static func expectNothingRemains(connectors: Int, cycle: Int) {
            #expect(
                !TestSession.virtualDisplayExists(connectors: connectors),
                "cycle \(cycle) left its vkms device")
            #expect(
                TestSeatInputDevice.existing.isEmpty,
                "cycle \(cycle) left \(TestSeatInputDevice.existing)")
        }
    }
}
