import RenderModel
import Testing

@testable import FramePlanning

// Presentation footprint — outward-rounded physical damage, shadow visual-outset
// inflation, clip trimming, the plan-rect projection, and the stable model-rect
// mapping. Hardware-independent.
@Suite struct PresentationFootprintTests {
    static func approxD(_ a: Double, _ b: Double, _ eps: Double = 1e-4) -> Bool {
        abs(a - b) <= eps
    }

    static func target() -> RenderTarget {
        RenderTarget(
            outputId: 1, logicalRect: LogicalRect(x: 0, y: 0, width: 100, height: 100),
            pixelSize: PixelSize(width: 200, height: 200), scale: 1, fractionalScale: 2,
            overlayUsableArea: UsableArea(x: 0, y: 0, w: 100, h: 100))
    }

    @Test func planRectProjection() {
        let pr = planRectFromLogicalRect(
            Self.target(), LogicalRect(x: 10, y: 20, width: 30, height: 40))
        #expect(pr == PlanRect(x: 20, y: 40, w: 60, h: 80), "plan-rect")
    }
}
