import CompositorDisplayPlanning
import Testing

/// One dated refresh predicts those after it, for an output's cursor plane and
/// its frames alike.
@Suite struct RefreshTimelineTests {
    static let period: UInt64 = 8_333_333
    static let dated: UInt64 = 5_000_000_000
    static let margin = RefreshTimeline.commitMarginNs

    /// A timeline whose last frame showed at `dated`, as KMS drivers date it.
    static func timeline(variable: Bool = false) -> RefreshTimeline {
        var timeline = RefreshTimeline(refreshNs: period, isVariable: variable)
        timeline.completed(acceptedNs: dated - margin, datedNs: dated, isFrame: true)
        return timeline
    }

    @Test func nothingIsPredictedBeforeARefreshIsDated() {
        var timeline = RefreshTimeline(refreshNs: Self.period)
        #expect(timeline.refresh(reachedAt: Self.dated) == nil)
        #expect(timeline.frameRefresh(reachedAt: Self.dated) == nil)
        // A completion without a usable date tells nothing either.
        timeline.completed(acceptedNs: Self.dated, datedNs: nil, isFrame: true)
        #expect(timeline.refreshedNs == nil)
        #expect(timeline.takenNs == nil)
    }

    @Test func aDatePredictsTheGridForASecond() {
        let timeline = Self.timeline()
        let next = Self.dated + Self.period
        #expect(timeline.refresh(reachedAt: Self.dated - 1) == next)
        #expect(timeline.refresh(reachedAt: next) == next)
        #expect(timeline.refresh(reachedAt: next + 1) == next + Self.period)
        let last = Self.dated + RefreshTimeline.lifetimeNs
        #expect(timeline.refresh(reachedAt: last) == Self.dated + 121 * Self.period)
        #expect(timeline.refresh(reachedAt: last + 1) == nil)
        #expect(timeline.frameRefresh(reachedAt: last + 1) == nil)
    }

    /// NVIDIA's driver completes a commit as soon as it took it, and dates it
    /// with the refresh before the one that shows it.
    @Test func aCompletionDatedBeforeItsRefreshTakesTheOneAfter() {
        var timeline = RefreshTimeline(refreshNs: Self.period)
        timeline.completed(
            acceptedNs: Self.dated + 5_000_000, datedNs: Self.dated, before: true, isFrame: true)
        let refresh = Self.dated + Self.period
        #expect(timeline.takenNs == refresh)
        #expect(timeline.refreshedNs == Self.dated)
        // Another frame needs the next one. The cursor plane can still join.
        let now = Self.dated + 5_200_000
        #expect(timeline.frameRefresh(reachedAt: now) == refresh + Self.period)
        #expect(timeline.refresh(reachedAt: now) == refresh)

        // The refresh came while the kernel took the commit, and is the date.
        timeline.completed(
            acceptedNs: refresh - 20_000, datedNs: refresh, before: true, isFrame: true)
        #expect(timeline.takenNs == refresh + Self.period)
        // The date is older than the refresh before the commit.
        let late = refresh + 2 * Self.period + 1_000
        timeline.completed(
            acceptedNs: late, datedNs: refresh, before: true, isFrame: true)
        #expect(timeline.takenNs == refresh + 3 * Self.period)
    }

    /// A commit of the cursor plane alone dates the grid, and leaves its
    /// refresh to a frame that still makes it.
    @Test func theCursorPlaneTakesNoRefresh() {
        var timeline = Self.timeline()
        let refresh = Self.dated + 4 * Self.period
        timeline.completed(
            acceptedNs: refresh - Self.margin, datedNs: refresh - Self.period, before: true,
            isFrame: false)
        #expect(timeline.takenNs == Self.dated)
        #expect(timeline.refreshedNs == refresh - Self.period)
        #expect(timeline.frameRefresh(reachedAt: refresh - 500_000) == refresh)
    }

    /// Dates lie a few microseconds off the grid. That gives no frame the
    /// refresh the last one took.
    @Test func aDateThatMovesTheGridSlightlyFreesNoRefresh() throws {
        let before = Self.dated - Self.period
        for moved in [before - 7_000, before, before + 7_000] {
            var timeline = RefreshTimeline(refreshNs: Self.period)
            let accepted = Self.dated - Self.margin
            timeline.completed(
                acceptedNs: accepted, datedNs: before, before: true, isFrame: true)
            timeline.completed(
                acceptedNs: accepted + 1_000, datedNs: moved, before: true, isFrame: false)
            let refreshed = try #require(timeline.refreshedNs)
            #expect(
                timeline.frameRefresh(reachedAt: accepted + 2_000)
                    == refreshed + 2 * Self.period)
        }
    }

    @Test func anOlderDateMovesNothingBack() {
        var timeline = Self.timeline()
        timeline.completed(
            acceptedNs: Self.dated, datedNs: Self.dated - Self.period, isFrame: false)
        #expect(timeline.refreshedNs == Self.dated)
    }

    @Test func aCompletionWithoutADateTakesThePredictedRefresh() {
        var timeline = Self.timeline()
        let accepted = Self.dated + Self.period + 1
        timeline.completed(acceptedNs: accepted, datedNs: nil, isFrame: true)
        #expect(timeline.takenNs == Self.dated + 2 * Self.period)
        #expect(timeline.refreshedNs == Self.dated)
        #expect(
            timeline.frameRefresh(reachedAt: accepted) == Self.dated + 3 * Self.period)
    }

    /// At variable refresh the panel shows a commit as it arrives, a period
    /// after the last one at the soonest. A date of an earlier refresh then
    /// says nothing of the commit.
    @Test func variableRefreshFollowsCommitsRatherThanAGrid() {
        var timeline = Self.timeline(variable: true)
        let soonest = Self.dated + Self.period
        #expect(timeline.frameRefresh(reachedAt: Self.dated + 1_000) == soonest)
        #expect(timeline.refresh(reachedAt: soonest + 1_234) == soonest + 1_234)
        timeline.completed(
            acceptedNs: soonest, datedNs: soonest - 1, before: true, isFrame: true)
        #expect(timeline.takenNs == nil)
        #expect(timeline.refreshedNs == Self.dated)
    }
}
