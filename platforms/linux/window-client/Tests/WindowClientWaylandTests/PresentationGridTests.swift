import BitmeadowPresentation
import Testing

@testable import BitmeadowWindowClientWayland

/// A Wayland surface's frame targets come from the refresh grid its
/// presentation feedback reports.
@Suite struct PresentationGridTests {
    private let refresh: UInt64 = 16_666_667

    @Test func beforeAnyFeedbackAFramePresentsWhenReady() {
        let grid = PresentationGrid()
        #expect(grid.target(tickedAt: 5_000) == .immediate(5_000))
    }

    @Test func aTickTargetsTheNextRefreshOnTheGrid() {
        var grid = PresentationGrid()
        grid.presented(at: 1_000_000_000, refreshNanoseconds: refresh, variableRate: false)
        // The callback completes just after the presentation that fed back.
        let target = grid.target(tickedAt: 1_000_200_000)
        #expect(target.presentationNanoseconds == 1_000_000_000 + refresh)
        #expect(target.deadlineNanoseconds == nil)
        #expect(target.refreshIntervalNanoseconds == refresh)
    }

    @Test func aCallbackBeforeTheFlipTargetsTheFollowingRefresh() {
        var grid = PresentationGrid()
        let last: UInt64 = 1_000_000_000
        grid.presented(at: last, refreshNanoseconds: refresh, variableRate: false)
        let tick = last + refresh - 1
        let early = grid.target(tickedAt: tick, earlyCallback: tick)
        #expect(early.presentationNanoseconds == last + 2 * refresh)
        #expect(grid.target(tickedAt: tick + 2, earlyCallback: tick) == early)
        grid.presented(at: last + refresh, refreshNanoseconds: refresh, variableRate: false)
        #expect(grid.target(tickedAt: last + refresh + 1) == early)
        grid.presented(at: last + 2 * refresh, refreshNanoseconds: refresh, variableRate: true)
        let now = last + 2 * refresh + 1
        #expect(grid.target(tickedAt: now, earlyCallback: now) == grid.target(tickedAt: now))
    }

    @Test func aTargetKeptWhileASurfaceRestsMovesToTheNextRefresh() {
        var grid = PresentationGrid()
        let last: UInt64 = 1_000_000_000
        grid.presented(at: last, refreshNanoseconds: refresh, variableRate: false)
        let target = grid.target(tickedAt: last + 1)
        #expect(target.reachable(at: last + refresh - 1) == target)
        for now in [last + refresh, last + 180 * refresh, last + 180 * refresh + 5] {
            #expect(target.reachable(at: now) == grid.target(tickedAt: now))
        }
        #expect(FrameTarget.immediate(5).reachable(at: 9) == .immediate(9))
    }

    @Test func skippedRefreshesAndTicksWithoutFeedbackStayOnTheGrid() {
        var grid = PresentationGrid()
        grid.presented(at: 1_000_000_000, refreshNanoseconds: refresh, variableRate: false)
        // Three refreshes passed with no feedback: discarded frames, or
        // ticks that presented nothing.
        let target = grid.target(tickedAt: 1_000_000_000 + 3 * refresh + 100)
        #expect(target.presentationNanoseconds == 1_000_000_000 + 4 * refresh)
    }

    @Test func aTickExactlyOnARefreshTargetsTheNextOne() {
        var grid = PresentationGrid()
        grid.presented(at: 1_000_000_000, refreshNanoseconds: refresh, variableRate: false)
        let target = grid.target(tickedAt: 1_000_000_000 + refresh)
        #expect(target.presentationNanoseconds == 1_000_000_000 + 2 * refresh)
    }

    @Test func anotherOutputsRefreshReanchorsTheGrid() {
        var grid = PresentationGrid()
        grid.presented(at: 1_000_000_000, refreshNanoseconds: refresh, variableRate: false)
        let faster: UInt64 = 6_944_444
        grid.presented(at: 1_020_000_000, refreshNanoseconds: faster, variableRate: false)
        let target = grid.target(tickedAt: 1_020_100_000)
        #expect(target.presentationNanoseconds == 1_020_000_000 + faster)
        #expect(target.refreshIntervalNanoseconds == faster)
    }

    @Test func variableRefreshTargetsTheEarliestAcceptedPresentation() {
        var grid = PresentationGrid()
        grid.presented(at: 1_000_000_000, refreshNanoseconds: 6_944_444, variableRate: true)
        // Before the fastest refresh has passed, the panel cannot present.
        #expect(grid.target(tickedAt: 1_000_100_000) == .immediate(1_006_944_444))
        // After it, the frame presents as soon as it is ready.
        #expect(grid.target(tickedAt: 1_030_000_000) == .immediate(1_030_000_000))
    }

    @Test func noReportedRefreshPresentsWhenReady() {
        var grid = PresentationGrid()
        grid.presented(at: 1_000_000_000, refreshNanoseconds: 0, variableRate: false)
        #expect(grid.target(tickedAt: 1_000_100_000) == .immediate(1_000_100_000))
    }

    @Test func countMissesOnlyForAPredictedFixedRefresh() {
        var grid = PresentationGrid()
        func present(_ instant: UInt64, period: UInt64, variable: Bool = false) -> Bool {
            let target = grid.target(tickedAt: grid.lastPresentation ?? 0)
            return grid.presented(
                at: instant, refreshNanoseconds: period, variableRate: variable, target: target)
        }
        #expect(!present(100, period: 10))
        #expect(!present(110, period: 10))
        #expect(present(130, period: 10))
        #expect(!present(150, period: 5))
        #expect(!present(170, period: 5, variable: true))
        #expect(!present(200, period: 5, variable: true))
        #expect(!present(240, period: 0))
        #expect(!present(260, period: 10))
    }

    @Test func anOlderFeedbackCannotMoveTheGridBack() {
        var grid = PresentationGrid()
        grid.presented(at: 1_000_000_000, refreshNanoseconds: refresh, variableRate: false)
        grid.presented(at: 990_000_000, refreshNanoseconds: 8_000_000, variableRate: false)
        #expect(grid.lastPresentation == 1_000_000_000)
        #expect(grid.refreshNanoseconds == refresh)
    }
}
