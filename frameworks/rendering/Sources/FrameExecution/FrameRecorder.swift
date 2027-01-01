package import BitmeadowRendering
import Synchronization
import Tracy

/// Records what becomes of every frame one renderer attempts, for a system
/// trace or a listener. While there is neither it hands out no attempts and
/// keeps nothing, so a frame does the same work either way.
package struct FrameRecorder {
    private static let renderers = Atomic<UInt64>(0)

    /// The renderer, unlike any other in its process.
    let renderer = FrameRecorder.renderers.wrappingAdd(1, ordering: .relaxed).newValue
    package var listener: ((FrameRecord) -> Void)?
    private var attempts: UInt64 = 0
    /// The recorded submissions not yet seen to finish, oldest first.
    private var unfinished: [SubmissionIdentity] = []
    /// What each attempt that has yet to end submitted.
    private var submitted: [FrameAttempt: SubmissionIdentity] = [:]

    package init() {}

    var isRecording: Bool { listener != nil || Trace.enabled }

    /// An attempt starts. Nil while nothing records.
    package mutating func start(output: UInt64, revision: UInt64) -> FrameAttempt? {
        guard isRecording else { return nil }
        attempts &+= 1
        let attempt = FrameAttempt(
            renderer: renderer, output: output, number: attempts, revision: revision)
        write(.started(attempt))
        return attempt
    }

    /// The device's queue took `attempt`'s work.
    package mutating func submit(_ attempt: FrameAttempt?, as submission: SubmissionIdentity) {
        guard let attempt else { return }
        unfinished.append(submission)
        submitted[attempt] = submission
        write(.submitted(attempt, submission))
    }

    package mutating func end(_ attempt: FrameAttempt?, _ ending: FrameEnding) {
        guard let attempt else { return }
        write(.ended(attempt, ending, submitted: submitted.removeValue(forKey: attempt)))
    }

    /// The device finished every submission through `serial`. `measured` says
    /// how long it drew one, and is asked once for each.
    package mutating func finish(
        through serial: UInt64, measured: (UInt64) -> SubmissionTime
    ) {
        let finished = Array(unfinished.prefix { $0.serial <= serial })
        guard !finished.isEmpty else { return }
        unfinished.removeFirst(finished.count)
        for submission in finished {
            let measured = measured(submission.serial)
            write(.completed(submission, .finished(gpuNanoseconds: measured.gpuNanoseconds)))
            if let handoff = measured.handoffNanoseconds {
                Trace.report(
                    track: "Vulkan pass reports", "renderer.vulkan.handoff",
                    ("context", submission.context), ("serial", submission.serial),
                    ("elapsed_ns", handoff))
            }
            // Keep the device's own recording identity. Elapsed queries
            // establish no CPU-clock start time for the pass.
            for pass in measured.passes {
                Trace.report(
                    track: "Vulkan pass reports", "renderer.vulkan.pass",
                    ("context", pass.context), ("serial", pass.serial),
                    ("recording", pass.recording), ("pass", UInt64(pass.pass)),
                    ("passes", UInt64(measured.passes.count)),
                    ("width", UInt64(pass.width)), ("height", UInt64(pass.height)),
                    ("resource", pass.resource), ("elapsed_ns", pass.elapsedNs))
            }
        }
    }

    /// The context goes, and nobody will see it finish what is left.
    package mutating func abandon() {
        let left = unfinished
        unfinished.removeAll()
        for submission in left { write(.completed(submission, .unobserved)) }
    }

    private func write(_ record: FrameRecord) {
        listener?(record)
        guard Trace.enabled else { return }
        record.report()
    }
}

/// The records as reports, which `tools/frame-inspector.sql` reads by name.
extension FrameRecord {
    fileprivate func report() {
        switch self {
        case .started(let attempt):
            Trace.report(
                track: "Frames", "renderer.frame.started",
                ("renderer", attempt.renderer), ("attempt", attempt.number),
                ("output", attempt.output), ("revision", attempt.revision))
        case .submitted(let attempt, let submission):
            Trace.report(
                track: "Frames", "renderer.frame.submitted",
                ("renderer", attempt.renderer), ("attempt", attempt.number),
                ("context", submission.context), ("serial", submission.serial))
        case .ended(let attempt, let ending, let submission):
            Trace.report(
                track: "Frames", "renderer.frame.ended",
                ("renderer", attempt.renderer), ("attempt", attempt.number),
                ("ending", ending.code), ("submitted", submission == nil ? 0 : 1),
                ("context", submission?.context), ("serial", submission?.serial))
        case .completed(let submission, let completion):
            var gpuNanoseconds: UInt64?
            if case .finished(let measured) = completion { gpuNanoseconds = measured }
            Trace.report(
                track: "Frames", "renderer.frame.completed",
                ("context", submission.context), ("serial", submission.serial),
                ("observed", completion == .unobserved ? 0 : 1), ("gpu_ns", gpuNanoseconds))
        }
    }
}

extension FrameEnding {
    /// The ending as a report's number. The inspector names each.
    fileprivate var code: UInt64 {
        switch self {
        case .accepted: 1
        case .unchanged: 2
        case .blocked: 3
        case .refused: 4
        case .withdrawn: 5
        case .failed(.unavailable): 10
        case .failed(.planning): 11
        case .failed(.acquisition): 12
        case .failed(.recording): 13
        case .failed(.finalization): 14
        case .failed(.exhausted): 15
        }
    }
}
