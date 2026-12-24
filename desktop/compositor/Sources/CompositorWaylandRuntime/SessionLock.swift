// ext_session_lock_manager_v1 on the router. A privileged client locks the session
// (screen locker): the compositor blanks all outputs and routes input only to the
// client's per-output lock surfaces until it unlocks. The router owns the protocol
// mechanics — granting at most one lock, the lock-surface configure↔ack↔commit
// handshake, and the locked/finished signalling — while the actual security gate
// (blanking presentation, gating input, fail-closed on client death) lives in
// Swift `SessionLockGate` behind the SessionLockDelegate. `locked` is emitted
// only once the gate reports every output has presented a locked frame.

import RenderModel
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

/// The security-gate seam. begin arms the gate (false denies the lock → finished);
/// end disarms it on unlock; surfaceMapped
/// reports a mapped lock surface so the gate can focus/blank.
@MainActor
protocol SessionLockDelegate: AnyObject {
    func sessionLockBegin() -> Bool
    func sessionLockEnd()
    func sessionLockSurfaceMapped(_ surface: WlSurface, output: WlOutput?)
    /// The lock surface on `surfaceID` shows no longer: its output left or
    /// its role was destroyed.
    func sessionLockSurfaceUnmapped(surfaceID: UInt32)
}
@MainActor
@safe final class SessionLockManager {
    weak var delegate: (any SessionLockDelegate)?
    private let display: WaylandDisplay

    /// At most one lock is live at a time (the gate is single-owner). The reactor
    /// calls `currentLock?.emitLocked()` once every output presents a locked frame.
    private(set) weak var currentLock: ExtSessionLock?

    init(display: WaylandDisplay) {
        self.display = display
    }

    func nextSerial() -> UInt32 {
        display.nextSerial()
    }

    fileprivate func begin() -> Bool { delegate?.sessionLockBegin() ?? false }
    fileprivate func end() { delegate?.sessionLockEnd() }
    fileprivate func surfaceMapped(_ surface: WlSurface, output: WlOutput?) {
        delegate?.sessionLockSurfaceMapped(surface, output: output)
    }
    fileprivate func surfaceUnmapped(surfaceID: UInt32) {
        delegate?.sessionLockSurfaceUnmapped(surfaceID: surfaceID)
    }
    fileprivate func clearLock(_ lock: ExtSessionLock) {
        if currentLock === lock { currentLock = nil }
    }

}

extension SessionLockManager: ExtSessionLockManagerV1Requests {
    // lock(id): grant (await locked) or deny (finished immediately).
    func lock(
        _ request: WaylandRequest<ExtSessionLockManagerV1Server>,
        id: WlNewId<ExtSessionLockV1Server>
    ) {
        _ = id.create(
            owner: { handle in
                ExtSessionLock(resource: handle, manager: self)
            },
            installed: { lock in
                if self.currentLock != nil {
                    lock.markInert()
                    lock.resource.sendFinished()
                    return
                }
                // A confirmed headless session can acknowledge during begin.
                self.currentLock = lock
                if !self.begin() {
                    self.clearLock(lock)
                    lock.markInert()
                    lock.resource.sendFinished()
                }
            })
    }
}

/// ext_session_lock_v1 owner (Rule 9): one granted lock session.
@MainActor
@safe final class ExtSessionLock {
    private weak var manager: SessionLockManager?
    fileprivate let resource: WaylandResourceHandle<ExtSessionLockV1Server>
    private(set) var locked = false
    /// Set on the deny path (a second concurrent locker): the object is finished and
    /// every request except `destroy` is ignored.
    private(set) var inert = false
    /// Set once the client unlocked: the lock's surfaces show no longer.
    private(set) var ended = false
    private var lockedOutputs: Set<ObjectIdentifier> = []

    init(
        resource: WaylandResourceHandle<ExtSessionLockV1Server>,
        manager: SessionLockManager
    ) {
        self.resource = resource
        self.manager = manager
    }
    fileprivate func markInert() { inert = true }

