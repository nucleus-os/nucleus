package import CompositorRendererLinux

/// How a session that ends waits for its display to disable the outputs, and
/// for how long. A value: the session's loop asks the display, tells this what
/// it hears, and ends once this says how.
package struct SessionShutdown: Sendable {
    package enum Disposition: Sendable, Equatable {
        case outputsDisabled
        /// The kernel still scans some output out, and only closing the device
        /// ends that.
        case drmDeviceCloseRequired
    }

    /// When to stop waiting, on the clock it was started by.
    package let deadlineNanoseconds: UInt64
    private var answered: Disposition?

    package init(startedAtNanoseconds started: UInt64, graceNanoseconds grace: UInt64) {
        let deadline = started.addingReportingOverflow(grace)
        deadlineNanoseconds = deadline.overflow ? .max : deadline.partialValue
    }

    /// The display disabled its outputs, or could not.
    package mutating func displayAnswered(_ result: RendererRetirementResult) {
        precondition(result != .draining, "the display answers once it is done")
        if answered == nil {
            answered = result == .complete ? .outputsDisabled : .drmDeviceCloseRequired
        }
    }

    /// How the session ends, once it can.
    package func disposition(atNanoseconds now: UInt64) -> Disposition? {
        answered ?? (now >= deadlineNanoseconds ? .drmDeviceCloseRequired : nil)
    }
}
