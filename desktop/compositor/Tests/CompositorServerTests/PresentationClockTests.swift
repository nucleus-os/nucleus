import Testing

@testable import CompositorServer

/// The reports of a backend that answers each request before the next thing
/// happens, for the tests that only time frames.
extension PresentationClock {
    fileprivate mutating func tick(nowNs: UInt64) -> UInt64? {
        tick(nowNs: nowNs, as: FrameRequestID(serial: nowNs))
    }

    fileprivate mutating func submitted(
        nowNs: UInt64, path: FramePath = .composed, compiledPipelines: UInt64
    ) -> Bool {
        guard let request = composing?.request else { return false }
        return submitted(
            request, revision: 0, path: path, acceptedNs: nowNs,
            compiledPipelines: compiledPipelines)
    }

    fileprivate mutating func unchanged(nowNs: UInt64) {
        guard let request = composing?.request else { return }
        unchanged(request, revision: 0, nowNs: nowNs)
    }

    fileprivate mutating func retry(nowNs: UInt64) {
        guard let request = composing?.request else { return }
        retry(request, nowNs: nowNs)
    }

    fileprivate mutating func presented(atNs: UInt64, readyNs: UInt64?, nowNs: UInt64) {
        guard let timing = flight?.timing else { return }
        presented(timing.request, atNs: atNs, readyNs: readyNs, nowNs: nowNs)
    }
}

/// An output's clock composes each frame at its repaint deadline, aimed at
/// the first vblank that deadline can make.
@Suite struct PresentationClockTests {
    static let refresh: UInt64 = 16_666_667
    static let margin = PresentationClock.commitMarginNs
    static let flip: UInt64 = 1_000_000_000

    /// A clock whose grid is phased by a flip at `flipNs`.
    static func clock(flipAt flipNs: UInt64 = flip) -> PresentationClock {
        var clock = PresentationClock(refreshNs: refresh)
        // With no grid yet, a frame composed now aims a lead later.
        clock.request(.surfaceDamage, nowNs: flipNs - margin)
        let target = clock.tick(nowNs: flipNs - margin)
        _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
        clock.presented(atNs: flipNs, readyNs: nil, nowNs: flipNs)
        #expect(target == flipNs)
        #expect(clock.missedFrames == 0)
        return clock
    }

