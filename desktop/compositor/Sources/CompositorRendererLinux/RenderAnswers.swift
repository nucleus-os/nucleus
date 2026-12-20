internal import NucleusSynchronization

/// What a renderer tells the desktop, oldest first. Any thread adds to it,
/// and the desktop hears it in a turn of its own, never inside the call that
/// asked. Whoever still owes an answer keeps this alive.
@MainActor
package final class RenderAnswers {
    private let waiting = Lock<[@MainActor () -> Void]>([])
    private let wake: @Sendable () -> Void

    /// - Parameter wake: Gets the desktop to `deliver`. Any thread calls it.
    package init(wake: @escaping @Sendable () -> Void) {
        self.wake = wake
    }

    package nonisolated func add(_ answer: @escaping @MainActor () -> Void) {
        let first = waiting.withLock { waiting in
            defer { waiting.append(answer) }
            return waiting.isEmpty
        }
        if first { wake() }
    }

    /// Give every answer that waits now. One can ask the renderer for more,
    /// whose answers wait for the next delivery.
    package func deliver() {
        let due = waiting.withLock { waiting in
            defer { waiting = [] }
            return waiting
        }
        for answer in due { answer() }
    }

    /// The last client buffers a renderer held go back when no turn is left
    /// to hear of them.
    isolated deinit { deliver() }
}
