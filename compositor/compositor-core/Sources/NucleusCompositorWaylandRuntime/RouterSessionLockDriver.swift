// The ext-session-lock security-gate driver: bridges the protocol object to the
// Swift compositor gate (`SessionLockGate`).
//
// The gate itself — the `active` flag, the per-output "has a locked frame been
// presented" tracking that times the `locked` event, and the presentation/input
// block predicates the renderer and input dispatch read — is compositor-core
// security state, not protocol state, and a bug there is a lock-screen bypass.
// The driver arms and disarms it as the protocol object reports lock/unlock, and
// sequences the scene feeder, keyboard focus, and pointer focus around it; the
// protocol object owns whether a lock is granted (it rejects a second concurrent
// lock before calling begin).
//
// Generated request dispatch enters the main actor before the protocol object calls
// this typed policy seam.

import WaylandServerC

@MainActor
final class RouterSessionLockDriver {
    private let gate: SessionLockGate
    private let feeder: SceneFeeder
    private let seatDriver: RouterSeatDriver
    private let sessionLock: SessionLockManager
    /// Input routing, attached once input is configured.
    weak var input: InputDispatch?

    init(
        gate: SessionLockGate, feeder: SceneFeeder, seatDriver: RouterSeatDriver,
        sessionLock: SessionLockManager
    ) {
        self.gate = gate
        self.feeder = feeder
        self.seatDriver = seatDriver
        self.sessionLock = sessionLock
    }

    /// `outputID` presented: once every output shows a locked frame, the lock
    /// client learns the session is locked.
    func noteOutputPresented(outputID: UInt64) {
        if gate.noteOutputPresented(outputID: outputID) {
            sessionLock.currentLock?.emitLocked()
        }
    }
}

extension RouterSessionLockDriver: SessionLockDelegate {
    /// `lock`: arm the gate. The protocol object has already rejected a second
    /// concurrent lock (currentLock != nil), so arming always succeeds here; the
    /// gate is idempotent (re-arm is the lock-client recovery path).
    func sessionLockBegin() -> Bool {
        // Retained pre-lock client pixels are forbidden once the security gate
        // activates, even though render-time context filtering would hide them.
        feeder.sessionLocked()
        gate.begin()
        seatDriver.sessionLocked()
        input?.clearPointerFocus()
        return true
    }

    /// `unlock_and_destroy` (or a pre-`locked` `destroy`): disarm the gate.
    func sessionLockEnd() {
        guard gate.end() else { return }
        seatDriver.sessionUnlocked()
    }

    /// A lock surface mapped. The router owns the protocol surface and crosses
    /// only its wire id; the gate resolves lock ownership through the window
    /// model, and the first lock surface takes keyboard focus.
    func sessionLockSurfaceMapped(_ surface: WlSurface, output _: WlOutput?) {
        let surfaceID = UInt64(surface.objectId)
        guard gate.admitsMappedLockSurface(surfaceID: surfaceID) else { return }
        if seatDriver.focusedSurfaceId == 0 {
            seatDriver.setKeyboardFocus(toSurfaceId: UInt32(truncatingIfNeeded: surfaceID))
        }
        gate.requestFrameOnEveryOutput()
    }
}
