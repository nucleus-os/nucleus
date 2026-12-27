import Testing

@testable import FrameExecution

/// The core counts how long its oldest unfinished submission has waited. A
/// finished serial finishes every submission through it, and an idle device
/// leaves none.
@Suite struct UnfinishedSubmissionsTests {
    @Test func theOldestUnfinishedSubmissionLeavesOnceItsSerialFinished() {
        let start = ContinuousClock.now
        func at(_ milliseconds: Int) -> ContinuousClock.Instant {
            start.advanced(by: .milliseconds(milliseconds))
        }
        var submissions = UnfinishedSubmissions()
        #expect(submissions.oldestSubmitted == nil)
        for serial in 1...100 { submissions.submitted(UInt64(serial), at: at(serial)) }
        #expect(submissions.oldestSubmitted == at(1))

        // A serial short of the next leaves it waiting.
        submissions.finished(through: 0)
        #expect(submissions.oldestSubmitted == at(1))
        submissions.finished(through: 60)
        #expect(submissions.oldestSubmitted == at(61))
        // Submissions after a partial finish keep their order.
        submissions.submitted(101, at: at(101))
        submissions.finished(through: 99)
        #expect(submissions.oldestSubmitted == at(100))
        submissions.finished(through: 101)
        #expect(submissions.oldestSubmitted == nil)

        submissions.submitted(102, at: at(102))
        submissions.removeAll()
        #expect(submissions.oldestSubmitted == nil)
        // A device that is gone reports every serial finished.
        submissions.submitted(103, at: at(103))
        submissions.finished(through: .max)
        #expect(submissions.oldestSubmitted == nil)
    }
}
