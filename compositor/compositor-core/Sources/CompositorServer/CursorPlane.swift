package import NucleusRendering

extension NucleusCompositorServer {
    /// Project the hot spot once, in output pixels. Either edge can
    /// intersect a display even when the pointer is on its neighbor.
    package func outputCursor(on outputID: UInt64) -> OutputCursor? {
        guard let display = layout.display(id: outputID),
            let width = Int32(exactly: cursor.width), let height = Int32(exactly: cursor.height),
            width > 0, height > 0,
            Int(width) * Int(height) <= cursor.pixels.count / 4
        else { return nil }
        let rect = display.logicalRect
        let scale = display.fractionalScale
        let x = ((events.cursorX - rect.x) * scale).rounded() - Double(cursor.hotSpotX)
        let y = ((events.cursorY - rect.y) * scale).rounded() - Double(cursor.hotSpotY)
        guard x < Double(display.pixelSize.width), y < Double(display.pixelSize.height),
            x > -Double(width), y > -Double(height), let left = Int32(exactly: x),
            let top = Int32(exactly: y)
        else { return nil }
        return OutputCursor(
            pixels: cursor.pixels, width: width, height: height,
            x: left, y: top, generation: cursor.generation)
    }
}

/// Where the pointer moves without composing a frame: the output backend's
/// hardware cursor planes.
///
/// Pointer motion that changes only the cursor commits the plane straight
/// from the input event, as macOS's WindowServer moves the hardware cursor.
/// An output without a cursor plane draws the cursor into its frames, which
/// follow its repaint deadline.
@MainActor
package protocol CursorPlane: AnyObject {
    /// Publish one output's authorized image. Return whether its visible
    /// pixels changed, including disappearance after a shape change.
    @discardableResult
    func updateCursor(outputID: UInt64, image: OutputCursor?) -> Bool
    /// Whether `outputID` shows the cursor on a hardware plane.
    func showsCursorOnPlane(outputID: UInt64) -> Bool
    /// Commit `outputID`'s cursor plane alone with the cursor at `x`, `y` in
    /// global logical coordinates. Returns false when the output cannot take
    /// the commit, and its next frame carries the cursor instead.
    func commitCursor(outputID: UInt64, x: Double, y: Double) -> Bool
}
