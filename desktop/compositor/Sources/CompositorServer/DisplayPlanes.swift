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
    /// An output with a cursor plane is asked at once to commit the plane
    /// alone when its pipeline is free. While that is busy nothing happens
    /// here: whoever hears that it came free asks again. An output without one
    /// composes a frame at its deadline.
    package func updateCursor(on display: Display) {
        let image = outputCursor(on: display.id)
        guard image != display.cursor else { return }
        guard let displayPlanes, displayPlanes.showsCursorOnPlane(image, outputID: display.id)
        else {
            display.requestRedraw(.cursor)
            return
        }
        guard display.clock.admitsCursorCommit(nowNs: display.now()) else { return }
        let commit = makeCursorCommitID()
        // Recorded first, so the backend may answer at any time after.
        display.cursorAsked(commit, for: image)
        displayPlanes.commitCursor(commit, showing: image, outputID: display.id)
    }
}

/// The planes of the output backend's displays, which show the cursor or a
/// client's buffer without composing a frame. The backend answers from what it
/// knows of each display, without waiting for the renderer or the display.
///
/// Pointer motion that changes only the cursor commits the plane straight
/// from the input event, as macOS's WindowServer moves the hardware cursor.
/// An output without a cursor plane draws the cursor into its frames, which
/// follow its repaint deadline.
@MainActor
package protocol DisplayPlanes: AnyObject {
    /// The primary-plane layouts of `outputID` the renderer also samples, so a
    /// buffer in one composites when direct scanout is blocked; nil when the
    /// output has no attached plane or they share none.
    func scanoutTranche(outputID: UInt64) -> RenderDmabufScanoutTranche?
    /// Whether `outputID` can be asked to show `image` by its hardware plane
    /// alone; nil hides the cursor.
    func showsCursorOnPlane(_ image: OutputCursor?, outputID: UInt64) -> Bool
    /// Ask `outputID` to commit its cursor plane alone, showing `image`. The
    /// desktop hears what became of `commit`, before or after this returns:
    /// that the output took it and then that it flipped, or that nothing shows
    /// it, and the next frame carries the cursor instead.
    func commitCursor(_ commit: CursorCommitID, showing image: OutputCursor?, outputID: UInt64)
}
