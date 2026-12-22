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

    /// Authorize `display` to show the cursor as it is now. Its display moves
    /// a cursor plane by itself; an output without one, or whose frame holds
    /// the cursor, composes a frame at its deadline. A move of the cursor
    /// alone may ride a frame due within a refresh, where the display waits
    /// for one; a new image or hiding never waits.
    package func updateCursor(on display: Display) {
        let image = outputCursor(on: display.id)
        let previous = display.cursor
        display.cursor = image
        guard let displayPlanes else {
            if image != previous { display.requestRedraw(.cursor) }
            return
        }
        let moves = image != nil && image?.generation == previous?.generation
        let expectedFrameNs = moves ? display.clock.imminentFrameNs(nowNs: display.now()) : nil
        if displayPlanes.authorizeCursor(
            image, expectedFrameNs: expectedFrameNs, outputID: display.id)
        {
            display.requestRedraw(.cursor)
        }
    }
}

/// The planes of the output backend's displays, which show the cursor or a
/// client's buffer without composing a frame. The backend answers from what it
/// knows of each display, without waiting for the renderer or the display.
///
/// Pointer motion authorizes the cursor straight from the input event, and
/// each display moves its cursor plane by itself at the first vblank it can
/// make, as macOS's WindowServer moves the hardware cursor. An output without
/// a cursor plane draws the cursor into its frames, which follow its repaint
/// deadline.
@MainActor
package protocol DisplayPlanes: AnyObject {
    /// The primary-plane layouts of `outputID` the renderer also samples, so a
    /// buffer in one composites when direct scanout is blocked; nil when the
    /// output has no attached plane or they share none.
    func scanoutTranche(outputID: UInt64) -> RenderDmabufScanoutTranche?
    /// Authorize `outputID` to show `cursor` from now on, the newest the
    /// desktop allows there; nil hides it. The display shows it on its cursor
    /// plane at the first vblank it can make, in the commit of a frame ready
    /// by then or alone. `expectedFrameNs` is when a frame presents that the
    /// output composes or is about to, which a move can ride at variable
    /// refresh. Returns whether only a frame shows the cursor: the output has
    /// no plane that takes it, or its frame holds a cursor to replace.
    func authorizeCursor(
        _ cursor: OutputCursor?, expectedFrameNs: UInt64?, outputID: UInt64
    ) -> Bool
}
