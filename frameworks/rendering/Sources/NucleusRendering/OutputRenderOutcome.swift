/// The result for one scheduled output. Only a submission or a proven
/// unchanged image acknowledges the revision. A submission can still be
/// discarded before presentation.
package enum OutputRenderOutcome: Sendable, Equatable {
    package enum Failure: Sendable, Equatable {
        case unavailable, planning, acquisition, recording, finalization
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
