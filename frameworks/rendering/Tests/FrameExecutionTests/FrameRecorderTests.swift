import BitmeadowRendering
import Testing

@testable import FrameExecution

/// Every attempt at a frame is recorded to its end, and every submission until
/// it is seen to finish or nobody can see it anymore.
@Suite struct FrameRecorderTests {
    private final class Log {
        var records: [FrameRecord] = []
    }

    private func recorder() -> (FrameRecorder, Log) {
        let log = Log()
        var recorder = FrameRecorder()
        recorder.listener = { log.records.append($0) }
        return (recorder, log)
    }

    private func submission(_ serial: UInt64) -> SubmissionIdentity {
        SubmissionIdentity(context: 7, serial: serial)
    }

    private func attempt(
        _ recorder: inout FrameRecorder, output: UInt64 = 1, revision: UInt64
    ) throws -> FrameAttempt {
        let started = recorder.start(output: output, revision: revision)
        return try #require(started)
    }

    /// Without a trace or a listener there is no attempt to carry along, and
    /// one that starts then stays unrecorded for good.
    @Test func nothingIsKeptWhileNothingRecords() {
        var recorder = FrameRecorder()
        let attempt = recorder.start(output: 1, revision: 1)
        #expect(attempt == nil)
        recorder.submit(attempt, as: submission(1))
        let log = Log()
        recorder.listener = { log.records.append($0) }
        recorder.end(attempt, .accepted)
        recorder.finish(through: 9) { _ in SubmissionTime(gpuNanoseconds: 5) }
        recorder.abandon()
        #expect(log.records.isEmpty)
    }

    @Test func noTwoAttemptsShareAnIdentity() throws {
        var (first, _) = recorder()
        var (second, _) = recorder()
        let attempts = [
            try attempt(&first, revision: 4), try attempt(&first, revision: 4),
            try attempt(&first, output: 2, revision: 4), try attempt(&second, revision: 4),
        ]
        #expect(Set(attempts).count == attempts.count)
    }

    /// The queue finishes in order, whatever becomes of the frames, and a
    /// submission is measured once.
    @Test func aSubmissionCompletesOnceWhenTheDeviceFinishesIt() throws {
        var (recorder, log) = recorder()
        var attempts: [FrameAttempt] = []
        for revision: UInt64 in 1...3 {
            attempts.append(try attempt(&recorder, revision: revision))
        }
        for (index, attempt) in attempts.enumerated() {
            recorder.submit(attempt, as: submission(UInt64(index) * 2 + 2))
        }
        log.records.removeAll()
        var measured: [UInt64] = []
        func finish(through serial: UInt64) {
            recorder.finish(through: serial) {
                measured.append($0)
                return SubmissionTime(gpuNanoseconds: $0 == 4 ? nil : $0 * 100)
            }
        }
        // Another use of the queue took the serials between.
        finish(through: 1)
        #expect(log.records.isEmpty)
        finish(through: 5)
        finish(through: 5)
        recorder.end(attempts[0], .refused)
        finish(through: 6)
        #expect(measured == [2, 4, 6])
        #expect(
            log.records == [
                .completed(submission(2), .finished(gpuNanoseconds: 200)),
                .completed(submission(4), .finished(gpuNanoseconds: nil)),
                .ended(attempts[0], .refused, submitted: submission(2)),
                .completed(submission(6), .finished(gpuNanoseconds: 600)),
            ])
    }

    /// An attempt's end says what it submitted, finished or not, or that it
    /// submitted nothing. It says so of itself alone.
    @Test func anEndNamesWhatItsAttemptSubmitted() throws {
        var (recorder, log) = recorder()
        let drawn = try attempt(&recorder, revision: 1)
        let scannedOut = try attempt(&recorder, output: 2, revision: 1)
        let lost = try attempt(&recorder, output: 3, revision: 1)
        recorder.submit(drawn, as: submission(1))
        recorder.submit(lost, as: submission(2))
        recorder.finish(through: 1) { _ in SubmissionTime() }
        recorder.abandon()
        log.records.removeAll()
        recorder.end(scannedOut, .accepted)
        recorder.end(drawn, .accepted)
        recorder.end(lost, .withdrawn)
        #expect(
            log.records == [
                .ended(scannedOut, .accepted, submitted: nil),
                .ended(drawn, .accepted, submitted: submission(1)),
                .ended(lost, .withdrawn, submitted: submission(2)),
            ])
    }

    /// Work whose context goes first is recorded as unseen, never as finished.
    @Test func whatNobodySawFinishIsUnobserved() throws {
        var (recorder, log) = recorder()
        for serial: UInt64 in 1...2 {
            let attempt = try attempt(&recorder, revision: serial)
            recorder.submit(attempt, as: submission(serial))
        }
        recorder.finish(through: 1) { _ in SubmissionTime() }
        log.records.removeAll()
        recorder.abandon()
        recorder.finish(through: .max) { _ in SubmissionTime(gpuNanoseconds: 1) }
        #expect(log.records == [.completed(submission(2), .unobserved)])
    }
}