    /// The reactor calls this once every output has presented a locked frame.
    func emitLocked() {
        guard !locked else { return }
        locked = true
        resource.sendLocked()
    }

    isolated deinit { manager?.clearLock(self) }
}

extension ExtSessionLock: ExtSessionLockV1Requests {
    // unlock_and_destroy: only valid after `locked`. This is the actual session unlock —
    // manager.end() disarms the lock gate; without this override the default auto-destroy would
    // leave the session locked forever. (clearLock also runs in deinit; it is idempotent.)
    func unlockAndDestroy(_ request: WaylandRequest<ExtSessionLockV1Server>) {
        guard locked else {
            request.postError(.invalidUnlock, message: "unlock before locked")  // invalid_unlock
            return
        }
        ended = true
        manager?.end()
        manager?.clearLock(self)
        request.destroy()
    }

    // destroy: only valid before `locked` (the deny path); destroying a live lock is a protocol error.
    func destroy(_ request: WaylandRequest<ExtSessionLockV1Server>) {
        guard !locked else {
            request.postError(.invalidDestroy, message: "destroy after locked")  // invalid_destroy
            return
        }
        manager?.clearLock(self)
        request.destroy()
    }

    // get_lock_surface(id, surface, output)
    func getLockSurface(
        _ request: WaylandRequest<ExtSessionLockV1Server>,
        id: WlNewId<ExtSessionLockSurfaceV1Server>,
        surface surfaceRes: WaylandBorrowedObject<WlSurfaceServer>,
        output outputRes: WaylandBorrowedObject<WlOutputServer>
    ) {
        guard let manager,
            let surface = surfaceRes.owner(as: WlSurface.self)
        else { return }
        // An inert (finished) lock ignores every request except destroy — a denied
        // second locker must not be able to create lock surfaces.
        guard !inert else { return }
        let output = outputRes.output
        guard surface.canTakeRole(.sessionLock) else {
            request.postError(.role, message: "surface already has a role")  // role
            return
        }
        guard !surface.hasBufferAttachedOrCommitted else {
            // already_constructed
            request.postError(.alreadyConstructed, message: "surface already has a buffer")
            return
        }
        if let output {
            let key = ObjectIdentifier(output)
            guard !lockedOutputs.contains(key) else {
                // duplicate_output
                request.postError(.duplicateOutput, message: "output already has a lock surface")
                return
            }
        }
        _ = id.create(
            owner: { handle in
                ExtSessionLockSurface(
                    resource: handle,
                    lock: self,
                    manager: manager,
                    surface: surface,
                    output: output)
            },
            installed: { lockSurface in
                if let output {
                    self.lockedOutputs.insert(ObjectIdentifier(output))
                }
                surface.takeRole(.sessionLock, lockSurface)
                lockSurface.sendConfigure()
            })
    }
}

/// ext_session_lock_surface_v1 owner (Rule 9): the per-output lock surface and its
/// configure↔ack↔commit handshake (WlSurfaceRole).
@MainActor
@safe final class ExtSessionLockSurface: WlSurfaceRole {
    private weak var lock: ExtSessionLock?
    private weak var manager: SessionLockManager?
    private weak var surface: WlSurface?
    private weak var output: WlOutput?
    var outputID: UInt64 { output?.outputId ?? 0 }
    private let resource: WaylandResourceHandle<ExtSessionLockSurfaceV1Server>
    private var lastConfigureSerial: UInt32 = 0
    private var ackedSerial: UInt32?
    /// The most recently configured surface-local (logical) size — the buffer a client
    /// commits must match it (scaled by buffer_scale), else dimensions_mismatch.
    private var configuredWidth: UInt32 = 0
    private var configuredHeight: UInt32 = 0

