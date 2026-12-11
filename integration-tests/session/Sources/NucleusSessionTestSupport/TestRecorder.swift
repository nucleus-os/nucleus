import Foundation
package import NucleusControlClient
package import NucleusControlProtocol
package import NucleusFoundation

/// A frame a `TestRecorder` holds: the output's number for it, the
/// presentation that showed it, and its pixels.
package struct TestRecordedFrame: Sendable {
    package let frame: UInt64
    package let presentation: ControlPresentation?
    package let directScanout: Bool
    package let capture: TestCapture
}

/// A `record` on its own connection and thread, holding every frame an
/// output shows while a test acts on the session.
package final class TestRecorder: Sendable {
    private let state = State()

    /// Start recording `output` at `width` pixels wide, into a ring of
    /// `slots`.
    package init(
        _ client: ControlClient, output: OutputID, width: UInt32 = 960, slots: UInt32 = 32
    ) {
        let state = state
        Thread {
            let result = Result { () throws(ControlClientError) -> ControlFailure? in
                try client.record(
                    ControlRecordRequest(output: output, width: width, slots: slots),
                    shouldContinue: { !state.lock.withLock { state.stopping } },
                    onStarted: { _ in state.lock.withLock { state.recording = true } }
                ) { frame, ring in
                    let recording = ring.recording
                    let captured = TestRecordedFrame(
                        frame: frame.frame, presentation: frame.presentation,
                        directScanout: frame.directScanout,
                        capture: TestCapture(
                            width: Int(recording.width), height: Int(recording.height),
                            stride: Int(recording.stride),
                            pixels: unsafe Array(ring.rows(frame.slot))))
                    return state.lock.withLock {
                        state.frames.append(captured)
                        return !state.stopping
                    }
                }
            }
            state.lock.withLock { state.ended = result }
        }.start()
    }

    deinit {
        state.lock.withLock { state.stopping = true }
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var frames: [TestRecordedFrame] = []
        var recording = false
        var stopping = false
        var ended: Result<ControlFailure?, ControlClientError>?
    }

    /// Wait until the recording started: it holds every frame the output
    /// shows after this.
    @MainActor
    package func awaitRecording() async throws {
        let deadline = Date().addingTimeInterval(10)
        while !state.lock.withLock({ state.recording }) {
            if let ended = state.lock.withLock({ state.ended }) {
                throw TestSessionFailure("the recording ended before it started: \(ended)")
            }
            guard Date() < deadline else {
                throw TestSessionFailure("the recording did not start in 10 s")
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Stop recording and return every frame recorded, oldest first. Throws
    /// when the session ended the recording.
    package func stop() throws -> [TestRecordedFrame] {
        try state.lock.withLock {
            state.stopping = true
            if case .success(let failure?) = state.ended {
                throw TestSessionFailure("the session ended the recording: \(failure.message)")
            }
            if case .failure(let error) = state.ended {
                throw TestSessionFailure("the recording failed: \(error.message)")
            }
            return state.frames
        }
    }
}
