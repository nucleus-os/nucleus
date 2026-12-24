import CompositorXwayland
// Only the managed Xwayland client sees this global. Its first serial
// commit pairs one live surface with an X11 window. The ticket belongs
// to that XWM instance even if the process restarts.

import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

@MainActor
@safe final class XwaylandShellManager {
    /// The running Xwayland integration, attached once it is brought up.
    weak var xwaylandHost: XwaylandHost?
}

extension XwaylandShellManager: XwaylandShellV1Requests {
    // get_xwayland_surface(id, surface): attach the xwayland_surface role.
    // The manager is its own resource owner (owner: me on bind).
    func getXwaylandSurface(
        _ request: WaylandRequest<XwaylandShellV1Server>,
        id: WlNewId<XwaylandSurfaceV1Server>,
        surface: WaylandBorrowedObject<WlSurfaceServer>
    ) {
        guard let surface = surface.owner(as: WlSurface.self) else { return }
        guard surface.canTakeRole(.xwayland) else {
            request.postError(.role, message: "surface already has a role")
            return
        }
        _ = id.create(
            owner: { handle in
                XwaylandSurfaceRole(
                    resource: handle, surface: surface, manager: self)
            },
            installed: { role in
                surface.takeRole(.xwayland, role)
            })
    }
}

/// xwayland_surface_v1 owner (Rule 9): the per-window association role. Records the
/// pairing serial (double-buffered) and reports it to the XWM on the first
/// post-serial commit.
@MainActor
@safe final class XwaylandSurfaceRole: WlSurfaceRole {
    private let manager: XwaylandShellManager
    private weak var surface: WlSurface?
    private let resource: WaylandResourceHandle<XwaylandSurfaceV1Server>
    /// Serial set since the last commit, latched into `serial` on commit.
    private var pendingSerial: UInt64?
    /// True once a serial has committed; a second set_serial commit is the
    /// `already_associated` protocol error.
    private var serialCommitted = false

    init(
        resource: WaylandResourceHandle<XwaylandSurfaceV1Server>,
        surface: WlSurface,
        manager: XwaylandShellManager
    ) {
        self.resource = resource
        self.surface = surface
        self.manager = manager
    }
    func captureCommitState(_ surface: WlSurface) -> SurfaceRoleState {
        defer { pendingSerial = nil }
        return .xwaylandSurface(serial: pendingSerial)
    }

    func roleSurfaceCommit(
        _ surface: WlSurface, isInitial: Bool, state: SurfaceRoleState
    ) {
        guard case .xwaylandSurface(let committedSerial) = state, let pending = committedSerial
        else { return }
        if serialCommitted {
            resource.postError(
                .alreadyAssociated,
                message: "wl_surface already associated")
            return
        }
        serialCommitted = true
        let ticket = SurfaceTicket(serial: pending, objectID: surface.objectId)
        guard let owner = manager.xwaylandHost?.xwm else { return }
        surface.xwaylandAssociation = XwaylandAssociation(owner: owner, ticket: ticket)
        owner.register(ticket)
    }

    func roleSurfaceDestroyed(_ surface: WlSurface) {
        self.surface = nil
    }
}

extension XwaylandSurfaceRole: XwaylandSurfaceV1Requests {
    func destroy(_ request: WaylandRequest<XwaylandSurfaceV1Server>) {
        surface?.releaseRole(self)
        request.destroy()
    }

    // set_serial(serial_lo, serial_hi): double-buffered, latched on commit.
    func setSerial(
        _ request: WaylandRequest<XwaylandSurfaceV1Server>, serial_lo lo: UInt32,
        serial_hi hi: UInt32
    ) {
        let serial = (UInt64(hi) << 32) | UInt64(lo)
        guard serial != 0 else {
            request.postError(.invalidSerial, message: "serial was not valid")
            return
        }
        pendingSerial = serial
    }
}

/// Destroying xwayland_surface_v1 leaves an existing association intact.
/// Only the lifetime of the underlying wl_surface bounds the ticket.
@MainActor
final class XwaylandAssociation {
    private weak var owner: XwaylandXWM?
    let ticket: SurfaceTicket

    init(owner: XwaylandXWM, ticket: SurfaceTicket) {
        self.owner = owner
        self.ticket = ticket
    }

    func withdraw() { owner?.withdraw(ticket) }
}
