/// One attempt to give an output a frame, whether or not it draws anything.
/// A revision can take several attempts, and an attempt can show a revision
/// that answers several inputs or none.
package struct FrameAttempt: Sendable, Hashable {
    /// The renderer that makes the attempt, unlike any other in its process.
    package let renderer: UInt64
    package let output: UInt64
    /// Counts the renderer's attempts. No two share a number.
    package let number: UInt64
    /// The scene revision the attempt is to show.
    package let revision: UInt64

    package init(renderer: UInt64, output: UInt64, number: UInt64, revision: UInt64) {
        self.renderer = renderer
        self.output = output
        self.number = number
        self.revision = revision
    }
}

/// One submission to a device's queue.
package struct SubmissionIdentity: Sendable, Hashable {
    /// The drawing context that submitted it, unlike any other in its process.
    /// A context that replaces a lost one has another identity.
    package let context: UInt64
    package let serial: UInt64

    package init(context: UInt64, serial: UInt64) {
        self.context = context
        self.serial = serial
    }
}

/// What is known of a submission once nothing more will be learned of it.
package enum SubmissionCompletion: Sendable, Equatable {
    /// The GPU finished it. The time is nil where the device measured none.
    case finished(gpuNanoseconds: UInt64?)
    /// Its context went before the GPU was seen to finish it.
    case unobserved
}

/// How an attempt at a frame ended.
package enum FrameEnding: Sendable, Equatable {
    /// The display took the frame, which it can still discard unseen.
    case accepted
    /// The output already shows all of it.
    case unchanged
    /// The output takes no frame now.
    case blocked
    /// The display took nothing of it.
    case refused
    /// What it was to show, or its output or device, went before the display
    /// had an answer.
    case withdrawn
    case failed(OutputRenderOutcome.Failure)
}

/// One step of a frame, recorded by the renderer as it happens. Steps are
/// joined by their identities, never by when they were recorded.
///
/// Every attempt that starts ends once. One that submitted work is also
/// completed once, before or after it ends. What the display made of the
/// frame is its presenter's to record, by the same submission.
package enum FrameRecord: Sendable, Equatable {
    case started(FrameAttempt)
    case submitted(FrameAttempt, SubmissionIdentity)
    /// The end names what the attempt submitted once more, so a reader that
    /// lacks the submission can tell it from an attempt that made none: a
    /// client's own buffer, or a frame that came to nothing before.
    case ended(FrameAttempt, FrameEnding, submitted: SubmissionIdentity?)
    case completed(SubmissionIdentity, SubmissionCompletion)
}
