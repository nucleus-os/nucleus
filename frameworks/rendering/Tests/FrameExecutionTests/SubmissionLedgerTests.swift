import Testing

@testable import FrameExecution

/// A renderer's serials order what it submits and say what may retire. They
/// outlive the contexts that report them finished.
@Suite struct SubmissionLedgerTests {
    private let start = ContinuousClock.now

    private func at(_ milliseconds: Int) -> ContinuousClock.Instant {
        start.advanced(by: .milliseconds(milliseconds))
    }

    /// Submit under the next serial, `milliseconds` after the start.
    private func submit(_ ledger: inout SubmissionLedger, at milliseconds: Int) -> UInt64 {
        let serial = ledger.allocate()
        ledger.submitted(serial, at: at(milliseconds))
        return serial
    }

    @Test func theOldestUnfinishedSubmissionLeavesOnceItsSerialFinished() {
        var ledger = SubmissionLedger()
        #expect(ledger.oldestUnfinished == nil)
        for serial in 1...100 {
            #expect(submit(&ledger, at: serial) == UInt64(serial))
        }
        #expect(ledger.oldestUnfinished == at(1))

        // A serial short of the next leaves it waiting.
        #expect(ledger.finished(through: 0) == 0)
        #expect(ledger.oldestUnfinished == at(1))
        #expect(ledger.finished(through: 60) == 60)
        #expect(ledger.oldestUnfinished == at(61))
        // Submissions after a partial finish keep their order.
        _ = submit(&ledger, at: 101)
        #expect(ledger.finished(through: 99) == 99)
        #expect(ledger.oldestUnfinished == at(100))
        #expect(ledger.finished(through: 101) == 101)
        #expect(ledger.oldestUnfinished == nil)

        _ = submit(&ledger, at: 102)
        ledger.drained()
        #expect(ledger.oldestUnfinished == nil)
        #expect(ledger.lastSubmitted == 102)
    }

    @Test func aDeviceThatFallsBehindTakesNoMore() {
        var ledger = SubmissionLedger()
        for step in 1..<SubmissionLedger.capacity { _ = submit(&ledger, at: step) }
        #expect(!ledger.isFull)
        let last = submit(&ledger, at: SubmissionLedger.capacity)
        #expect(ledger.isFull)
        _ = ledger.finished(through: 1)
        #expect(!ledger.isFull)
        _ = submit(&ledger, at: SubmissionLedger.capacity + 1)
        #expect(ledger.isFull)
        _ = ledger.finished(through: last)
        #expect(!ledger.isFull)
        for step in 0..<SubmissionLedger.capacity { _ = submit(&ledger, at: 100 + step) }
        #expect(ledger.isFull)
        ledger.drained()
        #expect(!ledger.isFull)
    }

    /// Work that came to nothing leaves a gap that no later work fills.
    @Test func aSerialWhoseWorkCameToNothingIsNotUsedAgain() {
        var ledger = SubmissionLedger()
        let kept = submit(&ledger, at: 1)
        let lost = ledger.allocate()
        #expect(ledger.lastSubmitted == kept)
        let next = submit(&ledger, at: 2)
        #expect(next > lost)
        #expect(ledger.lastSubmitted == next)
        #expect(ledger.finished(through: kept) == kept)
        #expect(ledger.oldestUnfinished == at(2))
    }

    /// A context reports its own submissions alone. What waited for one of the
    /// context before must retire without waiting for a submission of this.
    @Test func whatTheContextBeforeSubmittedIsFinished() {
        var ledger = SubmissionLedger()
        for step in 1...3 { _ = submit(&ledger, at: step) }
        #expect(ledger.finished(through: 1) == 1)
        ledger.contextReplaced()
        #expect(ledger.oldestUnfinished == nil)
        #expect(ledger.finished(through: 0) == 3)

        let first = submit(&ledger, at: 4)
        #expect(first == 4)
        #expect(ledger.finished(through: 0) == 3)
        #expect(ledger.oldestUnfinished == at(4))
        #expect(ledger.finished(through: first) == first)
        #expect(ledger.oldestUnfinished == nil)
    }

    /// Without a context nothing can be waited for: the work is over.
    @Test func everythingIsFinishedWithoutAContext() {
        var ledger = SubmissionLedger()
        _ = submit(&ledger, at: 1)
        #expect(ledger.finished(through: nil) == .max)
        #expect(ledger.oldestUnfinished == nil)
    }
}
