import CompositorDisplayPlanning
import Testing

@testable import CompositorServer

extension FrameRequestID {
    fileprivate var submission: DisplaySubmissionID {
        .init(outputID: 1, outputGeneration: 2, serial: serial &+ 100)
    }
}

/// The reports of a backend that answers each request before the next thing
/// happens, for the tests that only time frames.
extension PresentationClock {
    fileprivate mutating func tick(nowNs: UInt64) -> UInt64? {
        tick(nowNs: nowNs, as: FrameRequestID(serial: nowNs))
    }

    fileprivate mutating func submitted(nowNs: UInt64) {
        guard let request = composing?.request else { return }
        submitted(
            request, as: request.submission, revision: 0, acceptedNs: nowNs, compiledPipelines: 0)
    }

    fileprivate mutating func unchanged(nowNs: UInt64) {
        guard let request = composing?.request else { return }
        unchanged(request, revision: 0, nowNs: nowNs)
    }

    fileprivate mutating func retry(nowNs: UInt64) {
        guard let request = composing?.request else { return }
        retry(request, nowNs: nowNs)
    }

    /// The frame in flight showed at `shownNs`, as the kernel dates it.
    @discardableResult
    fileprivate mutating func presented(
        atNs shownNs: UInt64, readyNs: UInt64? = nil, variable: Bool = false
    ) -> FrameTiming? {
        guard let id = flight?.id else { return nil }
        var refreshed =
            timeline.isVariable == variable
            ? timeline : RefreshTimeline(refreshNs: refreshNs, isVariable: variable)
        refreshed.completed(acceptedNs: shownNs, datedNs: shownNs, isFrame: true)
        return completed(id, readyNs: readyNs, on: refreshed, nowNs: shownNs)
            .map { presented($0, atNs: shownNs) }
    }
}

/// An output's clock composes each frame at its repaint deadline, aimed at
/// the first vblank that deadline can make.
@Suite struct PresentationClockTests {
    static let refresh: UInt64 = 16_666_667
    static let margin = RefreshTimeline.commitMarginNs
    static let flip: UInt64 = 1_000_000_000
    /// What a frame is given while none was measured.
    static let unmeasured = refresh / 2

    /// A clock whose timeline a flip at `flip` dated, with no frame measured.
    static func clock(variable: Bool = false) -> PresentationClock {
        var clock = PresentationClock(refreshNs: refresh)
        // With no refresh predicted, a frame composes now and aims at when it
        // can be ready.
        clock.request(.surfaceDamage, nowNs: flip - unmeasured)
        let target = clock.tick(nowNs: flip - unmeasured)
        clock.submitted(nowNs: flip - unmeasured)
        clock.presented(atNs: flip, variable: variable)
        #expect(target == flip)
        #expect(clock.missedFrames == 0)
        return clock
    }

    /// An output that shows each frame at the first vblank once it is ready.
    private struct Output {
        struct Shown {
            let tickNs: UInt64
            let targetNs: UInt64
            let shownNs: UInt64
        }

        var clock = PresentationClockTests.clock()
        var flipNs = PresentationClockTests.flip

        /// Show a frame that is ready `costNs` after its deadline, asked for at
        /// `askedNs` or with the last flip.
        @discardableResult
        mutating func show(costNs: UInt64, askedNs: UInt64? = nil) throws -> Shown {
            clock.request(.surfaceDamage, nowNs: askedNs ?? flipNs)
            let tick = try #require(clock.nextTickNs)
            let aimed = clock.tick(nowNs: tick)
            let target = try #require(aimed)
            clock.submitted(nowNs: tick)
            let ready = tick + costNs
            let refresh = PresentationClockTests.refresh
            flipNs += (ready - flipNs + refresh - 1) / refresh * refresh
            clock.presented(atNs: flipNs, readyNs: ready)
            return Shown(tickNs: tick, targetNs: target, shownNs: flipNs)
        }
    }

    // MARK: When a frame starts

    @Test func onlyConsumingAnArmedDeadlineWakesTheOutput() throws {
        var clock = Self.clock()
        #expect(clock.repaintWakes == 1)
        #expect(clock.tick(nowNs: Self.flip) == nil)
        clock.request(.surfaceDamage, nowNs: Self.flip)
        let tick = try #require(clock.nextTickNs)
        #expect(clock.tick(nowNs: tick - 1) == nil)
        #expect(clock.repaintWakes == 1)
        #expect(clock.tick(nowNs: tick) != nil)
        #expect(clock.repaintWakes == 2)
        #expect(clock.tick(nowNs: tick) == nil)
        clock.unchanged(nowNs: tick)
        #expect(clock.tick(nowNs: tick + Self.refresh) == nil)
        #expect(clock.repaintWakes == 2)
    }

