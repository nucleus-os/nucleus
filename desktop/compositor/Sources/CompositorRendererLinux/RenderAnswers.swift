internal import BitmeadowSynchronization

/// Where the desktop's requests of its renderers go: one renderer per GPU
/// that drives a display. Each request runs where its renderer lives, after
/// everything asked of that renderer before, and answers later if it answers
/// at all.
@MainActor
package protocol RendererRequestQueue: AnyObject {
    /// The renderers' devices by their places. The primary GPU's is at
    /// `primaryRenderPlace` for the whole session; another GPU's renderer
    /// comes and goes with its displays, and its place is never reused.
    var renderDevices: [Int: RenderDeviceIdentity] { get }
    /// The place of the renderer that draws `outputID`; nil for an output
    /// none draws.
    func renderer(drawing outputID: UInt64) -> Int?
    /// Run `request` on the renderer at `place`. Returns false, running
    /// nothing, when no renderer is there any more.
    @discardableResult
    func post(to place: Int, _ request: @escaping @Sendable (CompositorRenderer) -> Void) -> Bool
}

/// The place of the primary GPU's renderer, which stays for the session.
package let primaryRenderPlace = 0

/// What the renderer and the display tell the desktop, oldest first. Any
/// thread adds to it, and the desktop hears it in a turn of its own, never
/// inside the call that asked. Whoever still owes an answer keeps this alive.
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

    /// Give every answer that waits now. One can ask for more, whose answers
    /// wait for the next delivery.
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

/// One answer the desktop waits for, which travels with the request from
/// thread to thread. The first one given counts. A request that ends with
/// whoever was to answer it gives the answer it was made with.
final class OwedAnswer<Answer: Sendable>: Sendable {
    private let answers: RenderAnswers
    private let unanswered: Answer
    private let hear: Lock<(@MainActor (Answer) -> Void)?>

    init(
        _ answers: RenderAnswers, unanswered: Answer, hear: @escaping @MainActor (Answer) -> Void
    ) {
        self.answers = answers
        self.unanswered = unanswered
        self.hear = Lock(hear)
    }

    func give(_ answer: Answer) {
        let hear = hear.withLock { waiting in
            defer { waiting = nil }
            return waiting
        }
        guard let hear else { return }
        answers.add { hear(answer) }
    }

    deinit { give(unanswered) }
}
