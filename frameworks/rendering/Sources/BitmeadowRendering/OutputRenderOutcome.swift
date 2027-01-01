/// The result for one scheduled output. Only a submission or a proven
/// unchanged image acknowledges the revision. A submission can still be
/// discarded before presentation.
package enum OutputRenderOutcome: Sendable, Equatable {
    package enum Failure: Sendable, Equatable {
        case unavailable, planning, acquisition, recording, finalization
        /// The device has no memory left for something the frame needs, or no
        /// room for more work. Nothing is broken, and the frame is still due.
        /// The renderer wakes its host when it is worth another try.
        case exhausted
    }

    case unchanged
    case submitted
    /// The display has the frame and decides later. The renderer's owner
    /// hears `submitted` or `rejected` when it settles the frame.
    case offered
    case blocked
    case rejected
    case failed(Failure)
}
