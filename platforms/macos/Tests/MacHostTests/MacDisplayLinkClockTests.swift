#if os(macOS)
import BitmeadowPresentation
@testable import ApplePresentation
import QuartzCore
import Testing

/// A display-link tick targets the link's next frame on the
/// `CACurrentMediaTime` base.
@Suite struct MacDisplayLinkClockTests {
    @Test func conversionRoundsAndBoundsPresentationTimestamps() {
        #expect(FrameTarget.nanoseconds(0.000_000_001_75) == 2)
        #expect(FrameTarget.nanoseconds(.greatestFiniteMagnitude) == .max)
        #expect(FrameTarget.nanoseconds(.infinity) == 0)
        #expect(FrameTarget.nanoseconds(.nan) == 0)
    }

    @Test func aTickTargetsTheLinksNextFrame() {
        let target = FrameTarget(
            presentation: 100.008_333_333, deadline: 100.004, previous: 100_000_000_000)
        #expect(target.presentationNanoseconds == 100_008_333_333)
        #expect(target.refreshIntervalNanoseconds == 8_333_333)
        #expect(target.deadlineNanoseconds == 100_004_000_000)
        #expect(target.hostSupplied)
        #expect(!target.reachable(at: 100_010_000_000).hostSupplied)
    }

    @Test func aLatePublicationCostsOneTurnAndPreservesTheNextRequest() {
        let current = FrameTarget(presentation: 10, deadline: 9, previous: nil)
        let next = FrameTarget(presentation: 11, deadline: 10, previous: nil)
        #expect(current.accepts(reply: current, at: 8_999_999_999))
        #expect(!current.accepts(reply: current, at: 9_000_000_000))
        #expect(!next.accepts(reply: current, at: 9_000_000_001))
        let untimed = FrameTarget.immediate(10)
        #expect(!untimed.accepts(reply: untimed, at: 8))

        var demand = AppleFrameDemand()
        demand.requested = true
        let first = demand.takeRequest(animating: false)
        let duplicate = demand.takeRequest(animating: false)
        #expect(first && !duplicate)
        demand.requested = true
        demand.drawing = .reply
        let overdue = demand.takeRequest(animating: false)
        #expect(!overdue)
        #expect(demand.requested && demand.needsDraw)
        demand.drawing = .none
        let following = demand.takeRequest(animating: false)
        #expect(following)
        demand.drawing = .reply
        demand.requested = true
        let simultaneous = demand.takeRequest(animating: true)
        #expect(simultaneous && demand.needsDraw)
    }

    @Test func repeatedDamageChecksAllowLocalInput() {
        var demand = AppleFrameDemand()
        for _ in 0..<3 {
            demand.requested = true
            demand.adopt(checkDamage: true)
            let received = demand.takeRequest(animating: false)
            #expect(received && demand.needsDraw && !demand.requiresPresentation)
        }
    }

    @Test func aCleanTurnChecksResourcesWithoutErasingARetry() {
        var demand = AppleFrameDemand()
        demand.adopt(checkDamage: true)
        #expect(demand.needsDraw && !demand.requiresPresentation)
        demand.adopt(checkDamage: false)
        #expect(demand.requiresPresentation)
        demand.adopt(checkDamage: true)
        #expect(demand.requiresPresentation)
        demand.drawing = .reply
        demand.adopt(checkDamage: true)
        #expect(demand.drawing == .reply)
    }

    @Test func aTickCanNameAPresentationWithoutAnIntervalOrDeadline() {
        let target = FrameTarget(presentation: 100, deadline: 0, previous: nil)
        #expect(target.hostSupplied)
        #expect(target.presentationNanoseconds == 100_000_000_000)
        #expect(target.deadlineNanoseconds == nil)
        #expect(target.refreshIntervalNanoseconds == nil)
        #expect(target.reachable(at: 101_000_000_000) == .immediate(101_000_000_000))
    }