    @Test func sequenceEstimateOnlyPhasesNewFixedRateTargets() throws {
        var clock = Self.clock()
        let reference = Self.flip + 2_003_000_000
        clock.request(.surfaceDamage, nowNs: reference - Self.refresh)
        let issued = try #require(clock.armed?.targetNs)
        let serial = clock.presentedSerial
        clock.observePhase(atNs: reference, imageErrorNs: nil, nowNs: reference)
        #expect(clock.armed?.targetNs == issued)
        #expect(clock.armed?.phaseNs == Self.flip)
        #expect(clock.lastFlipNs == Self.flip)
        #expect(clock.presentedSerial == serial)
        #expect(clock.target(composingNoEarlierThan: reference) == reference + Self.refresh)
        let later = reference + 1_000_000_001
        let original = Self.clock()
        #expect(
            clock.target(composingNoEarlierThan: reference - 1)
                == original.target(composingNoEarlierThan: reference - 1))
        #expect(
            clock.target(composingNoEarlierThan: later)
                == original.target(composingNoEarlierThan: later))
        clock.setVariableRefresh(true, nowNs: reference)
        clock.observePhase(atNs: reference + 1, imageErrorNs: nil, nowNs: reference + 1)
        clock.setVariableRefresh(false, nowNs: reference)
        #expect(
            clock.target(composingNoEarlierThan: reference)
                == original.target(composingNoEarlierThan: reference))
    }

    @Test func anArmedTargetKeepsItsOriginalAnchorAcrossACursorFlip() throws {
        var clock = Self.clock()
        clock.request(.surfaceDamage, nowNs: Self.flip + 2 * Self.refresh)
        let target = try #require(clock.armed?.targetNs)
        let tick = try #require(clock.nextTickNs)
        clock.cursorPresented(atNs: Self.flip + Self.refresh)
        let chosen = clock.tick(nowNs: tick)
        #expect(chosen == target)
        #expect(clock.composing?.phaseNs == Self.flip)
        #expect(clock.lastFlipNs == Self.flip + Self.refresh)
    }

    @Test func imagePhaseRequiresSettledEvidenceAndExpiresAcrossIdle() {
        var clock = Self.clock()
        let active = Self.flip + Self.refresh
        clock.observePhase(atNs: active, imageErrorNs: 5, nowNs: active + 4)
        #expect(clock.lastFlipNs == Self.flip)
        clock.observePhase(atNs: active, imageErrorNs: 5, nowNs: active + 5)
        #expect(clock.lastFlipNs == active)
        #expect(clock.imageErrorNs == 5)
        clock.observePhase(atNs: active - 1, imageErrorNs: 1, nowNs: active + 6)
        #expect(clock.lastFlipNs == active)
        let later = active + 1_000_000_001
        clock.request(.surfaceDamage, nowNs: later)
        #expect(clock.armed?.phaseNs == nil)
        clock.rebound(nowNs: later)
        #expect(clock.imageErrorNs == nil)
        #expect(clock.lastFlipNs == nil)
    }

    @Test func acknowledgedPrimaryReservesOnlyTheNextFixedOpportunity() throws {
        for error: UInt64? in [nil, 5] {
            var clock = Self.clock()
            let phase = Self.flip + Self.refresh
            clock.observePhase(atNs: phase, imageErrorNs: error, nowNs: phase + 5)
            clock.request(.animation, nowNs: phase + 5)
            let tick = try #require(clock.nextTickNs)
            _ = clock.tick(nowNs: tick)
            _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
            let request = try #require(clock.flight?.timing.request)
            let receipt = phase + Self.refresh + 100_000
            clock.request(.animation, nowNs: tick)
            clock.presented(
                request, atNs: receipt, readyNs: tick + 100, nowNs: receipt, receiptOnly: true)
            #expect(clock.flight == nil)
            #expect(clock.armed?.phaseNs == phase)
            #expect(clock.armed?.targetNs == phase + 3 * Self.refresh)
            let next = receipt + Self.refresh
            #expect(clock.target(composingNoEarlierThan: next) == phase + 3 * Self.refresh)
            #expect(clock.missedFrames == 0)
            clock.rebound(nowNs: receipt)
            clock.observePhase(atNs: phase, imageErrorNs: error, nowNs: receipt)
            #expect(clock.target(composingNoEarlierThan: receipt) == phase + 2 * Self.refresh)
        }
    }

    @Test(arguments: [false, true])
    func deadlineDecisionTravelsWithItsOriginalTarget(delayed: Bool) throws {
        for extra: UInt64 in [0, 1] {
            var clock = Self.clock()
            clock.request(.surfaceDamage, nowNs: Self.flip)
            let tick = try #require(clock.nextTickNs)
            let issued = clock.tick(nowNs: tick)
            let target = try #require(issued)
            _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
            let request = try #require(clock.flight?.timing.request)
            let active = target + Self.refresh / 2 + extra
            let event = clock.presented(
                request, atNs: delayed ? active + 100 : active, readyNs: tick, nowNs: active + 100,
                receiptOnly: delayed)
            let completed = try #require(event)
            let image: FrameTiming
            if delayed {
                #expect(completed.presentationNs == nil)
                #expect(completed.missedDeadline == nil)
                image = clock.imagePresented(completed, atNs: active)
            } else {
                image = completed
            }
            #expect(image.presentationNs == active)
            #expect(image.missedDeadline == (extra == 1))
            #expect(clock.missedFrames == extra)
        }
    }

    @Test func receiptRetiresFlightWithoutPhasingOrCountingAMiss() throws {
        var clock = Self.clock()
        clock.request(.surfaceDamage, nowNs: Self.flip)
        let tick = try #require(clock.nextTickNs)
        _ = clock.tick(nowNs: tick)
        _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
        let request = try #require(clock.flight?.timing.request)
        #expect(clock.flight?.timing.phaseNs == Self.flip)
        let receipt = tick + 4 * Self.refresh
        clock.presented(
            request, atNs: receipt, readyNs: tick + 100, nowNs: receipt, receiptOnly: true)
        #expect(clock.flight == nil)
        #expect(clock.lastFlipNs == Self.flip)
        #expect(clock.missedFrames == 0)
        #expect(clock.lastCompleted?.request == request)
        #expect(clock.lastCompleted?.presentationNs == nil)
        clock.request(.surfaceDamage, nowNs: receipt)
        let next = try #require(clock.nextTickNs)
        let completed = try #require(clock.lastCompleted)
        #expect(completed.missedDeadline == nil)
        let image = clock.imagePresented(completed, atNs: receipt + 1)
        #expect(image.missedDeadline == true)
        #expect(clock.lastCompleted == image)
        #expect(clock.missedFrames == 1)
        #expect(clock.nextTickNs == next)
        #expect(clock.lastCompleted?.presentationNs == receipt + 1)
        #expect(clock.lastFlipNs == Self.flip)
    }

    @Test func readinessLearnsAcrossReceiptsWithoutInventingPhase() throws {
        var clock = PresentationClock(refreshNs: Self.refresh)
        func complete(_ start: UInt64, cost: UInt64) throws -> FrameTiming {
            clock.request(.surfaceDamage, nowNs: start)
            let tick = try #require(clock.nextTickNs)
            _ = clock.tick(nowNs: tick)
            _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
            let request = try #require(clock.flight?.timing.request)
            let result = clock.presented(
                request, atNs: tick + cost, readyNs: tick + cost, nowNs: tick + cost,
                receiptOnly: true)
            return try #require(result)
        }
        _ = try complete(Self.flip, cost: 40_000_000)
        #expect(clock.compositionCostNs == 0)
        let second = try complete(Self.flip + 50_000_000, cost: 3_000_000)
        #expect(clock.lastFlipNs == nil)
        #expect(clock.compositionCostNs == 3_000_000)
        #expect(clock.admissionCostNs == 3_000_000)
        let start = Self.flip + 60_000_000
        #expect(clock.schedule(composingNoEarlierThan: start).tickNs == start)
        clock.imagePresented(second, atNs: start + Self.refresh)
        #expect(clock.missedFrames == 0)
    }

    @Test func cursorPhaseCannotWarmAnIdleRenderer() throws {
        var clock = Self.clock()
        clock.request(.surfaceDamage, nowNs: Self.flip)
        let tick = try #require(clock.nextTickNs)
        _ = clock.tick(nowNs: tick)
        _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
        let active = Self.flip + Self.refresh
        clock.presented(atNs: active, readyNs: tick + 500_000, nowNs: active)
        let cursor = active + 2_000_000_000
        clock.cursorPresented(atNs: cursor)
        clock.request(.surfaceDamage, nowNs: cursor + 1)
        #expect(clock.armed?.targetNs == cursor + Self.refresh)
        #expect(clock.nextTickNs == cursor + 1)
    }

    @Test func anIssuedTargetNeedsItsOriginalFixedGridToCountAMiss() throws {
        var clock = Self.clock()
        clock.request(.surfaceDamage, nowNs: Self.flip)
        let tick = try #require(clock.nextTickNs)
        _ = clock.tick(nowNs: tick)
        _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
        let request = try #require(clock.flight?.timing.request)
        let receipt = tick + Self.refresh
        let result = clock.presented(
            request, atNs: receipt, readyNs: tick, nowNs: receipt, receiptOnly: true)
        let timing = try #require(result)
        var successor = clock
        successor.request(.surfaceDamage, nowNs: receipt)
        let next = try #require(successor.nextTickNs)
        _ = successor.tick(nowNs: next)
        _ = successor.submitted(nowNs: next, compiledPipelines: 0)
        let following = try #require(successor.flight?.timing.request)
        successor.presented(
            following, atNs: next + Self.refresh, readyNs: next, nowNs: next + Self.refresh,
            receiptOnly: true)
        let delayed = successor.imagePresented(timing, atNs: receipt + Self.refresh)
        #expect(delayed.missedDeadline == true)
        #expect(successor.missedFrames == 1)
        #expect(successor.lastCompleted?.request == following)
        #expect(successor.lastCompleted?.presentationNs == nil)
        var changed = clock
        changed.setRefresh(Self.refresh / 2, nowNs: receipt)
        changed.setRefresh(Self.refresh, nowNs: receipt)
        let rebound = changed.imagePresented(timing, atNs: receipt + Self.refresh)
        #expect(rebound.missedDeadline == nil)
        #expect(changed.missedFrames == 0)
        clock.setVariableRefresh(true, nowNs: receipt)
        clock.setVariableRefresh(false, nowNs: receipt)
        let reset = clock.imagePresented(timing, atNs: receipt + Self.refresh)
        #expect(reset.missedDeadline == nil)
        #expect(clock.missedFrames == 0)
    }

    @Test func aCursorCannotRetroactivelyPhaseAnIssuedTarget() throws {
        var clock = PresentationClock(refreshNs: Self.refresh)
        clock.request(.surfaceDamage, nowNs: Self.flip)
        let issued = clock.tick(nowNs: Self.flip)
        let target = try #require(issued)
        _ = clock.submitted(nowNs: Self.flip, compiledPipelines: 0)
        clock.cursorPresented(atNs: target)
        clock.presented(atNs: target + Self.refresh, readyNs: target, nowNs: target + Self.refresh)
        #expect(clock.missedFrames == 0)
        #expect(clock.compositionCostNs == 0)
    }

    @Test func postIdleDamageUsesOnlyTheSelectedRefreshInterval() throws {
        let period: UInt64 = 8_333_333
        var clock = PresentationClock(refreshNs: period)
        clock.request(.surfaceDamage, nowNs: Self.flip - Self.margin)
        _ = clock.tick(nowNs: Self.flip - Self.margin)
        _ = clock.submitted(nowNs: Self.flip, compiledPipelines: 0)
        clock.presented(atNs: Self.flip, readyNs: Self.flip, nowNs: Self.flip)
        let phase = Self.flip + period
        clock.request(.surfaceDamage, nowNs: Self.flip)
        let tick = try #require(clock.nextTickNs)
        _ = clock.tick(nowNs: tick)
        _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
        clock.presented(atNs: phase, readyNs: tick + 3_000_000, nowNs: phase)

        let grid = phase + 961 * period
        let arrival = grid - 5_649_323
        let measuredLead = clock.leadNs
        let boundary = phase + 1_000_000_000
        let warm = clock.schedule(composingNoEarlierThan: boundary)
        #expect(warm.tickNs == warm.targetNs - measuredLead)
        #expect(clock.schedule(composingNoEarlierThan: boundary + 1).tickNs == boundary + 1)
        var resize = clock
        resize.request(.surfaceDamage, nowNs: arrival)
        #expect(resize.nextTickNs == arrival)
        #expect(resize.tick(nowNs: arrival) == grid)
        #expect(resize.leadNs == measuredLead)

        // The preceding refresh was already out of reach at arrival.
        let late = grid - 2_000_000
        var replacement = clock
        replacement.request(.surfaceDamage, nowNs: late)
        #expect(replacement.armed?.previousCutoffNs == grid - 3_000_000)
        #expect(replacement.nextTickNs == grid)
        #expect(replacement.tick(nowNs: grid - 1) == nil)
        #expect(replacement.tick(nowNs: grid) == grid + period)

        var timer = clock
        timer.wake(atNs: arrival, nowNs: phase)
        #expect(timer.nextTickNs == grid - measuredLead)
        timer.request(.surfaceDamage, nowNs: arrival)
        #expect(timer.nextTickNs == arrival)
        var capture = clock
        capture.request(.screencopy, nowNs: arrival)
        _ = capture.tick(nowNs: arrival)
        capture.unchanged(nowNs: arrival)
        capture.request(.screencopy, nowNs: arrival + 1)
        #expect(capture.nextTickNs == grid - measuredLead)

        // Without readiness timestamps the clock cannot learn a cold cost.
        let untimed = Self.clock()
        let deadline = Self.flip + 120 * Self.refresh
        let next = untimed.schedule(composingNoEarlierThan: deadline - 3_000_000)
        #expect(next.tickNs == deadline - Self.margin)
    }

    @Test func aRejectedFirstLockFrameRetriesAtMostTwiceWithoutAnotherRequest() throws {
        var clock = PresentationClock(refreshNs: Self.refresh)
        clock.request(.lockTransition, nowNs: Self.flip)
        for _ in 0..<3 {
            let tick = try #require(clock.nextTickNs)
            #expect(clock.tick(nowNs: tick) != nil)
            clock.retry(nowNs: tick)
            #expect(clock.demand.contains(.lockTransition))
        }
        clock.request(.animation, nowNs: Self.flip + 5 * Self.refresh)
        #expect(clock.nextTickNs == nil)
        #expect(clock.presentedSerial == 0)
        clock.request(.recovery, nowNs: Self.flip + 6 * Self.refresh)
        #expect(clock.nextTickNs != nil)
    }

    @Test func damageBeforeTheDeadlinePresentsAtTheNextVblank() {
        var clock = Self.clock()
        let vblank = Self.flip + Self.refresh
        let deadline = vblank - Self.margin
        clock.request(.surfaceDamage, nowNs: deadline - 1)
        #expect(clock.nextTickNs == deadline)
        let target = clock.tick(nowNs: deadline - 1)
        #expect(target == nil)
        let target2 = clock.tick(nowNs: deadline)
        #expect(target2 == vblank)
    }

    @Test func damageAfterTheDeadlineWaitsForTheVblankAfter() {
        var clock = Self.clock()
        let vblank = Self.flip + Self.refresh
        clock.request(.surfaceDamage, nowNs: vblank - Self.margin + 1)
        #expect(clock.nextTickNs == vblank + Self.refresh - Self.margin)
        let target = clock.tick(nowNs: vblank + Self.refresh - Self.margin)
        #expect(target == vblank + Self.refresh)
        #expect(clock.composing?.previousCutoffNs == vblank - Self.margin)
        #expect(clock.composing?.armedNs == vblank - Self.margin + 1)
    }

    @Test func readyDamageCanSpendTheWakeupMarginButStillNeedsTimeToCompose() throws {
        var clock = Self.clock()
        let first = Self.flip + Self.refresh
        clock.request(.surfaceDamage, nowNs: Self.flip)
        let tick = try #require(clock.nextTickNs)
        _ = clock.tick(nowNs: tick)
        _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
        let cost: UInt64 = 2_000_000
        clock.presented(
            atNs: first + Self.refresh, readyNs: tick + cost, nowNs: first + Self.refresh)
        let next = first + 2 * Self.refresh
        #expect(clock.schedule(composingNoEarlierThan: next - 4_000_000).tickNs == next - 4_000_000)
        let ready = next - cost - 100_000
        let immediate = clock.schedule(composingNoEarlierThan: ready)
        #expect(immediate.tickNs == ready)
        #expect(immediate.targetNs == next)
        #expect(
            clock.schedule(composingNoEarlierThan: next - cost + 1).targetNs == next + Self.refresh)
    }

    /// A frame can start at once while one composes, else at the armed
    /// deadline, else where a frame asked for then would start, never before
    /// the flip in flight. An output that presented nothing for a second and
    /// wants nothing has no next frame.
    @Test func theNextCompositionIsTheEarliestAFrameCanStart() {
        let clock = Self.clock()
        let vblank = Self.flip + Self.refresh
        let deadline = vblank - Self.margin
        let now = Self.flip + 1_000
        var asked = clock
        asked.request(.surfaceDamage, nowNs: now)
        #expect(asked.nextTickNs == deadline)
        #expect(clock.nextCompositionNs(nowNs: now) == deadline)
        #expect(asked.nextCompositionNs(nowNs: now) == deadline)

        _ = asked.tick(nowNs: deadline)
        #expect(asked.nextCompositionNs(nowNs: deadline + 10) == deadline + 10)
        _ = asked.submitted(nowNs: deadline + 100, compiledPipelines: 0)
        #expect(asked.nextCompositionNs(nowNs: deadline + 200) == deadline + Self.refresh)

        #expect(clock.nextCompositionNs(nowNs: Self.flip + 1_000_000_001) == nil)
        var suspended = clock
        suspended.suspend()
        #expect(suspended.nextCompositionNs(nowNs: now) == nil)
    }

    @Test func aFrameHoldsItsTargetWhenComposedLate() {
        var clock = Self.clock()
        let vblank = Self.flip + Self.refresh
        clock.request(.surfaceDamage, nowNs: vblank - 5_000_000)
        // The loop woke late; the frame still aims at the vblank it armed for.
        let target = clock.tick(nowNs: vblank + 2_000_000)
        #expect(target == vblank)
        _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
        clock.presented(atNs: vblank + Self.refresh, readyNs: nil, nowNs: vblank + Self.refresh)
        #expect(clock.missedFrames == 1)
    }

    @Test func demandWhileAFrameIsInFlightArmsAfterItsFlip() {
        var clock = Self.clock()
        let vblank = Self.flip + Self.refresh
        clock.request(.surfaceDamage, nowNs: vblank - 5_000_000)
        _ = clock.tick(nowNs: vblank - Self.margin)
        _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
        clock.request(.animation, nowNs: vblank - 500_000)
        #expect(clock.nextTickNs == nil)
        clock.presented(atNs: vblank, readyNs: nil, nowNs: vblank)
        #expect(clock.nextTickNs == vblank + Self.refresh - Self.margin)
        #expect(clock.demand == .animation)
        _ = clock.tick(nowNs: vblank + Self.refresh - Self.margin)
        #expect(clock.composing?.requestedNs == vblank - 500_000)
        #expect(clock.composing?.armedNs == vblank)
        #expect(clock.composing?.previousCutoffNs == nil)
    }

    @Test func coldWakeupExcludesBringUpAndExpiresAfterTwoSamples() throws {
        var clock = PresentationClock(refreshNs: Self.refresh)
        clock.request(.surfaceDamage, nowNs: 1_000_000)
        let deadline = clock.nextTickNs!
        _ = clock.tick(nowNs: deadline)
        _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
        // The modeset and the renderer's first frame took a second.
        clock.presented(
            atNs: deadline + 1_000_000_000, readyNs: deadline + 1_000_000_000,
            nowNs: deadline + 1_000_000_000)
        #expect(clock.compositionCostNs == 0)
        var phase = deadline + 1_000_000_000
        clock.setVariableRefresh(true, nowNs: phase)
        #expect(clock.leadNs == Self.margin)
        clock.setVariableRefresh(false, nowNs: phase)
        // Replay the empty repaint and first scene from the installed shell.
        for cost: UInt64 in [1_286_092, 2_435_618] {
            let target = phase + Self.refresh
            #expect(clock.targetLeadNs == max(Self.margin, clock.compositionCostNs))
            clock.request(.surfaceDamage, nowNs: phase)
            let tick = try #require(clock.nextTickNs)
            #expect(tick == target - Self.refresh / 2)
            #expect(clock.tick(nowNs: tick) == target)
            _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
            clock.presented(atNs: target, readyNs: tick + cost, nowNs: target)
            phase = target
        }
        #expect(clock.leadNs == 2_435_618 + Self.margin)
        let next = phase + Self.refresh
        let measured = clock.schedule(composingNoEarlierThan: phase)
        #expect(measured.targetNs == next)
        #expect(measured.tickNs == next - 2_435_618 - Self.margin)
    }

    @Test func theSlowestRecentCompositionSetsTheLeadUntilItLeavesTheWindow() {
        var clock = Self.clock()
        var vblank = Self.flip + Self.refresh
        clock.request(.surfaceDamage, nowNs: vblank - 8_000_000)
        let deadline = clock.nextTickNs!
        // The timer woke half a millisecond late, and the frame took 5.5 ms
        // more to be ready: it cost 6 ms from its deadline.
        _ = clock.tick(nowNs: deadline + 500_000)
        _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
        clock.presented(atNs: vblank, readyNs: deadline + 6_000_000, nowNs: vblank)
        #expect(clock.compositionCostNs == 6_000_000)
        #expect(clock.leadNs == Self.refresh / 2)
        // Cheaper frames keep the lead while the slow one is in the window.
        for samples in 1..<PresentationClock.costWindow {
            clock.request(.surfaceDamage, nowNs: vblank)
            vblank += Self.refresh
            let lead = samples == 1 ? Self.refresh / 2 : 6_000_000 + Self.margin
            #expect(clock.nextTickNs == vblank - lead)
            let next = clock.nextTickNs!
            _ = clock.tick(nowNs: next)
            _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
            clock.presented(atNs: vblank, readyNs: next + 1_000_000, nowNs: vblank)
        }
        #expect(clock.compositionCostNs == 6_000_000)
        // One more cheap frame pushes it out.
        clock.request(.surfaceDamage, nowNs: vblank)
        vblank += Self.refresh
        let next = clock.nextTickNs!
        _ = clock.tick(nowNs: next)
        _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
        clock.presented(atNs: vblank, readyNs: next + 1_000_000, nowNs: vblank)
        #expect(clock.compositionCostNs == 1_000_000)
        #expect(clock.targetLeadNs == 1_000_000)
        // Wake early enough for the recurring slow frame, while still
        // admitting late arrivals. Expire the spike after the second window.
        for _ in 0..<PresentationClock.costWindow {
            #expect(clock.leadNs == 6_000_000 + Self.margin)
            clock.request(.surfaceDamage, nowNs: vblank)
            vblank += Self.refresh
            let tick = clock.nextTickNs!
            _ = clock.tick(nowNs: tick)
            _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
            clock.presented(atNs: vblank, readyNs: tick + 1_000_000, nowNs: vblank)
        }
        #expect(clock.leadNs == 1_000_000 + Self.margin)
    }

    @Test func eachPathKeepsItsOwnCosts() throws {
        var clock = Self.clock()
        var phase = Self.flip
        func present(_ path: FramePath, cost: UInt64) throws {
            clock.request(.surfaceDamage, nowNs: phase)
            let tick = try #require(clock.nextTickNs)
            _ = clock.tick(nowNs: tick)
            _ = clock.submitted(nowNs: tick, path: path, compiledPipelines: 0)
            phase += Self.refresh
            clock.presented(atNs: phase, readyNs: tick + cost, nowNs: phase)
        }
        for _ in 0..<3 { try present(.composed, cost: 5_000_000) }
        #expect(clock.leadNs == 5_000_000 + Self.margin)
        // A client's own buffer starts from its own measurements, and long
        // enough of it to turn the window over forgets no composition.
        for _ in 0..<3 * PresentationClock.costWindow {
            try present(.direct, cost: 200_000)
        }
        #expect(clock.leadNs == 200_000 + Self.margin)
        try present(.composed, cost: 4_000_000)
        #expect(clock.leadNs == 5_000_000 + Self.margin)
        try present(.covered, cost: 700_000)
        try present(.covered, cost: 700_000)
        #expect(clock.leadNs == 700_000 + Self.margin)
    }

    @Test func framesThatAlwaysOverrunARefreshAimAtOneTheyCanMake() throws {
        var clock = Self.clock()
        var phase = Self.flip
        /// Returns whether the frame presented at the vblank it aimed at.
        func present(cost: UInt64) throws -> Bool {
            clock.request(.surfaceDamage, nowNs: phase)
            let tick = try #require(clock.nextTickNs)
            let started = clock.tick(nowNs: tick)
            let target = try #require(started)
            _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
            while phase < tick + cost { phase += Self.refresh }
            clock.presented(atNs: phase, readyNs: tick + cost, nowNs: phase)
            return phase == target
        }
        for _ in 0..<4 { #expect(try !present(cost: 25_000_000)) }
        // Two refreshes hold the work. It keeps the rate it had and starts
        // as late as that allows.
        for _ in 0..<4 { #expect(try present(cost: 25_000_000)) }
        #expect(clock.missedFrames == 4)
        clock.request(.surfaceDamage, nowNs: phase)
        #expect(clock.armed?.targetNs == phase + 2 * Self.refresh)
        #expect(clock.nextTickNs == phase + 2 * Self.refresh - 25_000_000 - Self.margin)
        // The first frame that fits is ready a refresh before it aimed, and
        // from then on every refresh is aimed at again.
        #expect(try !present(cost: 2_000_000))
        #expect(clock.missedFrames == 4)
        #expect(try present(cost: 2_000_000))
        clock.request(.surfaceDamage, nowNs: phase)
        #expect(clock.armed?.targetNs == phase + Self.refresh)
    }

    @Test func aReplacedBindingMeasuresItsOwnFrames() throws {
        var clock = Self.clock()
        var phase = Self.flip
        func present(cost: UInt64) throws {
            clock.request(.surfaceDamage, nowNs: phase)
            let tick = try #require(clock.nextTickNs)
            _ = clock.tick(nowNs: tick)
            _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
            phase = max(phase + Self.refresh, tick + cost)
            clock.presented(atNs: phase, readyNs: tick + cost, nowNs: phase)
        }
        for _ in 0..<3 { try present(cost: 9_000_000) }
        let missed = clock.missedFrames
        clock.rebound(nowNs: phase)
        #expect(clock.lastFlipNs == nil)
        #expect(clock.compositionCostNs == 0)
        // Setting its mode is no frame's cost, and misses nothing.
        try present(cost: 110_000_000)
        #expect(clock.compositionCostNs == 0)
        #expect(clock.missedFrames == missed)
        for _ in 0..<2 { try present(cost: 1_000_000) }
        #expect(clock.leadNs == 1_000_000 + Self.margin)
    }

    @Test func oneStartupSpikeCannotKeepDeferringReadyDamage() throws {
        var clock = Self.clock()
        var phase = Self.flip
        for cost: UInt64 in [15_960_000, 800_000, 900_000, 14_000_000, 800_000] {
            clock.request(.surfaceDamage, nowNs: phase)
            let tick = try #require(clock.nextTickNs)
            let started = clock.tick(nowNs: tick)
            let target = try #require(started)
            _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
            phase = tick + cost <= target ? target : target + Self.refresh
            clock.presented(atNs: phase, readyNs: tick + cost, nowNs: phase)
            let ready = phase + 3_000_000
            let next = clock.schedule(composingNoEarlierThan: ready)
            if cost == 900_000 {
                #expect(next.targetNs == phase + Self.refresh)
                #expect(next.tickNs == ready)
                #expect(clock.leadNs == Self.refresh)
            }
        }
        // Recurring expensive work still needs its measured headroom.
        #expect(clock.targetLeadNs == 14_000_000)
        #expect(clock.target(composingNoEarlierThan: phase + 3_000_000) == phase + 2 * Self.refresh)
    }

    @Test func aNewBurstKeepsTheFirstTargetAndWakeHistory() throws {
        var clock = Self.clock()
        var phase = Self.flip
        func present(request: UInt64, cost: UInt64) throws {
            clock.request(.surfaceDamage, nowNs: request)
            let tick = try #require(clock.nextTickNs)
            let started = clock.tick(nowNs: tick)
            let target = try #require(started)
            _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
            phase = tick + cost <= target ? target : target + Self.refresh
            clock.presented(atNs: phase, readyNs: tick + cost, nowNs: phase)
        }
        try present(request: phase, cost: 14_000_000)
        try present(request: phase, cost: 14_000_000)
        let arrival = phase + 61 * Self.refresh + 4_000_000
        #expect(clock.target(composingNoEarlierThan: arrival) == phase + 63 * Self.refresh)
        try present(request: arrival, cost: 2_000_000)
        #expect(clock.leadNs == 15_000_000)
        #expect(clock.targetLeadNs == 3_000_000)
        let cutoff = phase + Self.refresh - 3_000_000
        #expect(clock.target(composingNoEarlierThan: cutoff) == phase + Self.refresh)
        #expect(clock.target(composingNoEarlierThan: cutoff + 1) == phase + 2 * Self.refresh)
        #expect(clock.startForTarget(phase + Self.refresh) == cutoff)
        #expect(clock.startForTarget(phase + 1_008_000_000) == phase + 1_000_000_001)
        #expect(clock.startForTarget(phase + 2_000_000_000) == phase + 1_986_000_000)
        var boundary = clock
        boundary.request(.surfaceDamage, nowNs: phase + 1_000_000_001)
        #expect(boundary.armed?.targetNs == phase + 61 * Self.refresh)
        #expect(boundary.armed?.previousCutoffNs == phase + 60 * Self.refresh - 3_000_000)
        let idleAgain = phase + 61 * Self.refresh + 4_000_000
        #expect(clock.target(composingNoEarlierThan: idleAgain) == phase + 63 * Self.refresh)
        try present(request: phase, cost: 6_000_000)
        try present(request: phase, cost: 1_000_000)
        #expect(clock.targetLeadNs == 7_000_000)
        clock.setVariableRefresh(true, nowNs: phase)
        #expect(clock.targetLeadNs == 15_000_000)
        clock.setVariableRefresh(false, nowNs: phase)
        #expect(clock.targetLeadNs == 14_000_000)
    }

    @Test(arguments: [0, PresentationClock.costWindow - 8])
    func recoveryAdmitsTheNextRefreshWithoutDelayingWake(warmup: Int) throws {
        var clock = Self.clock()
        var phase = Self.flip
        func present(_ cost: UInt64, idle: Bool = false) throws {
            clock.request(.surfaceDamage, nowNs: phase + (idle ? 2_000_000_000 : 0))
            let tick = try #require(clock.nextTickNs)
            let started = clock.tick(nowNs: tick)
            let target = try #require(started)
            _ = clock.submitted(nowNs: tick, compiledPipelines: 0)
            phase = tick + cost <= target ? target : target + Self.refresh
            clock.presented(atNs: phase, readyNs: tick + cost, nowNs: phase)
        }
        for _ in 0..<warmup { try present(Self.margin) }
        try present(Self.refresh, idle: true)
        try present(Self.refresh)
        let quarter = Self.refresh / 4
        let cheap = Self.margin
        for cost in [cheap, cheap, cheap, quarter + 1, cheap, quarter, cheap] {
            try present(cost)
            let target = clock.target(composingNoEarlierThan: phase + 2 * Self.margin)
            #expect(target == phase + 2 * Self.refresh)
        }
        try present(Self.margin)
        #expect(clock.targetLeadNs == quarter + Self.margin)
        #expect(clock.leadNs == Self.refresh)
        let next = clock.schedule(composingNoEarlierThan: phase + 2 * Self.margin)
        #expect(next.targetNs == phase + Self.refresh)
        #expect(next.tickNs == phase + 2 * Self.margin)
        try present(Self.refresh)
        #expect(clock.targetLeadNs == Self.refresh - Self.margin)
    }

    @Test func anOverrunUsesAvailableTimeWithoutSkippingTheNextVblank() {
        var clock = Self.clock()
        let vblank = Self.flip + Self.refresh
        clock.request(.surfaceDamage, nowNs: vblank - 5_000_000)
        let latch = clock.nextTickNs!
        _ = clock.tick(nowNs: latch)
        _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
        // 30 ms of composition: ready after the vblank, flips two later.
        clock.presented(
            atNs: vblank + 2 * Self.refresh, readyNs: latch + 30_000_000,
            nowNs: vblank + 2 * Self.refresh)
        #expect(clock.missedFrames == 1)
        #expect(clock.leadNs == Self.refresh)
        let flipped = vblank + 2 * Self.refresh
        let target = flipped + Self.refresh
        let wake = flipped + 200_000
        let due = flipped + 600_000
        clock.wake(atNs: due, nowNs: wake)
        #expect(clock.nextTickNs == due)
        #expect(clock.tick(nowNs: due - 1) == nil)
        clock.request(.surfaceDamage, nowNs: due - 1)
        #expect(clock.nextTickNs == due - 1)
        #expect(clock.tick(nowNs: due - 1) == target)
        #expect(clock.composing?.armedNs == due - 1)
        #expect(clock.composing?.earliestNs == due - 1)
        #expect(clock.timerNs == due)
        _ = clock.submitted(nowNs: target - 2_000_000, compiledPipelines: 0)
        clock.presented(atNs: target, readyNs: target - 100_000, nowNs: target + 100_000)
        #expect(clock.armed?.targetNs == target + Self.refresh)
        #expect(clock.nextTickNs == target + 100_000)
        let late = clock.schedule(composingNoEarlierThan: target + Self.margin + 1)
        #expect(late.targetNs == target + 2 * Self.refresh)
        #expect(late.tickNs == target + Self.refresh)
    }

    @Test func aModeChangeRetunesThePeriodAndWaitsForTheNextFlipToPhaseIt() {
        var clock = Self.clock()
        let now = Self.flip + 3_000_000
        clock.request(.surfaceDamage, nowNs: now)
        let refresh144: UInt64 = 6_944_444
        clock.setRefresh(refresh144, nowNs: now)
        #expect(clock.lastFlipNs == nil)
        // No grid yet: the frame composes now and aims a lead later.
        #expect(clock.nextTickNs == now)
        let target = clock.tick(nowNs: now)
        #expect(target == now + Self.margin)
        _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
        clock.presented(atNs: now + 4_000_000, readyNs: nil, nowNs: now + 4_000_000)
        clock.request(.surfaceDamage, nowNs: now + 4_000_000)
        #expect(clock.nextTickNs == now + 4_000_000 + refresh144 - Self.margin)
    }

    @Test func variableRefreshPresentsWhenReadyAndNoSoonerThanARefresh() {
        var clock = Self.clock()
        clock.setVariableRefresh(true, nowNs: Self.flip)
        // Soon after the flip: the panel waits out one refresh.
        clock.request(.surfaceDamage, nowNs: Self.flip + 2_000_000)
        #expect(clock.armed?.targetNs == Self.flip + Self.refresh)
        _ = clock.tick(nowNs: clock.nextTickNs!)
        _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
        clock.presented(
            atNs: Self.flip + Self.refresh, readyNs: nil,
            nowNs: Self.flip + Self.refresh)
        // Long after it: the frame presents as soon as it can be ready.
        let later = Self.flip + 100_000_000
        clock.request(.surfaceDamage, nowNs: later)
        #expect(clock.nextTickNs == later)
        #expect(clock.armed?.targetNs == later + Self.margin)
        #expect(clock.armed?.previousCutoffNs == nil)
    }

    @Test func aTimerComposesAtTheFirstDeadlineAtOrAfterItsTime() {
        var clock = Self.clock()
        let due = Self.flip + 150_000_000
        clock.wake(atNs: due, nowNs: Self.flip)
        let tick = clock.nextTickNs!
        #expect(tick >= due)
        #expect(tick < due + Self.refresh)
        #expect((clock.armed!.targetNs - Self.flip) % Self.refresh == 0)
        let target = clock.tick(nowNs: tick)
        #expect(target != nil)
        #expect(clock.timerNs == nil)
        #expect(clock.composing?.requestedNs == nil)
        #expect(clock.composing?.armedNs == Self.flip)
        #expect(clock.composing?.earliestNs == due)
        #expect(clock.composing?.previousCutoffNs == tick - Self.refresh)
    }

    @Test func aTimerLaterThanAnArmedFrameWaitsForItsOwnDeadline() {
        var clock = Self.clock()
        let vblank = Self.flip + Self.refresh
        clock.request(.surfaceDamage, nowNs: Self.flip + 1_000_000)
        clock.wake(atNs: Self.flip + 100_000_000, nowNs: Self.flip + 1_000_000)
        _ = clock.tick(nowNs: vblank - Self.margin)
        _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
        clock.presented(atNs: vblank, readyNs: nil, nowNs: vblank)
        #expect(clock.nextTickNs! >= Self.flip + 100_000_000)
    }

    /// A frame armed for a later timer does not hold back demand: an
    /// animation asking for its next frame after a flip composes at the next
    /// deadline, not at a layout transaction's timeout still pending.
    @Test func demandAfterAFlipComposesBeforeAPendingTimer() {
        var clock = Self.clock()
        clock.wake(atNs: Self.flip + 150_000_000, nowNs: Self.flip)
        #expect(clock.nextTickNs! >= Self.flip + 150_000_000)
        let now = Self.flip + 2_000_000
        clock.request(.animation, nowNs: now)
        let vblank = Self.flip + Self.refresh
        #expect(clock.nextTickNs == vblank - Self.margin)
        #expect(clock.tick(nowNs: vblank - Self.margin) == vblank)
        // The timer still composes at its own deadline afterward.
        _ = clock.submitted(nowNs: 0, compiledPipelines: 0)
        clock.presented(atNs: vblank, readyNs: nil, nowNs: vblank)
        #expect(clock.nextTickNs! >= Self.flip + 150_000_000)
    }

    /// The display's flip of its cursor plane alone phases the grid as a
    /// frame's does; an older one changes nothing.
    @Test func aCursorFlipPhasesTheGrid() {
        var clock = Self.clock()
        let cursorFlip = Self.flip + 3 * Self.refresh
        clock.cursorPresented(atNs: cursorFlip)
        #expect(clock.lastFlipNs == cursorFlip)
        clock.cursorPresented(atNs: Self.flip + Self.refresh)
        #expect(clock.lastFlipNs == cursorFlip)
        #expect(clock.flight == nil)
        clock.request(.surfaceDamage, nowNs: cursorFlip + 2_000_000)
        #expect(clock.nextTickNs == cursorFlip + Self.refresh - Self.margin)
    }

    /// A capture of an output with nothing new to show waits for no deadline.
    @Test func aCaptureAloneComposesAtOnce() {
        var clock = Self.clock()
        let now = Self.flip + 2_000_000
        clock.request(.screencopy, nowNs: now)
        #expect(clock.nextTickNs == now)
        let target = clock.tick(nowNs: now)
        #expect(target == Self.flip + Self.refresh)
        #expect(clock.composing?.scheduledNs == now)
    }

    /// Content that arrives while a capture's frame is armed is latched at
    /// its own deadline, and the capture takes that frame.
    @Test func aCaptureJoinsContentAtTheRepaintDeadline() {
        let deadline = Self.flip + Self.refresh - Self.margin
        var contentFirst = Self.clock()
        contentFirst.request(.surfaceDamage, nowNs: Self.flip + 1_000_000)
        contentFirst.request(.screencopy, nowNs: Self.flip + 2_000_000)
        #expect(contentFirst.nextTickNs == deadline)

        var captureFirst = Self.clock()
        captureFirst.request(.screencopy, nowNs: Self.flip + 1_000_000)
        #expect(captureFirst.nextTickNs == Self.flip + 1_000_000)
        captureFirst.request(.surfaceDamage, nowNs: Self.flip + 1_000_001)
        #expect(captureFirst.nextTickNs == deadline)
        let target = captureFirst.tick(nowNs: deadline)
        #expect(target == Self.flip + Self.refresh)
        #expect(captureFirst.demand.isEmpty)
    }

    /// Captures of a still output compose no faster than it refreshes, and
    /// never later than the repaint deadline would have composed them.
    @Test func capturesOfAStillOutputKeepItsPace() {
        var clock = Self.clock()
        let first = Self.flip + 2_000_000
        clock.request(.screencopy, nowNs: first)
        let composedFirst = clock.tick(nowNs: first)
        #expect(composedFirst != nil)
        clock.unchanged(nowNs: first)

        let deadline = Self.flip + Self.refresh - Self.margin
        clock.request(.screencopy, nowNs: first + 1_000_000)
        #expect(clock.nextTickNs == deadline)
        let composedSecond = clock.tick(nowNs: deadline)
        #expect(composedSecond != nil)
        clock.unchanged(nowNs: deadline)

        // A refresh after the last one, it composes at once again.
        let later = Self.flip + 3 * Self.refresh
        clock.request(.screencopy, nowNs: later)
        #expect(clock.nextTickNs == later)
    }

    /// An animation's first or last steps can round to the pixels already
    /// shown. Its next frame aims at the next presentation: at the same one it
    /// would draw the same step again. Whatever else arrives still makes the
    /// first presentation it can.
    @Test(arguments: [false, true])
    func anAnimationThatChangedNothingMovesOnToTheNextPresentation(variable: Bool) throws {
        var clock = Self.clock()
        clock.setVariableRefresh(variable, nowNs: Self.flip)
        clock.request(.animation, nowNs: Self.flip + 1_000_000)
        let tick = try #require(clock.nextTickNs)
        let aimed = clock.tick(nowNs: tick)
        let target = try #require(aimed)
        clock.unchanged(nowNs: tick)

        clock.request(.animation, nowNs: tick)
        #expect(clock.armed?.targetNs == target + Self.refresh)
        #expect(clock.nextTickNs == target + Self.refresh - clock.leadNs)
        clock.request(.scene, nowNs: tick)
        #expect(clock.armed?.targetNs == target)
    }

    @Test func suspensionHoldsDemandAndResumeRepaintsWithoutAGrid() {
        var clock = Self.clock()
        clock.request(.surfaceDamage, nowNs: Self.flip + 1_000_000)
        clock.suspend()
        #expect(clock.nextTickNs == nil)
        clock.request(.animation, nowNs: Self.flip + 2_000_000)
        #expect(clock.nextTickNs == nil)
        clock.resume(nowNs: Self.flip * 2)
        #expect(clock.demand == [.surfaceDamage, .animation, .recovery])
        #expect(clock.nextTickNs == Self.flip * 2)
    }

    // MARK: Request identity

    /// A clock composing `request`, asked for `reasons`.
    private static func composing(
        _ request: FrameRequestID, for reasons: RedrawReasons = .surfaceDamage
    ) throws -> PresentationClock {
        var clock = Self.clock()
        clock.request(reasons, nowNs: flip)
        let tick = try #require(clock.nextTickNs)
        #expect(clock.tick(nowNs: tick, as: request) != nil)
        return clock
    }

    @Test func onlyTheAwaitedRequestsReplySettlesTheClock() throws {
        let request = FrameRequestID(serial: 7)
        let stale = FrameRequestID(serial: 6)
        let now = Self.flip + Self.refresh
        var clock = try Self.composing(request)

        #expect(
            clock.submitted(
                stale, revision: 3, path: .composed, acceptedNs: now, compiledPipelines: 0) == false
        )
        #expect(clock.unchanged(stale, revision: 3, nowNs: now) == false)
        #expect(clock.blocked(stale) == false)
        #expect(clock.retry(stale, nowNs: now) == false)
        clock.publicationDenied(stale)
        #expect(clock.composing?.request == request)
        #expect(clock.acknowledgedRevision != 3)
        #expect(clock.flight == nil)
        #expect(clock.awaiting == nil)

        #expect(
            clock.submitted(
                request, revision: 4, path: .composed, acceptedNs: now, compiledPipelines: 0)
                == true)
        #expect(clock.acknowledgedRevision == 4)
        #expect(clock.awaitsFlip(of: request))
        // The same reply again has nothing left to settle.
        #expect(
            clock.submitted(
                request, revision: 5, path: .composed, acceptedNs: now, compiledPipelines: 0)
                == false)
        #expect(clock.acknowledgedRevision == 4)

        #expect(clock.presented(stale, atNs: now, readyNs: now, nowNs: now) == nil)
        clock.discarded(stale, nowNs: now)
        #expect(clock.awaitsFlip(of: request))
        #expect(
            clock.presented(request, atNs: now, readyNs: now, nowNs: now)?.request == request)
        #expect(clock.flight == nil)
    }

    /// A blocked output composes again only when the binding returns the
    /// credit that request lacked, with everything asked of it meanwhile.
    @Test func creditForAnotherRequestReleasesNothing() throws {
        let request = FrameRequestID(serial: 7)
        let now = Self.flip + Self.refresh
        var clock = try Self.composing(request)
        #expect(clock.blocked(request) == true)
        clock.request(.animation, nowNs: now)
        #expect(clock.nextTickNs == nil)
        clock.credited(.binding(FrameRequestID(serial: 6)), nowNs: now)
        clock.credited(.publication, nowNs: now)
        #expect(clock.nextTickNs == nil)
        clock.credited(.binding(request), nowNs: now)
        #expect(clock.nextTickNs != nil)
        #expect(clock.demand == [.surfaceDamage, .animation])
    }

    @Test func aDeniedPublicationWaitsForRoomAndKeepsItsDemand() throws {
        let request = FrameRequestID(serial: 7)
        let now = Self.flip + Self.refresh
        var clock = try Self.composing(request, for: .animation)
        clock.publicationDenied(request)
        #expect(clock.awaiting == .publication)
        #expect(clock.nextTickNs == nil)
        clock.credited(.binding(request), nowNs: now)
        #expect(clock.nextTickNs == nil)
        clock.credited(.publication, nowNs: now)
        #expect(clock.nextTickNs != nil)
        #expect(clock.demand == .animation)
    }

    /// The new binding has shown nothing: it wants what the old one was
    /// composing, and takes none of its reports.
    @Test func aReplacedBindingRestoresTheWorkAndIgnoresTheOldReports() throws {
        let request = FrameRequestID(serial: 7)
        let now = Self.flip + Self.refresh
        var composing = try Self.composing(request)
        composing.rebound(nowNs: now)
        #expect(composing.demand.contains(.surfaceDamage))
        #expect(composing.nextTickNs != nil)
        #expect(
            composing.submitted(
                request, revision: 9, path: .composed, acceptedNs: now, compiledPipelines: 0)
                == false)
        #expect(composing.flight == nil)
        #expect(composing.acknowledgedRevision == nil)

        var flying = try Self.composing(request)
        #expect(
            flying.submitted(
                request, revision: 9, path: .composed, acceptedNs: now, compiledPipelines: 0)
                == true)
        flying.rebound(nowNs: now)
        #expect(flying.flight == nil)
        #expect(flying.acknowledgedRevision == nil)
        #expect(flying.presented(request, atNs: now, readyNs: now, nowNs: now) == nil)
        #expect(flying.lastFlipNs == nil)

        var blocked = try Self.composing(request)
        #expect(blocked.blocked(request) == true)
        blocked.rebound(nowNs: now)
        #expect(blocked.awaiting == nil)
        #expect(blocked.nextTickNs != nil)
    }

    @Test func suspensionKeepsTheDemandOfTheFrameItAbandons() throws {
        let request = FrameRequestID(serial: 7)
        let now = Self.flip + Self.refresh
        var clock = try Self.composing(request, for: .lockTransition)
        clock.suspend()
        #expect(clock.demand.contains(.lockTransition))
        #expect(
            clock.submitted(
                request, revision: 1, path: .composed, acceptedNs: now, compiledPipelines: 0)
                == false)
        clock.resume(nowNs: now)
        #expect(clock.nextTickNs != nil)
    }
}