    init(
        resource:
            WaylandResourceHandle<ExtSessionLockSurfaceV1Server>,
        lock: ExtSessionLock,
        manager: SessionLockManager,
        surface: WlSurface,
        output: WlOutput?
    ) {
        self.resource = resource
        self.lock = lock
        self.manager = manager
        self.surface = surface
        self.output = output
        surfaceObjectID = surface.objectId
    }

    /// The role's destruction takes what the surface showed with it, even
    /// when the client keeps the underlying wl_surface.
    isolated deinit {
        if mapped { manager?.surfaceUnmapped(surfaceID: surfaceObjectID) }
    }

    private let surfaceObjectID: UInt32
    /// Whether the surface shows on its output.
    private var mapped = false
    /// Whether the output this surface locked has left. The surface then shows
    /// nowhere and its requests do nothing; the object stays the client's to
    /// destroy, which a locker does once it learns its output is gone.
    private var outputGone = false

    /// Where the surface shows: its output's logical rect, or nil once the
    /// output has left or the lock has ended.
    var outputRect: WlRect? {
        guard !outputGone, let lock, !lock.ended else { return nil }
        return output?.logicalRect
    }

    /// A lock surface cannot be retargeted to a different wl_output: it goes
    /// inert when that output is withdrawn. The security gate remains
    /// fail-closed and the locker may create a surface for a new output.
    func outputRemoved() {
        output = nil
        outputGone = true
        if mapped {
            mapped = false
            manager?.surfaceUnmapped(surfaceID: surfaceObjectID)
        }
    }

    /// Configure the lock surface to its output's size (surface-local).
    fileprivate func sendConfigure() {
        guard let manager, !outputGone else { return }
        let rect = output?.logicalRect ?? WlRect(x: 0, y: 0, width: 1, height: 1)
        let serial = manager.nextSerial()
        lastConfigureSerial = serial
        ackedSerial = nil
        configuredWidth = UInt32(max(0, rect.width))
        configuredHeight = UInt32(max(0, rect.height))
        resource.sendConfigure(
            serial: serial,
            width: configuredWidth,
            height: configuredHeight)
    }

    func validateSurfaceCommit(
        _ surface: WlSurface,
        context: SurfaceRoleCommitContext
    ) -> Bool {
        // What a locker commits before it learns its output left is not an error.
        guard !outputGone else { return true }
        guard ackedSerial != nil else {
            resource.postError(
                .commitBeforeFirstAck,
                message: "commit before first ack_configure")
            return false
        }
        guard context.willHaveBuffer else {
            resource.postError(
                .nullBuffer,
                message: "commit with null buffer")
            return false
        }
        if configuredWidth > 0, configuredHeight > 0 {
            let scale = UInt32(max(1, context.bufferScale))
            guard
                context.bufferPixelSize.width
                    == configuredWidth * scale,
                context.bufferPixelSize.height
                    == configuredHeight * scale
            else {
                resource.postError(
                    .dimensionsMismatch,
                    message: "buffer size does not match configure")
                return false
            }
        }
        return true
    }

    func roleSurfaceCommit(_ surface: WlSurface, isInitial: Bool, state: SurfaceRoleState) {
        guard !outputGone else { return }
        mapped = true
        manager?.surfaceMapped(surface, output: output)
    }

    func outputChanged() {
        sendConfigure()
    }

    func roleSurfaceDestroyed(_ surface: WlSurface) { self.surface = nil }
}

extension ExtSessionLockSurface: ExtSessionLockSurfaceV1Requests {
    func destroy(_ request: WaylandRequest<ExtSessionLockSurfaceV1Server>) {
        surface?.releaseRole(self)
        request.destroy()
    }

    // ack_configure(serial)
    func ackConfigure(_ request: WaylandRequest<ExtSessionLockSurfaceV1Server>, serial: UInt32) {
        guard !outputGone else { return }
        guard serial == lastConfigureSerial else {
            // invalid_serial
            request.postError(.invalidSerial, message: "invalid configure serial")
            return
        }
        ackedSerial = serial
    }
}
