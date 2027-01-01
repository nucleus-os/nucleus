import BitmeadowGraphics

/// Permanent role identity shared by every protocol capable of assigning a
/// `wl_surface` role.
enum SurfaceRoleIdentity: Equatable {
    case subsurface
    case xdgToplevel
    case xdgPopup
    case layerShell
    case sessionLock
    case cursor
    case dragIcon
    case inputPopup
    case xwayland
}

/// Role-specific validation and applied-transaction hooks. The surface retains
/// only the typed identity; the wire resource remains the role object's owner.
///
/// A role's double-buffered state belongs to the content update its commit
/// makes, not to whatever update applies next: `captureCommitState` takes it
/// when the client commits, and validation and application read it from the
/// update, so an update waiting in the surface's queue applies with the role
/// state committed beside its buffer.
@MainActor
protocol WlSurfaceRole: AnyObject {
    /// Takes the role's pending state into the content update a commit makes.
    func captureCommitState(_ surface: WlSurface) -> SurfaceRoleState
    func validateSurfaceCommit(
        _ surface: WlSurface,
        context: SurfaceRoleCommitContext
    ) -> Bool
    func roleSurfaceCommit(
        _ surface: WlSurface, isInitial: Bool, state: SurfaceRoleState)
    func roleSurfaceDestroyed(_ surface: WlSurface)
}

extension WlSurfaceRole {
    func captureCommitState(_ surface: WlSurface) -> SurfaceRoleState { .none }

    func validateSurfaceCommit(
        _ surface: WlSurface,
        context: SurfaceRoleCommitContext
    ) -> Bool { true }
}

/// The role state one content update carries.
enum SurfaceRoleState {
    case none
    case xdgSurface(XdgSurfaceCommitState)
    case layerSurface(LayerSurfaceCommitState)
    /// The Xwayland pairing serial set since the previous commit.
    case xwaylandSurface(serial: UInt64?)

    /// Folds a later synchronized commit's role state over this one.
    func merging(_ later: SurfaceRoleState) -> SurfaceRoleState {
        switch (self, later) {
        case (_, .none): self
        case (.xwaylandSurface(let earlier), .xwaylandSurface(let serial)):
            .xwaylandSurface(serial: serial ?? earlier)
        default: later
        }
    }
}

struct SurfaceRoleCommitContext {
    let bufferAttached: Bool
    let willHaveBuffer: Bool
    let bufferPixelSize: BufferPixelSize
    let bufferScale: Int32
    let roleState: SurfaceRoleState
}
