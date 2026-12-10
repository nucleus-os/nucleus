import NucleusAppHostProtocols
import Testing

@testable import NucleusWindowClientWayland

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
        #expect(target.deadlineNanoseconds == 1_000_000_000)
        #expect(target.refreshIntervalNanoseconds == refresh)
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

    @Test func anOlderFeedbackCannotMoveTheGridBack() {
        var grid = PresentationGrid()
        grid.presented(at: 1_000_000_000, refreshNanoseconds: refresh, variableRate: false)
        grid.presented(at: 990_000_000, refreshNanoseconds: 8_000_000, variableRate: false)
        #expect(grid.lastPresentation == 1_000_000_000)
        #expect(grid.refreshNanoseconds == refresh)
    }
}
