import Foundation
package import NucleusControlClient
package import NucleusControlProtocol

/// A `watch` on its own connection and thread, recording the session's
/// events while a test acts on the session.
package final class TestEventRecorder: Sendable {
    private let state = State()

    /// Start recording, with `frame-presented` events up to
    /// `framesPerSecond` per output.
    package init(_ client: ControlClient, framesPerSecond: UInt32 = 1_000) {
        // The thread holds the state, not the recorder: a test that throws
        // before stopping drops the recorder, and the watch ends at its
        // next event.
        let state = state
        Thread {
            let result = Result { () throws(ControlClientError) -> ControlFailure? in
                try client.watch(
                    ControlWatch(framesPerSecond: framesPerSecond),
                    onWatching: { state.lock.withLock { state.watching = true } },
                    onEvent: { event in state.append(event) })
            }
            state.finish(result)
        }.start()
    }

    deinit {
        state.lock.withLock { state.stopping = true }
    }

    /// What the watch thread and the test share.
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var recorded: [ControlEvent] = []
        var watching = false
        var stopping = false
        var ended: Result<ControlFailure?, ControlClientError>?

        /// Record `event`; whether to keep watching.
        func append(_ event: ControlEvent) -> Bool {
            lock.withLock {
                recorded.append(event)
                return !stopping
            }
        }

        func finish(_ result: Result<ControlFailure?, ControlClientError>) {
            lock.withLock { ended = result }
        }
    }

    /// The events so far.
    package var events: [ControlEvent] { state.lock.withLock { state.recorded } }

    /// Wait up to `timeoutSeconds` for an event `matching`.
    @MainActor
    package func awaitEvent(
        timeoutSeconds: Double = 10, _ matching: @MainActor (ControlEvent) -> Bool
    ) async throws -> ControlEvent {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if let event = events.first(where: matching) { return event }
            if let ended = state.lock.withLock({ state.ended }) {
                throw TestSessionFailure("the watch ended before the event: \(ended)")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TestSessionFailure("no event matched in \(timeoutSeconds) s")
    }

    /// Wait until the stream started: every session event after this is
    /// recorded.
    @MainActor
    package func awaitWatching() async throws {
        let deadline = Date().addingTimeInterval(10)
        while !state.lock.withLock({ state.watching }) {
            if let ended = state.lock.withLock({ state.ended }) {
                throw TestSessionFailure("the watch ended before it started: \(ended)")
            }
            guard Date() < deadline else {
                throw TestSessionFailure("the watch did not start in 10 s")
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Stop recording and return every event recorded. The watch ends at
    /// the session's next event.
    package func stop() -> [ControlEvent] {
        state.lock.withLock {
            state.stopping = true
            return state.recorded
        }
    }
}