    /// A screen's link raises an exception, which ends the program, for a
    /// minimum below one. A link without a screen accepts anything, so no
    /// headless test can observe the exception itself.
    @Test func everyScreensRangeIsOneItsLinkAccepts() {
        #expect(CAFrameRateRange(upTo: 0) == .default)
        for maximum in [1, 24, 60, 120, 240] {
            let range = CAFrameRateRange(upTo: maximum)
            #expect(range.minimum >= 1 && range.minimum <= range.maximum)
            #expect(range.maximum == Float(maximum) && range.preferred == Float(maximum))
        }
    }

    @Test func targetsShareTheMediaTimeBase() {
        let now = CACurrentMediaTime()
        let target = FrameTarget(presentation: now + 1.0 / 60.0, deadline: now, previous: nil)
        #expect(target.presentationNanoseconds > FrameTarget.nanoseconds(now))
        #expect(target.presentationNanoseconds - FrameTarget.nanoseconds(now) < 17_000_000)
    }
    @Test func drawableRetirementCannotReleaseAReplacement() throws {
        let gate = AppleTickGate()
        let old = gate.revoke()
        let first = try #require(gate.reserve(old))
        let second = try #require(gate.reserve(old))
        let replacement = gate.revoke()
        #expect(gate.reserve(replacement) == nil)
        gate.retire(second, success: false)
        #expect(gate.reserve(old) == nil)
        let next = try #require(gate.reserve(replacement))
        gate.retire(second, success: true)
        #expect(gate.usage.outstanding == 2)
        _ = gate.revoke()
        gate.retire(first, success: true)
        gate.retire(next, success: true)
        #expect(gate.usage.completed == 2)
        #expect(gate.usage.failed == 1)
        #expect(gate.usage.outstanding == 0)
    }

    @Test func revokedFramesNeitherConsumeNorRestoreTheCurrentRetry() throws {
        let gate = AppleTickGate()
        let old = gate.revoke()
        let failure = try #require(gate.reserve(old))
        let success = try #require(gate.reserve(old))
        let current = gate.revoke()
        #expect(!gate.retire(failure, success: false))
        let first = try #require(gate.reserve(current))
        #expect(gate.retire(first, success: false))
        #expect(!gate.retire(success, success: true))
        let retry = try #require(gate.reserve(current))
        #expect(!gate.retire(retry, success: false))
        let replacement = gate.revoke()
        let next = try #require(gate.reserve(replacement))
        #expect(gate.retire(next, success: false))
        #expect(gate.usage == (5, 1, 4, 0))
    }

    /// A GPU that fails every frame is not asked for another at each refresh.
    @Test func onlyTheFirstFailureOfARowAsksForAnotherFrame() throws {
        let gate = AppleTickGate()
        let generation = gate.revoke()
        func retire(success: Bool) throws -> Bool {
            gate.retire(try #require(gate.reserve(generation)), success: success)
        }
        #expect(try retire(success: false))
        #expect(try !retire(success: false))
        #expect(try !retire(success: false))
        #expect(try !retire(success: true))
        #expect(try retire(success: false))

        let known = try #require(gate.reserve(generation))
        gate.retire(known, success: true)
        #expect(!gate.retire(known, success: false))
        #expect(gate.usage.failed == 4)
    }

    @Test func busyUIKeepsOneLatestTickAndRevocationCancelsDelivery() async {
        let gate = AppleTickGate()
        let generation = gate.revoke()
        await Task.detached {
            for tick in 1...1000 {
                let queued = gate.offer(
                    .immediate(UInt64(tick)), generation: generation, requested: tick == 1)
                #expect(queued == (tick == 1))
            }
        }.value
        #expect(gate.take() == .immediate(1000))
        #expect(gate.take() == nil)
        #expect(gate.offer(.immediate(1001), generation: generation, requested: true))
        let replacement = gate.revoke()
        #expect(!gate.accepts(generation))
        #expect(!gate.offer(.immediate(1002), generation: generation, requested: true))
        #expect(!gate.offer(.immediate(1003), generation: replacement, requested: true))
        #expect(gate.take() == .immediate(1003))
        #expect(gate.offer(.immediate(1004), generation: replacement, requested: true))
        _ = gate.revoke()
        #expect(gate.take() == nil)
    }

}
#endif
