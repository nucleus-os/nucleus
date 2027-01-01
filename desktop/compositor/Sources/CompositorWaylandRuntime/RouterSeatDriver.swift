// The one owner of keyboard focus. Every focus change — a window mapping, a
// click, an activation, a minimize, the session lock — goes through
// `setKeyboardFocus(toSurfaceId:)`, which keeps the authoritative
// `BitmeadowCompositorServer.seatFocus` (the only stored focus), the window model's focused
// window, the wire `wl_keyboard` leave/enter pair, and the xdg `activated` state
// in step. Policy, the foreign-toplevel projection, and the
// keyboard-shortcuts-inhibit gate all read that one focus.
//
// Focus is tracked by surface wire id because the authoritative model and input wire
// use that ID. Pointer focus is driven separately by the input feed.

internal import CompositorServer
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
    /// The layer surface that holds the keyboard for itself while it is
    /// mapped (0 = none): a launcher, a prompt.
    private var keyboardLayerSurface: UInt32 = 0
    /// The surface that takes focus when that layer surface leaves: what held
    /// it before, or what was given it since.
    private var focusBeneathLayer: UInt32 = 0

    private var server: BitmeadowCompositorServer { model.server }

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
            kinds: [.pointerButton, .touchDown, .penTip])
    }

    /// Whether the user's input backs a menu's grab. The press that opened it
    /// can be over: an application opens a menu when the button comes up. A
    /// menu of the menu that holds the seat needs no input of its own.
    func authorizePopupGrab(
        _ popup: XdgPopup, serial: UInt32, seat candidate: WlSeat, clientID: WaylandClientID
    ) -> Bool {
        guard candidate === seat, !model.sessionLockGate.isActive() else { return false }
        if let holder = seat.popupGrab, holder === popup.parent?.popup { return true }
        return seat.authorize(
            serial: serial, clientKey: clientID,
            kinds: [.pointerButton, .touchDown, .penTip, .keyboardKey], held: false,
            consume: false)
    }

    /// Move keyboard focus to the surface with `newId` (0 clears it). While the
    /// session is locked only a lock surface may take focus. While a layer
    /// surface holds the keyboard for itself, a lock surface takes focus from
    /// it and any other surface waits beneath it for it to leave. Sends
    /// wl_keyboard.leave then .enter, records the focus in
    /// `BitmeadowCompositorServer.seatFocus`, focuses the owning window in the model, and
    /// reconfigures the toplevels whose `activated` state changed.
    func setKeyboardFocus(toSurfaceId newId: UInt32) {
        if newId != 0, model.sessionLockGate.blocksSurface(surfaceID: UInt64(newId)) { return }
        if keyboardLayerSurface != 0, newId != keyboardLayerSurface,
            !model.sessionLockGate.admitsMappedLockSurface(surfaceID: UInt64(newId))
        {
            focusBeneathLayer = newId
            return
        }
        moveKeyboardFocus(toSurfaceId: newId)
    }

    /// Give the keyboard as the mapped layer surfaces ask for it. The one
    /// that asks for it exclusively on the top or overlay layer takes focus
    /// and holds it while it is mapped; when none asks any longer, focus
    /// returns to the surface beneath, or to the frontmost window that can
    /// take it. A layer surface that asks for no keyboard gives up a focus it
    /// held.
    func layerSurfacesChanged() {
        let policy = model.windowManager.layerShellPolicy
        let holder = UInt32(
            truncatingIfNeeded: policy.exclusiveKeyboardSurface(
                holding: keyboardLayerSurface == 0 ? nil : UInt64(keyboardLayerSurface)) ?? 0)
        let previous = keyboardLayerSurface
        if holder != previous {
            if previous == 0 { focusBeneathLayer = focusedSurfaceId }
            keyboardLayerSurface = holder
            if holder != 0 {
                setKeyboardFocus(toSurfaceId: holder)
                return
            }
            let beneath = focusBeneathLayer
            focusBeneathLayer = 0
            if focusBeforeLock == previous { focusBeforeLock = beneath }
            if focusedSurfaceId == previous || focusedSurfaceId == 0 {
                setKeyboardFocus(toSurfaceId: canTakeFocus(beneath) ? beneath : nextFocus())
            }
            return
        }
        let focused = focusedSurfaceId
        if focused != 0, focused != holder,
            let window = server.windows.window(bySurfaceObjectId: focused),
            window.source == .layerShell, !window.wantsKeyboardFocus
        {
            setKeyboardFocus(toSurfaceId: nextFocus())
        }
    }

    private func canTakeFocus(_ surfaceId: UInt32) -> Bool {
        guard surfaceId != 0, let window = server.windows.window(bySurfaceObjectId: surfaceId)
        else { return false }
        return window.eligibleForInput() && window.wantsKeyboardFocus
    }

    private func nextFocus() -> UInt32 { windowDriver?.nextFocusSurface() ?? 0 }

    private func moveKeyboardFocus(toSurfaceId newId: UInt32) {
        let oldId = focusedSurfaceId
        if oldId == newId { return }
        // Menus close when focus moves to a window that is not theirs.
        if let menu = seat.popupGrab?.xdgSurface?.surface,
            compositor.rootSurface(of: menu).objectId != newId
        {
            seat.cancelPopupGrabs()
        }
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

    /// The surface with `surfaceId` shows no longer. If it held the keyboard, the
    /// frontmost window that can take it does, as the next window becomes key
    /// when one closes on macOS. Its own window must have left the screen.
    func surfaceUnmapped(surfaceId: UInt32) {
        guard surfaceId != 0, focusedSurfaceId == surfaceId else { return }
        seat.textInputSeat?.focusedSurfaceDestroyed(
            surfaceID: surfaceId)
        server.seatFocus.clearKeyboardFocus()
        // What was beneath a layer surface that held the keyboard for itself
        // gets it back, in `layerSurfacesChanged`.
        guard surfaceId != keyboardLayerSurface else { return }
        let next = nextFocus()
        if next != 0 { setKeyboardFocus(toSurfaceId: next) }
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

    /// A lock surface shows no longer: if it held the keyboard, another
    /// lock surface that still shows takes it.
    func lockSurfaceUnmapped(surfaceId: UInt32) {
        guard surfaceId != 0, focusedSurfaceId == surfaceId else { return }
        let next = server.windows.windows.first {
            $0.source == .lock && $0.mapped && $0.surfaceObjectId != 0
                && $0.surfaceObjectId != surfaceId
        }
        moveKeyboardFocus(toSurfaceId: next?.surfaceObjectId ?? 0)
    }

    /// The session locked: remember the focus to restore and clear it.
    func sessionLocked() {
        seat.cancelPopupGrabs()
        resetPointerImage()
        focusBeforeLock = focusedSurfaceId
        moveKeyboardFocus(toSurfaceId: 0)
    }

    /// The session unlocked: return focus to the window that held it before the
    /// lock, if that window can still take it.
    func sessionUnlocked() {
        resetPointerImage()
        let restore = focusBeforeLock
        focusBeforeLock = 0
        let focused = focusedSurfaceId
        if focused != 0, server.windows.window(bySurfaceObjectId: focused)?.source == .lock {
            moveKeyboardFocus(toSurfaceId: 0)
        }
        guard focusedSurfaceId == 0 else { return }
        if keyboardLayerSurface != 0 {
            setKeyboardFocus(toSurfaceId: keyboardLayerSurface)
        } else if canTakeFocus(restore) {
            setKeyboardFocus(toSurfaceId: restore)
        }
    }

    /// Revoke the old client's image and any outstanding DMA-BUF read
    /// before either path can show a cursor from the previous session. The
    /// displays hear it now: each may commit the cursor it was authorized to
    /// show before it takes the next frame.
    private func resetPointerImage() {
        model.pointerCursorSurface.clear()
        server.cursor.hide()
        server.policy?.cursorApplyDefault()
        server.updateCursor()
        model.pointerCursorSurface.shown = .named("default")
    }
}
