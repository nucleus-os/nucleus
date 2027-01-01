import Glibc
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowManager
import BitmeadowDiagnostics

@MainActor
extension InputDispatch {
    package var seatFocus: SeatFocus { server.seatFocus }
    package var windowDriver: RouterWindowDriver? { graph.windowDriver }

    package func pointerFocusID() -> UInt64 { seatFocus.pointerSurfaceID }
    package func keyboardFocusID() -> UInt64 { seatFocus.keyboardSurfaceID }

    /// The window keys are for: the one whose menu has the keyboard, else the
    /// one with focus.
    func keyWindowID() -> UInt64 {
        guard let menu = graph.seat.popupGrabKeyboardSurface else { return keyboardFocusID() }
        return UInt64(graph.compositor.rootSurface(of: menu).objectId)
    }

    func surface(_ id: UInt64) -> WlSurface? {
        graph.compositor.surface(id: UInt32(truncatingIfNeeded: id))
    }

    // MARK: - session-lock gate

    package func lockActive() -> Bool {
        model.sessionLockGate.isActive()
    }

    /// While locked, focus/events may only land on a lock surface (source 4); an
    /// unowned surface (0) fails closed.
    package func lockBlocks(_ surfaceID: UInt64) -> Bool {
        if !lockActive() { return false }
        if surfaceID == 0 { return true }
        let source =
            windowDriver?.windowSource(forSurfaceId: UInt32(truncatingIfNeeded: surfaceID)) ?? 0
        return source != 4
    }

    // MARK: - focus management

    package func setPointerFocusSurface(_ surfaceID: UInt64, sx: Double, sy: Double) {
        if lockBlocks(surfaceID) { return }
        let old = pointerFocusID()
        if old == surfaceID { return }
        server.policy?.cancelActiveGesture()
        seatFocus.setPointerFocus(surfaceID: surfaceID)
        if inputRouteDiagnosticsRemaining > 0 {
            inputRouteDiagnosticsRemaining -= 1
            let source =
                windowDriver?.windowSource(forSurfaceId: UInt32(truncatingIfNeeded: surfaceID)) ?? 0
            BitmeadowLogger(subsystem: "input-route").debug(
                "focus old=\(old) new=\(surfaceID) source=\(source) local=\(sx),\(sy)")
        }
        if old != 0 { seatDelivery.pointerLeave(surfaceID: old) }
        if surfaceID != 0 { seatDelivery.pointerEnter(surfaceID: surfaceID, x: sx, y: sy) }
    }

    package func clearPointerFocusSurface() {
        let old = pointerFocusID()
        if old == 0 { return }
        server.policy?.cancelActiveGesture()
        seatFocus.clearPointerFocus()
        model.pointerCursorSurface.clear()
        seatDelivery.pointerLeave(surfaceID: old)
    }

    package func setKeyboardFocusSurface(_ surfaceID: UInt64) {
        graph.seatDriver.setKeyboardFocus(
            toSurfaceId: UInt32(truncatingIfNeeded: surfaceID))
    }

}
