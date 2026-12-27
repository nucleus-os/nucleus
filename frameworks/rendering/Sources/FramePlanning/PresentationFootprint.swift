/// Composition-plan rect (`composition_plan.Rect`): f32 target-physical space.
package import RenderModel

internal import struct NucleusGeometry.Rect

package struct PlanRect: Equatable, Sendable {
    package var x: Float = 0
    package var y: Float = 0
    package var w: Float = 0
    package var h: Float = 0

    package init(x: Float = 0, y: Float = 0, w: Float = 0, h: Float = 0) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    package init(_ pixels: RegionRect) {
        self.init(
            x: Float(pixels.x), y: Float(pixels.y), w: Float(pixels.width),
            h: Float(pixels.height))
    }
}

/// Project a logical rect into a composition-plan rect. Mirrors
/// `planRectFromLogicalRect`.
func planRectFromLogicalRect(_ target: RenderTarget, _ rect: LogicalRect) -> PlanRect {
    PlanRect(
        x: Float(logicalToTargetPhysicalX(target, rect.x)),
        y: Float(logicalToTargetPhysicalY(target, rect.y)),
        w: Float(rect.width * target.fractionalScale),
        h: Float(rect.height * target.fractionalScale))
}