    @Test func theLeadIncludesCommitWorkButExcludesTheDisplayHold() throws {
        var clock = Self.clock()
        clock.request(.surfaceDamage, nowNs: Self.flip)
        let tick = try #require(clock.nextTickNs)
        let request = FrameRequestID(serial: 1)
        let aimed = clock.tick(nowNs: tick, as: request)
        let target = try #require(aimed)
        let ready = tick + 500_000
        let accepted = tick + 6_000_000
        clock.submitted(nowNs: accepted)
        var timeline = clock.timeline
        timeline.completed(acceptedNs: accepted, datedNs: target, isFrame: true)
        let timing = clock.completed(
            request.submission, readyNs: ready, commitWorkNs: 300_000, on: timeline, nowNs: target)
        #expect(timing?.readyNs == ready)
        #expect(timing?.commitNs == accepted)
        #expect(clock.leadNs == 800_000 + Self.margin)
        clock.request(.surfaceDamage, nowNs: target)
        #expect(clock.nextTickNs == target + Self.refresh - 800_000 - Self.margin)
    }

    @Test func damageBeforeTheDeadlinePresentsAtTheNextVblank() {
        var clock = Self.clock()
        let vblank = Self.flip + Self.refresh
        let deadline = vblank - Self.unmeasured
        clock.request(.surfaceDamage, nowNs: deadline - 1)
        #expect(clock.nextTickNs == deadline)
        #expect(clock.tick(nowNs: deadline - 1) == nil)
        #expect(clock.tick(nowNs: deadline) == vblank)
    }

