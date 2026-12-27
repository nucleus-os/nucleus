import Testing

@testable import FrameExecution

/// A renderer that lacks room asks its host for another try, ever less often.
@Suite struct ShortageRetryTests {
    private let start = ContinuousClock.now

    private func at(_ milliseconds: Int) -> ContinuousClock.Instant {
        start.advanced(by: .milliseconds(milliseconds))
    }

    @Test func eachTryThatFailsWaitsLongerForTheNext() throws {
        var retry = ShortageRetry()
        #expect(retry.remaining(at: start) == nil)
        var starts = [retry.start(at: at(1000))]
        #expect(starts == [false])
        var now = start
        var waits: [UInt64] = []
        for _ in 0..<12 {
            retry.lacksRoom(at: now)
            let wait = try #require(retry.remaining(at: now))
            starts = [retry.start(at: now)]
            // Another frame that lacks room meanwhile puts nothing off.
            retry.lacksRoom(at: now.advanced(by: .nanoseconds(wait / 2)))
            now = now.advanced(by: .nanoseconds(wait))
            #expect(retry.remaining(at: now) == 0)
            starts += [retry.start(at: now), retry.start(at: now)]
            #expect(starts == [false, true, false])
            #expect(retry.remaining(at: now) == nil)
            waits.append(wait)
        }
        #expect(waits.first == 4_000_000 && waits.last == 1_000_000_000)
        #expect(zip(waits, waits.dropFirst()).allSatisfy { $1 == min($0 * 2, 1_000_000_000) })

        // What found room starts over.
        retry.lacksRoom(at: now)
        retry.hasRoom()
        #expect(retry.remaining(at: now) == nil)
        retry.lacksRoom(at: now)
        #expect(retry.remaining(at: now) == waits.first)
    }
}
