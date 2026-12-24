// Resolve the focused surface and client at delivery. No event retains
// a protocol resource across a disconnect. Positions arrive in points and
// leave in the client's own units.

import CompositorServerTypes
import WaylandServer

@MainActor
final class SeatDelivery {
    private let compositor: WlCompositor
    private let seat: WlSeat
    private let constraints: PointerConstraintsManager

    init(compositor: WlCompositor, seat: WlSeat, constraints: PointerConstraintsManager) {
        self.compositor = compositor
        self.seat = seat
        self.constraints = constraints
    }

    private func surface(_ id: UInt64) -> WlSurface? {
        compositor.surface(id: UInt32(truncatingIfNeeded: id))
    }

    private func clientKey(_ surface: WlSurface) -> WaylandClientID? {
        surface.protocolResource?.clientID
    }

    private func pointerDeliverySurface(_ id: UInt64) -> WlSurface? {
        guard let target = surface(id) else { return nil }
        return seat.popupGrabDeliverySurface(fallback: target)
    }

    // MARK: - pointer

    func pointerEnter(surfaceID: UInt64, x: Double, y: Double) {
        guard let s = pointerDeliverySurface(surfaceID) else { return }
        let scale = s.clientScale
        _ = seat.pointerEnter(s, surfaceX: x * scale, surfaceY: y * scale)
    }

    func pointerLeave(surfaceID: UInt64) {
        guard let s = pointerDeliverySurface(surfaceID) else { return }
        seat.pointerLeave(s)
    }

    func pointerGesture(_ event: NormalizedGestureEvent) {
        seat.pointerGestures?.handle(event)
    }

    /// One pointer-motion sample to the focused surface: the seat emits
    /// relative_motion (always) and absolute motion (unless a locked constraint
    /// suppresses it). `x`/`y` are surface-local absolute; the d* deltas are the
    /// raw/accelerated motion the relative-pointer protocol reports.
    func pointerMotionRaw(
        surfaceID: UInt64, timeMsec: UInt32, surfaceX: Double, surfaceY: Double,
        dx: Double, dy: Double, dxUnaccel: Double, dyUnaccel: Double
    ) {
        guard let s = pointerDeliverySurface(surfaceID), let key = clientKey(s) else {
            return
        }
        let scale = s.clientScale
        seat.pointerMotionRaw(
            s, clientKey: key, timeMsec: timeMsec, surfaceX: surfaceX * scale,
            surfaceY: surfaceY * scale, dx: dx * scale, dy: dy * scale, dxUnaccel: dxUnaccel,
            dyUnaccel: dyUnaccel)
    }

    /// Returns the button event serial (0 if undelivered), for interactive-grab serials.
    func pointerButton(surfaceID: UInt64, timeMsec: UInt32, button: UInt32, state: UInt32) -> UInt32
    {
        guard let original = surface(surfaceID) else { return 0 }
        if state != 0, seat.dismissPopupGrabIfOutside(original) { return 0 }
        let s = seat.popupGrabDeliverySurface(fallback: original)
        guard let key = clientKey(s) else { return 0 }
        return seat.pointerButton(
            clientKey: key, surface: s, timeMsec: timeMsec,
            button: button, state: state)
    }

    func pointerAxis(
        surfaceID: UInt64, timeMsec: UInt32, axis: UInt32, delta: Double, value120: Int32,
        source: UInt32
    ) {
        guard let s = pointerDeliverySurface(surfaceID), let key = clientKey(s) else {
            return
        }
        seat.pointerAxis(
            clientKey: key, timeMsec: timeMsec, axis: axis, delta: delta,
            value120: value120, source: source)
    }

    func pointerFrame(surfaceID: UInt64) {
        guard let s = pointerDeliverySurface(surfaceID), let key = clientKey(s) else {
            return
        }
        seat.pointerFrame(clientKey: key)
    }

    /// The active pointer-constraint kind on `surfaceID` (0 none, 1 locked, 2 confined).
    func pointerConstraintKind(surfaceID: UInt64) -> UInt32 {
        guard let s = surface(surfaceID) else { return 0 }
        switch constraints.activeConstraintKind(for: s) {
        case .locked: return 1
        case .confined: return 2
        case nil: return 0
        }
    }

    // MARK: - keyboard

    func keyboardEnter(surfaceID: UInt64) {
        guard let s = surface(surfaceID) else { return }
        seat.keyboardEnter(s)
    }

    func keyboardLeave(surfaceID: UInt64) {
        guard let s = surface(surfaceID) else { return }
        seat.keyboardLeave(s)
    }

    func keyboardKey(surfaceID: UInt64, timeMsec: UInt32, keycode: UInt32, keyState: UInt32) {
        guard let s = surface(surfaceID), let key = clientKey(s) else { return }
        if keycode == 1, keyState != 0 {
            seat.cancelPopupGrabs()
            return
        }
        seat.keyboardKey(clientKey: key, timeMsec: timeMsec, keycode: keycode, keyState: keyState)
    }

    func keyboardModifiers(
        surfaceID: UInt64, depressed: UInt32, latched: UInt32, locked: UInt32, group: UInt32
    ) {
        guard let s = surface(surfaceID), let key = clientKey(s) else { return }
        seat.keyboardModifiers(
            clientKey: key, depressed: depressed, latched: latched,
            locked: locked, group: group)
    }

    /// Whether `surfaceID` currently owns an active keyboard-shortcuts inhibitor.
    func isInhibited(surfaceID: UInt64) -> Bool {
        guard let s = surface(surfaceID), let key = clientKey(s) else { return false }
        return seat.isInhibited(clientKey: key, surfaceId: UInt32(truncatingIfNeeded: surfaceID))
    }

    // MARK: - touch

    func touchDown(
        surfaceID: UInt64, timeMsec: UInt32, id: Int32, x: Double, y: Double
    ) {
        guard let original = surface(surfaceID) else { return }
        if seat.dismissPopupGrabIfOutside(original) { return }
        let s = seat.popupGrabDeliverySurface(fallback: original)
        let scale = s.clientScale
        _ = seat.touchDown(
            s, timeMsec: timeMsec, id: id, surfaceX: x * scale, surfaceY: y * scale)
    }

    func touchUp(surfaceID: UInt64, timeMsec: UInt32, id: Int32) {
        guard let s = surface(surfaceID), let key = clientKey(s) else { return }
        seat.touchUp(clientKey: key, timeMsec: timeMsec, id: id)
    }

    func touchMotion(
        surfaceID: UInt64, timeMsec: UInt32, id: Int32, x: Double, y: Double
    ) {
        guard let s = surface(surfaceID), let key = clientKey(s) else { return }
        let scale = s.clientScale
        seat.touchMotion(
            clientKey: key, timeMsec: timeMsec, id: id, x: x * scale, y: y * scale)
    }

    func touchFrame(surfaceID: UInt64) {
        guard let s = surface(surfaceID), let key = clientKey(s) else { return }
        seat.touchFrame(clientKey: key)
    }

    func touchCancel(surfaceID: UInt64) {
        guard let s = surface(surfaceID), let key = clientKey(s) else { return }
        seat.touchCancel(clientKey: key)
    }
}
