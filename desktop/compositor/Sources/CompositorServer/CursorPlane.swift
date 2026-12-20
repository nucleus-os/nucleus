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

    /// Show the cursor as it is now on every output where it looks different:
    /// moved, replaced, or gone.
    package func updateCursor() {
        for display in layout.displays { updateCursor(on: display) }
    }

    /// Show the cursor as it is now on `display` if it looks different there.
    /// An output with a cursor plane commits the plane alone at once when its
    /// pipeline is free. While that is busy nothing happens here: whoever
    /// hears that it came free asks again. An output without one composes a
    /// frame at its deadline.
    package func updateCursor(on display: Display) {
        let image = outputCursor(on: display.id)
        guard image != display.cursor else { return }
        guard let cursorPlane, cursorPlane.showsCursorOnPlane(image, outputID: display.id) else {
            display.requestRedraw(.cursor)
            return
        }
        guard display.clock.admitsCursorCommit(nowNs: display.now()) else { return }
        guard cursorPlane.commitCursor(image, outputID: display.id) else {
            display.requestRedraw(.cursor)
            return
        }
        display.cursor = image
        display.clock.cursorCommitted()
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
    /// Whether `outputID` can show `image` by its hardware plane alone; nil
    /// hides the cursor.
    func showsCursorOnPlane(_ image: OutputCursor?, outputID: UInt64) -> Bool
    /// Commit `outputID`'s cursor plane alone, showing `image`. Returns false
    /// when the output cannot take the commit, and its next frame carries the
    /// cursor instead.
    func commitCursor(_ image: OutputCursor?, outputID: UInt64) -> Bool
}