    /// A frame asked for past the slowest one's deadline starts at once where
    /// it makes the refresh by taking as long as the last one did.
    @Test func damageAfterTheDeadlineStartsAtOnceIfItCanStillMakeTheVblank() throws {
        var output = Output()
        try output.show(costNs: 6_000_000)
        try output.show(costNs: 2_000_000)
        let clock = output.clock
        let vblank = output.flipNs + Self.refresh
        #expect(clock.leadNs == 6_000_000 + Self.margin)
        let deadline = vblank - clock.leadNs
        #expect(clock.schedule(composingNoEarlierThan: output.flipNs) == (vblank, deadline))

        let last = vblank - 2_000_000 - Self.margin
        for asked in [deadline + 1, last] {
            #expect(clock.schedule(composingNoEarlierThan: asked) == (vblank, asked))
        }
        #expect(
            clock.schedule(composingNoEarlierThan: last + 1)
                == (vblank + Self.refresh, deadline + Self.refresh))
        #expect(clock.startForTarget(vblank) == last)
    }

    /// A completion can arrive long before the refresh that shows its frame.
    /// The frame after it needs another refresh.
    @Test func aFrameNeverAimsAtTheRefreshItsPredecessorTook() throws {
        var clock = Self.clock()
        clock.request(.surfaceDamage, nowNs: Self.flip)
        let tick = try #require(clock.nextTickNs)
        let vblank = clock.tick(nowNs: tick)
        #expect(vblank == Self.flip + Self.refresh)
        clock.submitted(nowNs: tick)
        let request = try #require(clock.flight?.timing.request)
        var timeline = clock.timeline
        timeline.completed(acceptedNs: tick, datedNs: Self.flip, before: true, isFrame: true)
        let ready = tick + 100_000
        clock.completed(request.submission, readyNs: ready, on: timeline, nowNs: ready)

        clock.request(.surfaceDamage, nowNs: ready)
        #expect(clock.armed?.targetNs == Self.flip + 2 * Self.refresh)
        #expect(clock.nextTickNs == Self.flip + 2 * Self.refresh - 100_000 - Self.margin)
    }

    /// A dated refresh predicts the grid for a second. Work after that starts
    /// at once, and has no refresh to miss.
    @Test func workAfterIdleStartsAtOnce() throws {
        var output = Output()
        try output.show(costNs: 3_000_000)
        let lead = 3_000_000 + Self.margin
        #expect(output.clock.leadNs == lead)

        let last = output.flipNs + RefreshTimeline.lifetimeNs - lead
        var predicted = output.clock
        predicted.request(.surfaceDamage, nowNs: last)
        #expect(predicted.armed?.refreshedNs == output.flipNs)
        #expect((try #require(predicted.armed).targetNs - output.flipNs) % Self.refresh == 0)

        let asked = last + 1
        output.clock.request(.surfaceDamage, nowNs: asked)
        #expect(output.clock.armed?.refreshedNs == nil)
        #expect(output.clock.nextTickNs == asked)
        #expect(output.clock.tick(nowNs: asked) == asked + lead)
        output.clock.submitted(nowNs: asked)
        let shown = output.clock.presented(atNs: asked + 2 * Self.refresh, readyNs: asked + lead)
        #expect(shown?.missedDeadline == nil)
        #expect(output.clock.missedFrames == 0)
    }

    @Test func aFrameHoldsItsTargetWhenComposedLate() {
        var clock = Self.clock()
        let vblank = Self.flip + Self.refresh
        clock.request(.surfaceDamage, nowNs: Self.flip + 1_000_000)
        // The loop woke late; the frame still aims at the vblank it armed for.
        #expect(clock.tick(nowNs: vblank + 2_000_000) == vblank)
        clock.submitted(nowNs: vblank + 2_000_000)
        clock.presented(atNs: vblank + Self.refresh)
        #expect(clock.missedFrames == 1)
    }

    @Test func demandWhileAFrameIsInFlightArmsAfterItsFlip() {
        var clock = Self.clock()
        let vblank = Self.flip + Self.refresh
        clock.request(.surfaceDamage, nowNs: Self.flip)
        _ = clock.tick(nowNs: vblank - Self.unmeasured)
        clock.submitted(nowNs: vblank - Self.unmeasured)
        clock.request(.animation, nowNs: vblank - 500_000)
        #expect(clock.nextTickNs == nil)
        clock.presented(atNs: vblank)
        #expect(clock.nextTickNs == vblank + Self.refresh - Self.unmeasured)
        #expect(clock.demand == .animation)
        _ = clock.tick(nowNs: vblank + Self.refresh - Self.unmeasured)
        #expect(clock.composing?.requestedNs == vblank - 500_000)
        #expect(clock.composing?.armedNs == vblank)
        #expect(clock.composing?.refreshedNs == vblank)
    }

    /// A frame can start at once while one composes, else at the armed
    /// deadline, else where a frame asked for then would start, never before
    /// the flip in flight. An output that presented nothing for a second and
    /// wants nothing has no next frame.
    @Test func theNextCompositionIsTheEarliestAFrameCanStart() {
        let clock = Self.clock()
        let deadline = Self.flip + Self.refresh - Self.unmeasured
        let now = Self.flip + 1_000
        var asked = clock
        asked.request(.surfaceDamage, nowNs: now)
        #expect(asked.nextTickNs == deadline)
        #expect(clock.nextCompositionNs(nowNs: now) == deadline)
        #expect(asked.nextCompositionNs(nowNs: now) == deadline)

        _ = asked.tick(nowNs: deadline)
        #expect(asked.nextCompositionNs(nowNs: deadline + 10) == deadline + 10)
        asked.submitted(nowNs: deadline + 100)
        #expect(asked.nextCompositionNs(nowNs: deadline + 200) == deadline + Self.refresh)

        #expect(clock.nextCompositionNs(nowNs: Self.flip + 1_000_000_001) == nil)
        var suspended = clock
        suspended.suspend()
        #expect(suspended.nextCompositionNs(nowNs: now) == nil)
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

    // MARK: What frames cost

    @Test func theSlowestRecentCompositionSetsTheLeadUntilItLeavesTheWindow() throws {
        var output = Output()
        try output.show(costNs: 6_000_000)
        // Cheaper frames keep the lead while the slow one is in the window.
        for _ in 1..<PresentationClock.costWindow {
            let from = output.flipNs
            let shown = try output.show(costNs: 1_000_000)
            #expect(shown.tickNs == from + Self.refresh - 6_000_000 - Self.margin)
            #expect(output.clock.compositionCostNs == 6_000_000)
        }
        // One more pushes it out.
        try output.show(costNs: 1_000_000)
        #expect(output.clock.leadNs == 1_000_000 + Self.margin)
        #expect(output.clock.missedFrames == 0)
    }

    /// A timer that wakes late costs a frame as much as a slow render does.
    @Test func aCostCountsFromTheDeadline() throws {
        var clock = Self.clock()
        clock.request(.surfaceDamage, nowNs: Self.flip)
        let deadline = try #require(clock.nextTickNs)
        _ = clock.tick(nowNs: deadline + 500_000)
        clock.submitted(nowNs: deadline + 600_000)
        clock.presented(atNs: Self.flip + Self.refresh, readyNs: deadline + 6_000_000)
        #expect(clock.compositionCostNs == 6_000_000)
    }

    @Test func aBackendThatCannotTellReadinessMeasuresNothing() {
        var clock = Self.clock()
        clock.request(.surfaceDamage, nowNs: Self.flip)
        _ = clock.tick(nowNs: clock.nextTickNs!)
        clock.submitted(nowNs: Self.flip)
        clock.presented(atNs: Self.flip + Self.refresh)
        #expect(clock.compositionCostNs == 0)
        #expect(clock.leadNs == Self.unmeasured)
    }

    @Test func framesThatAlwaysOverrunARefreshAimAtOneTheyCanMake() throws {
        var output = Output()
        let first = try output.show(costNs: 25_000_000)
        #expect(first.shownNs == first.targetNs + Self.refresh)
        // Two refreshes hold the work. It keeps the rate it had and starts
        // as late as that allows.
        for _ in 0..<4 {
            let from = output.flipNs
            let shown = try output.show(costNs: 25_000_000)
            #expect(shown.targetNs == from + 2 * Self.refresh)
            #expect(shown.tickNs == shown.targetNs - 25_000_000 - Self.margin)
            #expect(shown.shownNs == shown.targetNs)
        }
        // The first frame that fits is ready a refresh before it aimed, and
        // from then on every refresh is aimed at again.
        let early = try output.show(costNs: 2_000_000)
        #expect(early.shownNs == early.targetNs - Self.refresh)
        let from = output.flipNs
        let next = try output.show(costNs: 2_000_000)
        #expect(next.targetNs == from + Self.refresh)
        #expect(next.shownNs == next.targetNs)
        #expect(output.clock.missedFrames == 1)
    }

    /// One slow frame starts those after it early for as long as it is
    /// remembered. It takes only its successor's refresh from work that arrives
    /// late.
    @Test func oneSlowFrameDoesNotKeepDeferringLateWork() throws {
        var output = Output()
        try output.show(costNs: 1_000_000)
        try output.show(costNs: 14_000_000)
        let afterSlow = output.flipNs + 3_000_000
        #expect(
            output.clock.target(composingNoEarlierThan: afterSlow)
                == output.flipNs + 2 * Self.refresh)
        try output.show(costNs: 1_000_000)
        let late = output.flipNs + 3_000_000
        #expect(output.clock.leadNs == 14_000_000 + Self.margin)
        #expect(
            output.clock.schedule(composingNoEarlierThan: late)
                == (output.flipNs + Self.refresh, late))
    }

    @Test func aReplacedBindingMeasuresItsOwnFrames() throws {
        var output = Output()
        for _ in 0..<3 { try output.show(costNs: 9_000_000) }
        let missed = output.clock.missedFrames
        output.clock.rebound(nowNs: output.flipNs)
        #expect(output.clock.timeline.refreshedNs == nil)
        #expect(output.clock.compositionCostNs == 0)
        // Setting its mode is no frame's cost, and misses nothing.
        try output.show(costNs: 110_000_000)
        #expect(output.clock.compositionCostNs == 0)
        #expect(output.clock.missedFrames == missed)
        for _ in 0..<2 { try output.show(costNs: 1_000_000) }
        #expect(output.clock.leadNs == 1_000_000 + Self.margin)
    }

    // MARK: Missed frames

    @Test(arguments: [0, 1] as [UInt64])
    func aFrameMissesPastHalfARefreshAfterItsTarget(extra: UInt64) throws {
        var clock = Self.clock()
        clock.request(.surfaceDamage, nowNs: Self.flip)
        let tick = try #require(clock.nextTickNs)
        let aimed = clock.tick(nowNs: tick)
        let target = try #require(aimed)
        clock.submitted(nowNs: tick)
        let shownNs = target + Self.refresh / 2 + extra
        let report = clock.presented(atNs: shownNs, readyNs: tick)
        let shown = try #require(report)
        #expect(shown.presentationNs == shownNs)
        #expect(shown.missedDeadline == (extra == 1))
        #expect(clock.missedFrames == extra)
        #expect(clock.lastCompleted == shown)
    }

    /// When a frame showed can be known after its successor completed. It is
    /// judged against its own target, while the output stays on that grid.
    @Test func aLateReportIsJudgedOnTheGridItsFrameAimedAt() throws {
        var clock = Self.clock()
        func complete(_ clock: inout PresentationClock, variable: Bool = false) throws
            -> FrameTiming
        {
            let from = try #require(clock.timeline.takenNs)
            clock.request(.surfaceDamage, nowNs: from)
            let tick = try #require(clock.nextTickNs)
            _ = clock.tick(nowNs: tick)
            clock.submitted(nowNs: tick)
            let request = try #require(clock.flight?.timing.request)
            var timeline =
                variable
                ? RefreshTimeline(refreshNs: Self.refresh, isVariable: true) : clock.timeline
            timeline.completed(
                acceptedNs: tick, datedNs: from + Self.refresh, isFrame: true)
            let completed = clock.completed(
                request.submission, readyNs: tick, on: timeline, nowNs: tick)
            return try #require(completed)
        }
        let timing = try complete(&clock)
        #expect(timing.presentationNs == nil)
        #expect(timing.missedDeadline == nil)
        #expect(clock.missedFrames == 0)
        let late = timing.targetNs + Self.refresh

        var successor = clock
        let following = try complete(&successor)
        #expect(successor.presented(timing, atNs: late).missedDeadline == true)
        #expect(successor.missedFrames == 1)
        #expect(successor.lastCompleted == following)

        var retimed = clock
        retimed.setRefresh(Self.refresh / 2, nowNs: late)
        retimed.setRefresh(Self.refresh, nowNs: late)
        #expect(retimed.presented(timing, atNs: late).missedDeadline == nil)
        #expect(retimed.missedFrames == 0)

        _ = try complete(&clock, variable: true)
        #expect(clock.presented(timing, atNs: late).missedDeadline == nil)
        #expect(clock.missedFrames == 0)
    }

    // MARK: Modes

    @Test func aModeChangeWaitsForItsFirstFlipToDateTheTimeline() {
        var clock = Self.clock()
        let now = Self.flip + 3_000_000
        clock.request(.surfaceDamage, nowNs: now)
        let refresh144: UInt64 = 6_944_444
        clock.setRefresh(refresh144, nowNs: now)
        #expect(clock.timeline.refreshedNs == nil)
        // Nothing predicted yet: the frame composes now.
        #expect(clock.nextTickNs == now)
        #expect(clock.tick(nowNs: now) == now + refresh144 / 2)
        clock.submitted(nowNs: now)
        let shown = now + 4_000_000
        clock.presented(atNs: shown)
        clock.request(.surfaceDamage, nowNs: shown)
        #expect(clock.nextTickNs == shown + refresh144 - refresh144 / 2)
    }

    @Test func variableRefreshPresentsWhenReadyAndNoSoonerThanARefresh() {
        var clock = Self.clock(variable: true)
        // Soon after the flip: the panel waits out one refresh.
        clock.request(.surfaceDamage, nowNs: Self.flip + 2_000_000)
        #expect(clock.armed?.targetNs == Self.flip + Self.refresh)
        _ = clock.tick(nowNs: clock.nextTickNs!)
        clock.submitted(nowNs: Self.flip + 2_000_000)
        clock.presented(atNs: Self.flip + Self.refresh, variable: true)
        // Long after it: the frame presents as soon as it can be ready.
        let later = Self.flip + 100_000_000
        clock.request(.surfaceDamage, nowNs: later)
        #expect(clock.nextTickNs == later)
        #expect(clock.armed?.targetNs == later + Self.unmeasured)
    }

    // MARK: Timers

    @Test func aTimerComposesAtTheFirstDeadlineAtOrAfterItsTime() {
        var clock = Self.clock()
        let due = Self.flip + 150_000_000
        clock.wake(atNs: due, nowNs: Self.flip)
        let tick = clock.nextTickNs!
        #expect(tick >= due)
        #expect(tick < due + Self.refresh)
        #expect((clock.armed!.targetNs - Self.flip) % Self.refresh == 0)
        #expect(clock.tick(nowNs: tick) != nil)
        #expect(clock.timerNs == nil)
        #expect(clock.composing?.requestedNs == nil)
        #expect(clock.composing?.armedNs == Self.flip)
        #expect(clock.composing?.earliestNs == due)
    }

    @Test func aTimerLaterThanAnArmedFrameWaitsForItsOwnDeadline() {
        var clock = Self.clock()
        let vblank = Self.flip + Self.refresh
        clock.request(.surfaceDamage, nowNs: Self.flip + 1_000_000)
        clock.wake(atNs: Self.flip + 100_000_000, nowNs: Self.flip + 1_000_000)
        #expect(clock.tick(nowNs: vblank - Self.unmeasured) == vblank)
        clock.submitted(nowNs: vblank - Self.unmeasured)
        clock.presented(atNs: vblank)
        #expect(clock.nextTickNs! >= Self.flip + 100_000_000)
    }

    /// A frame armed for a later timer does not hold back demand: an
    /// animation asking for its next frame after a flip composes at the next
    /// deadline, not at a layout transaction's timeout still pending.
    @Test func demandAfterAFlipComposesBeforeAPendingTimer() {
        var clock = Self.clock()
        clock.wake(atNs: Self.flip + 150_000_000, nowNs: Self.flip)
        #expect(clock.nextTickNs! >= Self.flip + 150_000_000)
        clock.request(.animation, nowNs: Self.flip + 2_000_000)
        let vblank = Self.flip + Self.refresh
        #expect(clock.nextTickNs == vblank - Self.unmeasured)
        #expect(clock.tick(nowNs: vblank - Self.unmeasured) == vblank)
        // The timer still composes at its own deadline afterward.
        clock.submitted(nowNs: vblank - Self.unmeasured)
        clock.presented(atNs: vblank)
        #expect(clock.nextTickNs! >= Self.flip + 150_000_000)
    }

    // MARK: Captures

    /// A capture of an output with nothing new to show waits for no deadline.
    @Test func aCaptureAloneComposesAtOnce() {
        var clock = Self.clock()
        let now = Self.flip + 2_000_000
        clock.request(.screencopy, nowNs: now)
        #expect(clock.nextTickNs == now)
        #expect(clock.tick(nowNs: now) == Self.flip + Self.refresh)
        #expect(clock.composing?.scheduledNs == now)
    }

    /// Content that arrives while a capture's frame is armed is latched at
    /// its own deadline, and the capture takes that frame.
    @Test func aCaptureJoinsContentAtTheRepaintDeadline() {
        let deadline = Self.flip + Self.refresh - Self.unmeasured
        var contentFirst = Self.clock()
        contentFirst.request(.surfaceDamage, nowNs: Self.flip + 1_000_000)
        contentFirst.request(.screencopy, nowNs: Self.flip + 2_000_000)
        #expect(contentFirst.nextTickNs == deadline)

        var captureFirst = Self.clock()
        captureFirst.request(.screencopy, nowNs: Self.flip + 1_000_000)
        #expect(captureFirst.nextTickNs == Self.flip + 1_000_000)
        captureFirst.request(.surfaceDamage, nowNs: Self.flip + 1_000_001)
        #expect(captureFirst.nextTickNs == deadline)
        #expect(captureFirst.tick(nowNs: deadline) == Self.flip + Self.refresh)
        #expect(captureFirst.demand.isEmpty)
    }

    /// Captures of a still output compose no faster than it refreshes.
    @Test func capturesOfAStillOutputKeepItsPace() {
        var clock = Self.clock()
        let first = Self.flip + 2_000_000
        clock.request(.screencopy, nowNs: first)
        #expect(clock.tick(nowNs: first) != nil)
        clock.unchanged(nowNs: first)

        let second = first + Self.refresh
        clock.request(.screencopy, nowNs: first + 1_000_000)
        #expect(clock.nextTickNs == second)
        #expect(clock.tick(nowNs: second) == Self.flip + 2 * Self.refresh)
        clock.unchanged(nowNs: second)

        // A refresh after the last one, it composes at once again.
        let later = second + 2 * Self.refresh
        clock.request(.screencopy, nowNs: later)
        #expect(clock.nextTickNs == later)
    }

    /// An animation's first or last steps can round to the pixels already
    /// shown. Its next frame aims at the next presentation: at the same one it
    /// would draw the same step again. Whatever else arrives still makes the
    /// first presentation it can. A capture beside the animation is no news.
    @Test(arguments: [RedrawReasons.animation, [.animation, .screencopy]], [false, true])
    func anAnimationThatChangedNothingMovesOnToTheNextPresentation(
        reasons: RedrawReasons, variable: Bool
    ) throws {
        var clock = Self.clock(variable: variable)
        clock.request(reasons, nowNs: Self.flip + 1_000_000)
        let tick = try #require(clock.nextTickNs)
        let aimed = clock.tick(nowNs: tick)
        let target = try #require(aimed)
        clock.unchanged(nowNs: tick)

        clock.request(reasons, nowNs: tick)
        #expect(clock.armed?.targetNs == target + Self.refresh)
        #expect(clock.nextTickNs == target + Self.refresh - clock.leadNs)
        clock.request(.scene, nowNs: tick)
        #expect(clock.armed?.targetNs == target)
    }

    /// The cursor plane moves for longer than a frame's date predicts. The
    /// frame that follows aims at the refreshes the plane showed on.
    @Test func aFrameAfterPointerMotionAimsAtTheRefreshesTheCursorDated() {
        var clock = Self.clock()
        var timeline = clock.timeline
        for refresh in 1...90 {
            let shownNs = Self.flip + UInt64(refresh) * Self.refresh
            timeline.completed(
                acceptedNs: shownNs - Self.margin, datedNs: shownNs, isFrame: false)
            clock.follow(timeline)
        }
        let next = Self.flip + 91 * Self.refresh
        clock.request(.surfaceDamage, nowNs: next - Self.refresh + 1_000_000)
        #expect(clock.armed?.targetNs == next)
        #expect(clock.nextTickNs == next - Self.unmeasured)

        // A mode the output left, and a report that a frame's completion
        // overtook, date nothing.
        var other = RefreshTimeline(refreshNs: Self.refresh / 2)
        other.completed(acceptedNs: next, datedNs: next, isFrame: false)
        clock.follow(other)
        clock.follow(Self.clock().timeline)
        #expect(clock.timeline == timeline)
    }

    /// The report of a cursor's commit can wait behind the frame before it. A
    /// frame that turned variable refresh on meanwhile dates no refresh, and
    /// its timeline stands all the same.
    @Test func aLateCursorReportDoesNotBringBackAReplacedTimeline() throws {
        let request = FrameRequestID(serial: 7)
        var clock = try Self.composing(request)
        var display = clock.timeline
        let shownNs = Self.flip + Self.refresh
        display.completed(acceptedNs: shownNs - Self.margin, datedNs: shownNs, isFrame: false)
        let late = display

        display = display.restarted(isVariable: true)
        let submitted = clock.submitted(
            request, as: request.submission, revision: 1, acceptedNs: shownNs, compiledPipelines: 0)
        #expect(submitted)
        display.completed(acceptedNs: shownNs, datedNs: nil, isFrame: true)
        let completed = clock.completed(
            request.submission, readyNs: nil, on: display, nowNs: shownNs + 1_000)
        #expect(completed != nil)
        clock.follow(late)
        #expect(clock.timeline == display)
        #expect(clock.timeline.isVariable)
    }

    /// An output that shows nothing new for long predicts no refresh. What asks
    /// it for frames all the same, an animation on its neighbor or a capture,
    /// gets one a refresh. New content gets one at once.
    @Test(
        arguments: [RedrawReasons.animation, .screencopy, [.animation, .screencopy]],
        [false, true])
    func anOutputThatPredictsNothingKeepsItsPace(reason: RedrawReasons, variable: Bool) {
        var clock = Self.clock(variable: variable)
        let idle = Self.flip + RefreshTimeline.lifetimeNs + Self.refresh
        clock.request(reason, nowNs: idle)
        #expect(clock.tick(nowNs: idle) != nil)
        #expect(clock.composing?.refreshedNs == nil)
        clock.unchanged(nowNs: idle + 100_000)

        let asked = idle + 200_000
        clock.request(reason, nowNs: asked)
        #expect(clock.nextTickNs == idle + Self.refresh)
        clock.request(.surfaceDamage, nowNs: asked)
        #expect(clock.nextTickNs == asked)
    }

    @Test func suspensionHoldsDemandAndResumeRepaintsAtOnce() {
        var clock = Self.clock()
        clock.request(.surfaceDamage, nowNs: Self.flip + 1_000_000)
        clock.suspend()
        #expect(clock.nextTickNs == nil)
        clock.request(.animation, nowNs: Self.flip + 2_000_000)
        #expect(clock.nextTickNs == nil)
        // The display may refresh on another grid once it shows again.
        let resumed = Self.flip + 3_000_000
        clock.resume(nowNs: resumed)
        #expect(clock.demand == [.surfaceDamage, .animation, .recovery])
        #expect(clock.nextTickNs == resumed)
        #expect(clock.armed?.refreshedNs == nil)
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
        let timeline = clock.timeline

        #expect(
            clock.submitted(
                stale, as: stale.submission, revision: 3, acceptedNs: now, compiledPipelines: 0)
                == false)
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
                request, as: request.submission, revision: 4, acceptedNs: now, compiledPipelines: 0)
                == true)
        #expect(clock.acknowledgedRevision == 4)
        #expect(clock.awaitsFlip(of: request))
        // The same reply again has nothing left to settle.
        #expect(
            clock.submitted(
                request, as: request.submission, revision: 5, acceptedNs: now, compiledPipelines: 0)
                == false)
        #expect(clock.acknowledgedRevision == 4)

        let reused = DisplaySubmissionID(
            outputID: 1, outputGeneration: 1, serial: request.submission.serial)
        for other in [stale.submission, reused] {
            #expect(clock.completed(other, readyNs: now, on: timeline, nowNs: now) == nil)
            clock.discarded(other, nowNs: now)
            #expect(clock.flight?.id == request.submission)
        }
        let completed = clock.completed(
            request.submission, readyNs: now, on: timeline, nowNs: now)
        #expect(completed?.request == request)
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
        let timeline = composing.timeline
        composing.rebound(nowNs: now)
        #expect(composing.demand.contains(.surfaceDamage))
        #expect(composing.nextTickNs != nil)
        #expect(
            composing.submitted(
                request, as: request.submission, revision: 9, acceptedNs: now, compiledPipelines: 0)
                == false)
        #expect(composing.flight == nil)
        #expect(composing.acknowledgedRevision == nil)

        var flying = try Self.composing(request)
        #expect(
            flying.submitted(
                request, as: request.submission, revision: 9, acceptedNs: now, compiledPipelines: 0)
                == true)
        flying.rebound(nowNs: now)
        #expect(flying.flight == nil)
        #expect(flying.acknowledgedRevision == nil)
        #expect(
            flying.completed(request.submission, readyNs: now, on: timeline, nowNs: now) == nil)
        #expect(flying.timeline.refreshedNs == nil)

        var blocked = try Self.composing(request)
        #expect(blocked.blocked(request) == true)
        blocked.rebound(nowNs: now)
        #expect(blocked.awaiting == nil)
        #expect(blocked.nextTickNs != nil)
    }

    @Test func aTimerSurvivesCreditSuspensionAndAnAbandonedRequest() throws {
        let request = FrameRequestID(serial: 8)
        let now = Self.flip + Self.refresh
        let later = now + 5 * Self.refresh
        var clock = try Self.composing(request)
        #expect(clock.composingClientUpdate)
        clock.wake(atNs: later, nowNs: now)
        #expect(clock.blocked(request) == true)
        clock.request(.animation, nowNs: now)
        clock.suspend()
        clock.credited(.binding(request), nowNs: now)
        #expect(clock.nextTickNs == nil)
        clock.resume(nowNs: now)
        #expect(clock.nextTickNs == now)
        #expect(clock.demand == [.surfaceDamage, .animation, .recovery])
        let resumed = FrameRequestID(serial: 9)
        #expect(clock.tick(nowNs: now, as: resumed) == now + Self.unmeasured)
        #expect(!clock.composingClientUpdate)
        #expect(clock.composing?.requestedNs == Self.flip)
        clock.credited(.binding(request), nowNs: now)
        #expect(clock.retry(request, nowNs: now) == false)
        #expect(clock.unchanged(resumed, revision: 9, nowNs: now) == true)
        #expect(clock.nextTickNs == later)
        #expect(clock.timerNs == later)
        #expect(clock.tick(nowNs: later) == later + Self.unmeasured)
        #expect(clock.timerNs == nil)
        clock.unchanged(nowNs: later)
        #expect(clock.isIdle)
    }

    @Test func suspensionKeepsTheDemandOfTheFrameItAbandons() throws {
        let request = FrameRequestID(serial: 7)
        let now = Self.flip + Self.refresh
        var clock = try Self.composing(request, for: .lockTransition)
        clock.suspend()
        #expect(clock.demand.contains(.lockTransition))
        #expect(
            clock.submitted(
                request, as: request.submission, revision: 1, acceptedNs: now, compiledPipelines: 0)
                == false)
        clock.resume(nowNs: now)
        #expect(clock.nextTickNs != nil)
    }
}
