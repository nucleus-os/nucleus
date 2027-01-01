internal import BitmeadowRendering
internal import BitmeadowSynchronization

/// Workers publish their results before requesting a frame. This latch
/// carries only demand, never a result or a descriptor. The reactor owns
/// the notification and serializes its write with descriptor closure.
package final class CompositorRenderWakeSink: AsyncRenderWakeSink {
    private enum State: Sendable { case idle, pending, closed }
    private let state = Lock(State.idle)
    private let wake: @Sendable () -> Void

    package init(wake: @escaping @Sendable () -> Void) {
        self.wake = wake
    }

    package nonisolated func signalRenderWork() {
        // No nested locks. A delayed notification after a drain or shutdown
        // is harmless: the consumer always rechecks the latch.
        let notify = state.withLock { state in
            guard state == .idle else { return false }
            state = .pending
            return true
        }
        if notify { wake() }
    }

    /// Claim before servicing demand so a concurrent publication can
    /// request the next turn even while this one is running.
    @MainActor
    package func drain() -> Bool {
        state.withLock { state in
            guard state == .pending else { return false }
            state = .idle
            return true
        }
    }

    package nonisolated func shutdown() {
        state.withLock { $0 = .closed }
    }
}
