/// Where the pointer moves without composing a frame: the output backend's
/// hardware cursor planes.
///
/// Pointer motion that changes only the cursor commits the plane straight
/// from the input event, as macOS's WindowServer moves the hardware cursor.
/// An output without a cursor plane draws the cursor into its frames, which
/// follow its repaint deadline.
@MainActor
package protocol CursorPlane: AnyObject {
    /// Whether `outputID` shows the cursor on a hardware plane.
    func showsCursorOnPlane(outputID: UInt64) -> Bool
    /// Commit `outputID`'s cursor plane alone with the cursor at `x`, `y` in
    /// global logical coordinates. Returns false when the output cannot take
    /// the commit, and its next frame carries the cursor instead.
    func commitCursor(outputID: UInt64, x: Double, y: Double) -> Bool
}
