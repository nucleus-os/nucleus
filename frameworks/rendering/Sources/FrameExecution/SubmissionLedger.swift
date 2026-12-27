/// The serials a renderer submits its work under, and which its device has
/// finished. One queue takes them in order, so a finished serial finishes
/// every submission before it. They keep growing when another context or
/// device takes over, so what waits for one never waits for another's.
package struct SubmissionLedger {
    /// How much work may be unfinished before more is started. Displays pace
    /// their frames well below it, so it holds back a device that has fallen
    /// behind, and callers that nothing else paces.
    package static let capacity = 64

    private var allocated: UInt64 = 0
    /// The newest serial the queue took.
    package private(set) var lastSubmitted: UInt64 = 0
    /// What the queue had finished when the present context took over. That
    /// context reports only its own submissions, so what retires before its
    /// first one would otherwise stay held.
    private var finishedBeforeContext: UInt64 = 0
    /// The submissions not yet seen to finish, oldest first.
    private var unfinished: [(serial: UInt64, submitted: ContinuousClock.Instant)] = []
    /// The first of `unfinished` that still is.
    private var head = 0

    package init() {}

    /// A serial for work about to be submitted, or for a frame that needs
    /// none. One whose work comes to nothing is never used again.
    package mutating func allocate() -> UInt64 {
        allocated &+= 1
        precondition(allocated != 0, "submission serial space exhausted")
        return allocated
    }

    /// The queue took the work of `serial` at `instant`.
    package mutating func submitted(_ serial: UInt64, at instant: ContinuousClock.Instant) {
        precondition(
            serial > lastSubmitted && serial <= allocated, "submissions follow their serials")
        lastSubmitted = serial
        unfinished.append((serial, instant))
    }

    /// The context reports every submission through `reported` finished; nil
    /// without a context, whose work has all been waited out. Returns the
    /// serial through which the renderer's work is.
    package mutating func finished(through reported: UInt64?) -> UInt64 {
        let finished = max(reported ?? .max, finishedBeforeContext)
        while head < unfinished.count, unfinished[head].serial <= finished { head += 1 }
        if head == unfinished.count {
            unfinished.removeAll(keepingCapacity: true)
            head = 0
        } else if head * 2 > unfinished.count {
            unfinished.removeFirst(head)
            head = 0
        }
        return finished
    }

    /// Nothing submitted is left unfinished: the device is idle or gone.
    package mutating func drained() {
        unfinished.removeAll(keepingCapacity: true)
        head = 0
    }

    /// Another context takes over a drained queue.
    package mutating func contextReplaced() {
        drained()
        finishedBeforeContext = lastSubmitted
    }

    /// Whether so much is unfinished that nothing more is to be started.
    package var isFull: Bool { unfinished.count - head >= Self.capacity }

    /// When the oldest unfinished submission was made; nil when none is.
    package var oldestUnfinished: ContinuousClock.Instant? {
        head < unfinished.count ? unfinished[head].submitted : nil
    }
}
