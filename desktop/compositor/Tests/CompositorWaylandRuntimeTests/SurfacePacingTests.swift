@testable import FramePlanning
import Renderer
import Testing

@testable import CompositorWaylandRuntime

struct SurfacePacingTests {
    private func pair(_ fast: Int) -> [PacingOutput] {
        [
            .init(id: 1, area: Double(100 - fast), refreshNs: 16_666_667),
            .init(id: 2, area: Double(fast), refreshNs: 6_944_444),
        ]
    }

    @Test func crossingAndReturningUseTheSameCoverageThresholdInEitherOrder() {
        let coverage = [0, 1, 49, 51, 50, 49, 60, 61, 100, 60, 49, 40, 39, 1, 0]
        for reverse in [false, true] {
            var previous: UInt64?
            let clocks = coverage.map { fast -> UInt64? in
                let outputs = pair(fast)
                previous = PacingOutput.choose(
                    reverse ? outputs.reversed() : outputs, previous: previous)
                return previous
            }
            #expect(clocks == [1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 1, 1, 1])
        }

        // Compare the same trace with fastest-active and the pairwise
        // area-or-refresh comparator, including a stationary sliver.
        let fastest = coverage.map { fast in
            pair(fast).filter { $0.area > 0 }.min { $0.refreshNs < $1.refreshNs }?.id
        }
        #expect(fastest == [1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1])
        let still = pair(1)
        func compare(_ first: PacingOutput, _ second: PacingOutput) -> UInt64 {
            second.area >= first.area * 2 || second.refreshNs < first.refreshNs
                ? second.id : first.id
        }
        #expect(compare(still[0], still[1]) == 2)
        #expect(compare(still[1], still[0]) == 1)
        #expect(PacingOutput.choose(still, previous: 2) == 1)
        #expect(PacingOutput.choose(still.reversed(), previous: 1) == 1)
    }

    @Test func tiesUseRefreshThenIdentityAndLossReassignsImmediately() {
        #expect(PacingOutput.choose(pair(50), previous: nil) == 2)
        let equal = pair(50).map { PacingOutput(id: $0.id, area: $0.area, refreshNs: 10) }
        #expect(PacingOutput.choose(equal.reversed(), previous: nil) == 1)
        #expect(PacingOutput.choose([equal[0]], previous: 2) == 1)
        #expect(PacingOutput.choose([], previous: 1) == nil)
    }

    @Test func duplicateViewsAndHigherDensityDoNotIncreaseLogicalCoverage() {
        let small = FrameContribution.direct(
            clientSurfaceID: 1, content: nil, width: 100, height: 20)
        let large = FrameContribution.direct(
            clientSurfaceID: 1, content: nil, width: 200, height: 40)
        #expect(PacingOutput.area(of: [large, large], scale: 2) == 2000)
        #expect(PacingOutput.area(of: [small], scale: 1) == 2000)
    }
}
