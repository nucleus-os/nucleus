#if os(Linux)
package import WaylandClientDispatch

/// A single attachment, retained independently by the clock and the buffer.
/// The same proxy may be used again only after its own release point signals.
package final class BitmeadowSurfaceUse {
    package enum Feedback: Equatable { case presented, discarded, cancelled }
    package enum Release: Equatable { case signalled, unsubmitted, detached }

    package let bufferID: UInt
    package let releasePoint: UInt64
    package private(set) var submission: WaylandCommitOutcome?
    package private(set) var feedback: Feedback?
    /// Hears the feedback once, and when the compositor says a presented
    /// attachment was shown.
    package var onFeedback: ((Feedback, _ presentedNanoseconds: UInt64?) -> Void)?
    package private(set) var release: Release?
    private var releaseReceived = false

    package init(bufferID: UInt, releasePoint: UInt64) {
        self.bufferID = bufferID
        self.releasePoint = releasePoint
    }

    package func submitted(_ outcome: WaylandCommitOutcome) {
        guard submission == nil else { return }
        submission = outcome
        if outcome != .committed {
            finishFeedback(.cancelled)
            finishRelease(.unsubmitted)
        }
    }

    package func finishFeedback(_ outcome: Feedback, presentedNanoseconds: UInt64? = nil) {
        guard feedback == nil else { return }
        feedback = outcome
        let notify = onFeedback
        onFeedback = nil
        notify?(outcome, presentedNanoseconds)
    }

    /// Only the first notice for this attachment may import a release fence.
    package func receiveRelease(bufferID: UInt, point: UInt64) -> Bool {
        guard bufferID == self.bufferID, point == releasePoint,
            !releaseReceived, release == nil
        else { return false }
        releaseReceived = true
        return true
    }

    package func finishRelease(_ outcome: Release) {
        if release == nil { release = outcome }
    }
}
#endif
