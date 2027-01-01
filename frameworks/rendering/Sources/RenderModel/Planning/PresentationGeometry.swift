// The shared output/target geometry value types the presentation pipeline reads
// and the FramePlan carries: `DisplayID`, `PhysicalRect`,
// `LogicalRect`, `PixelSize` — no protocol or backend dependency. Nothing
// throughout the live presentation path.

package import BitmeadowPresentation
package import BitmeadowWindowing

/// Stable per-output identity. Mirrors `Display.DisplayID` (`u64`).
package typealias DisplayID = UInt64

package typealias PhysicalRect = OutputPixelRect
package typealias LogicalRect = GlobalLogicalRect
package typealias PixelSize = OutputPixelSize

/// Output-local usable area (signed origin + signed extent). Mirrors
/// `Display.UsableArea`.
package struct UsableArea: Equatable, Sendable {
    package var x: Int32 = 0
    package var y: Int32 = 0
    package var w: Int32 = 0
    package var h: Int32 = 0
}
