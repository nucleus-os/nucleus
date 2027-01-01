// One `ext_session_lock_surface_v1` — the lock role assigned to a wl_surface, one
// per output for the duration of the lock.
//
// The configure handshake is mandatory and stricter than layer-shell's: the
// client must acknowledge the configure it answers and attach a buffer of
// exactly the configured size. Committing a wrongly-sized buffer is a protocol
// error that kills the client — and a killed locker leaves the compositor
// holding a blank fail-closed session, so getting this wrong is not a cosmetic
// bug.

#if os(Linux)
package import WaylandClientDispatch

/// The lock surface for one output while the session is locked. It must present a buffer
/// of exactly the size the compositor configures.
@MainActor
@safe package final class BitmeadowDesktopSessionLockSurface {
    package let wlSurface: WaylandProxy<WlSurfaceClient>
    package let lockSurface: WaylandProxy<ExtSessionLockSurfaceV1Client>
    package let output: BitmeadowDesktopOutput
    /// The scale the lock screen renders at and the logical size its buffer
    /// shows at. A scale change delivers the last configure again.
    package let scale: BitmeadowDesktopSurfaceScale

    /// The size the compositor requires this surface to be. Authoritative: a
    /// lock surface does not get to pick its own size.
    package private(set) var configuredWidth: UInt32 = 0
    package private(set) var configuredHeight: UInt32 = 0
    package private(set) var hasConfigure = false

    /// Fired on each configure with the required size. The render backend sizes
    /// its swapchain to exactly this and presents.
    package var onConfigure: ((UInt32, UInt32) -> Void)?

    package init?(
        lock: WaylandProxy<ExtSessionLockV1Client>,
        client: BitmeadowDesktopConnection,
        output: BitmeadowDesktopOutput
    ) {
        guard let surface = try? client.createSurface() else {
            return nil
        }
        guard
            let lockSurface = try? lock.getLockSurface(
                surface: surface,
                output: output.proxy)
        else {
            return nil
        }
        wlSurface = surface
        self.lockSurface = lockSurface
        surface.requireConfigure(from: lockSurface)
        self.output = output
        do {
            scale = try BitmeadowDesktopSurfaceScale(
                client: client, surface: surface,
                integerScale: { [weak output] in output?.scale ?? 1 })
            try lockSurface.installListener(self)
        } catch {
            return nil
        }
        scale.onChange = { [weak self] _ in
            guard let self, hasConfigure else { return }
            onConfigure?(configuredWidth, configuredHeight)
        }
        // No commit here: unlike layer-shell, the compositor sends the first
        // configure unprompted, and committing a bufferless surface first is
        // not part of this protocol's handshake.
    }

    /// Destroy the lock role now. Releasing the lock surface does the same;
    /// the Wayland surface is destroyed with its last owner.
    package func destroy() {
        wlSurface.revokeSurface()
        scale.destroy()
        try? lockSurface.destroy()
    }
}

extension BitmeadowDesktopSessionLockSurface: ExtSessionLockSurfaceV1Events {
    package func configure(
        _ proxy: WaylandBorrowedProxy<ExtSessionLockSurfaceV1Client>, serial: UInt32, width: UInt32,
        height: UInt32
    ) {
        guard
            wlSurface.decide(
                lockSurface, serial: serial,
                acknowledge: { () throws(WaylandProxyError) in
                    try lockSurface.ackConfigure(serial: serial)
                })
        else { return }
        hasConfigure = true
        configuredWidth = width
        configuredHeight = height
        onConfigure?(width, height)
    }
}
#endif
