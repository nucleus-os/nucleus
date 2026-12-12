import NucleusCompositorServerTypes
import NucleusTypes
import Testing

@testable import NucleusCompositorServer

/// An output's scale and logical geometry follow one rule at every scale:
/// the scale is what clients are told, sizes clients read round up, and
/// outputs sit at whole points.
@MainActor
@Suite struct OutputScaleTests {
    private static func mode(_ width: UInt32, _ height: UInt32) -> DisplayMode {
        var mode = DisplayMode()
        mode.pixelWidth = width
        mode.pixelHeight = height
        mode.refreshMhz = 60_000
        return mode
    }

    @Test func theScaleIsInTheProtocolsSteps() {
        let output = OutputState(
            id: 1, name: "DP-1", mode: Self.mode(2560, 1440), fractionalScale: 1.33)
        #expect(output.fractionalScale == 160.0 / 120)
        #expect(OutputState.quantizedScale(1.5) == 1.5)
        #expect(OutputState.quantizedScale(0.1) == 0.25)
        #expect(OutputState.quantizedScale(20) == 8)
        #expect(OutputState.quantizedScale(.nan) == 1)
    }

    @Test func aFractionalLogicalSizeRoundsUpForClients() {
        let output = OutputState(
            id: 1, name: "DP-1", mode: Self.mode(2560, 1440), fractionalScale: 1.5)
        #expect(output.logicalRect.width > 1706 && output.logicalRect.width < 1707)
        #expect(output.wholePointSize.width == 1707)
        #expect(output.wholePointSize.height == 960)
    }

    @Test func aNewOutputStartsAtAWholePoint() {
        let layout = DesktopLayout()
        let first = layout.addDisplay(
            OutputState(id: 10, name: "DP-1", mode: Self.mode(2560, 1440), fractionalScale: 1.5))
        let placement = layout.automaticPlacement()
        #expect(placement.x == 1707)
        #expect(placement.x >= first.logicalRect.maxX)
        #expect(placement.x - first.logicalRect.maxX < 1)
    }
}
