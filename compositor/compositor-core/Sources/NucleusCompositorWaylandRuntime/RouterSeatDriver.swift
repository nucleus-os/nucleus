// The one owner of keyboard focus. Every focus change — a window mapping, a
// click, an activation, a minimize, the session lock — goes through
// `setKeyboardFocus(toSurfaceId:)`, which keeps the authoritative
// `NucleusCompositorServer.seatFocus` (the only stored focus), the window model's focused
// window, the wire `wl_keyboard` leave/enter pair, and the xdg `activated` state
// in step. Policy, the foreign-toplevel projection, and the
// keyboard-shortcuts-inhibit gate all read that one focus.
//
// Focus is tracked by surface wire id because the authoritative model and input wire
// use that ID. Pointer focus is driven separately by the input feed.

internal import NucleusCompositorServer
import WaylandServer

@MainActor
final class RouterSeatDriver {
    private let model: RouterModel
    private let seat: WlSeat
    /// The window driver, built on this one; it publishes keyboard focus.
    weak var windowDriver: RouterWindowDriver?
    private let compositor: WlCompositor
    /// The surface that held focus when the session locked, restored on unlock.
    private var focusBeforeLock: UInt32 = 0

    private var server: NucleusCompositorServer { model.server }

    init(
        seat: WlSeat,
        compositor: WlCompositor,
        model: RouterModel
    ) {
        self.model = model
        self.seat = seat
        self.compositor = compositor
    }

    /// The surface holding keyboard focus (0 = none).
    var focusedSurfaceId: UInt32 {
        UInt32(truncatingIfNeeded: server.seatFocus.keyboardSurfaceID)
    }

    func authorizeUserIntent(
        serial: UInt32,
        seat candidate: WlSeat,
        clientID: WaylandClientID,
        surfaceID: UInt32
    ) -> Bool {
        guard candidate === seat else { return false }
        return seat.authorize(
            serial: serial,
            clientKey: clientID,
            surfaceID: surfaceID,
            kinds: [.pointerButton, .touchDown])
    }

    func beginPopupGrab(_ popup: XdgPopup) {
        seat.beginPopupGrab(popup)
    }

    /// Move keyboard focus to the surface with `newId` (0 clears it). While the
    /// session is locked only a lock surface may take focus. Sends
    /// wl_keyboard.leave then .enter, records the focus in
    /// `NucleusCompositorServer.seatFocus`, focuses the owning window in the model, and
    /// reconfigures the toplevels whose `activated` state changed.
    func setKeyboardFocus(toSurfaceId newId: UInt32) {
        if newId != 0, model.sessionLockGate.blocksSurface(surfaceID: UInt64(newId)) { return }
        let oldId = focusedSurfaceId
        if oldId == newId { return }
        if oldId != 0, let previous = compositor.surface(id: oldId) {
            seat.keyboardLeave(previous)
        }
        if newId != 0, let surface = compositor.surface(id: newId) {
            server.seatFocus.setKeyboardFocus(surfaceID: UInt64(newId))
            seat.keyboardEnter(surface)
        } else {
            server.seatFocus.clearKeyboardFocus()
        }
        windowDriver?.publishKeyboardFocus(
            oldSurfaceId: oldId, newSurfaceId: focusedSurfaceId)
    }

    /// Clear keyboard focus if the window `windowID` holds it.
    func clearKeyboardFocus(ifWindow windowID: UInt64) {
        let focused = focusedSurfaceId
        guard focused != 0,
            server.windows.window(bySurfaceObjectId: focused)?.id == windowID
        else { return }
        setKeyboardFocus(toSurfaceId: 0)
    }

    /// Drop keyboard focus if the surface with `surfaceId` holds it (its window is
    /// unmapping/destroying). No leave is sent — the client is tearing down — only
    /// the model focus is cleared so a stale surface id never lingers as the focus.
    func surfaceUnmapped(surfaceId: UInt32) {
        guard surfaceId != 0, focusedSurfaceId == surfaceId else { return }
        seat.textInputSeat?.focusedSurfaceDestroyed(
            surfaceID: surfaceId)
        server.seatFocus.clearKeyboardFocus()
    }

    /// The session left its VT. The key window stays key, but its surface's
    /// keyboards leave it: no key reaches them until the session returns.
    func sessionDeactivated() {
        guard let surface = compositor.surface(id: focusedSurfaceId) else { return }
        seat.keyboardLeave(surface)
    }

    /// The session has its VT again: the key window's surface is entered
    /// with a fresh serial and the keys held now. On the seat's first
    /// activation a window that mapped before it is entered again the same way.
    func sessionActivated() {
        guard let surface = compositor.surface(id: focusedSurfaceId) else { return }
        seat.reenterKeyboardFocus(surface)
    }

    /// The session locked: remember the focus to restore and clear it.
    func sessionLocked() {
        focusBeforeLock = focusedSurfaceId
        setKeyboardFocus(toSurfaceId: 0)
    }

    /// The session unlocked: return focus to the window that held it before the
    /// lock, if that window can still take it.
    func sessionUnlocked() {
        let restore = focusBeforeLock
        focusBeforeLock = 0
        let focused = focusedSurfaceId
        if focused != 0, server.windows.window(bySurfaceObjectId: focused)?.source == .lock {
            setKeyboardFocus(toSurfaceId: 0)
        }
        guard restore != 0, focusedSurfaceId == 0,
            let window = server.windows.window(bySurfaceObjectId: restore),
            window.eligibleForInput(), window.wantsKeyboardFocus
        else { return }
        setKeyboardFocus(toSurfaceId: restore)
    }
}
