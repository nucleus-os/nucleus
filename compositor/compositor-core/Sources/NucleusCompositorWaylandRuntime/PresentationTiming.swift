// wp_fifo_manager_v1 and wp_commit_timing_manager_v1 on the router. Both add
// readiness constraints to a surface's content updates: a FIFO barrier holds
// the next update for a refresh after the one that set it, and a timestamp
// holds an update until a frame aims at or after it. The constraints are
// double-buffered surface state that wl_surface.commit captures into the
// update; the compositor's content scheduling releases queued updates.

import WaylandServer
import WaylandServerDispatch

@MainActor
final class WpFifoManager {}

extension WpFifoManager: WpFifoManagerV1Requests {
    func getFifo(
        _ request: WaylandRequest<WpFifoManagerV1Server>,
        id: WlNewId<WpFifoV1Server>,
        surface surfaceResource: WaylandBorrowedObject<WlSurfaceServer>
    ) {
        guard let surface = surfaceResource.owner(as: WlSurface.self) else { return }
        guard surface.claimAux(.fifo) else {
            request.postError(.alreadyExists, message: "wl_surface already has a fifo object")
            return
        }
        guard id.create(owner: { WpFifo(resource: $0, surface: surface) }) != nil else {
            surface.releaseAux(.fifo)
            return
        }
    }
}

/// One surface's `wp_fifo_v1`. Destroying it leaves the constraints already
/// requested on the surface in place.
@MainActor
final class WpFifo {
    private let resource: WaylandResourceHandle<WpFifoV1Server>
    private weak var surface: WlSurface?

    init(resource: WaylandResourceHandle<WpFifoV1Server>, surface: WlSurface) {
        self.resource = resource
        self.surface = surface
    }

    isolated deinit {
        surface?.releaseAux(.fifo)
    }
}

extension WpFifo: WpFifoV1Requests {
    func setBarrier(_ request: WaylandRequest<WpFifoV1Server>) {
        guard let surface else {
            request.postError(.surfaceDestroyed, message: "wl_surface was destroyed")
            return
        }
        surface.pendingConstraints.setsBarrier = true
    }

    func waitBarrier(_ request: WaylandRequest<WpFifoV1Server>) {
        guard let surface else {
            request.postError(.surfaceDestroyed, message: "wl_surface was destroyed")
            return
        }
        surface.pendingConstraints.waitsForBarrier = true
    }
}

@MainActor
final class WpCommitTimingManager {}

extension WpCommitTimingManager: WpCommitTimingManagerV1Requests {
    func getTimer(
        _ request: WaylandRequest<WpCommitTimingManagerV1Server>,
        id: WlNewId<WpCommitTimerV1Server>,
        surface surfaceResource: WaylandBorrowedObject<WlSurfaceServer>
    ) {
        guard let surface = surfaceResource.owner(as: WlSurface.self) else { return }
        guard surface.claimAux(.commitTimer) else {
            request.postError(
                .commitTimerExists, message: "wl_surface already has a commit timer")
            return
        }
        guard id.create(owner: { WpCommitTimer(resource: $0, surface: surface) }) != nil
        else {
            surface.releaseAux(.commitTimer)
            return
        }
    }
}

/// One surface's `wp_commit_timer_v1`. Destroying it leaves a timestamp
/// already set on the surface in place.
@MainActor
final class WpCommitTimer {
    private let resource: WaylandResourceHandle<WpCommitTimerV1Server>
    private weak var surface: WlSurface?

    init(resource: WaylandResourceHandle<WpCommitTimerV1Server>, surface: WlSurface) {
        self.resource = resource
        self.surface = surface
    }

    isolated deinit {
        surface?.releaseAux(.commitTimer)
    }
}

extension WpCommitTimer: WpCommitTimerV1Requests {
    func setTimestamp(
        _ request: WaylandRequest<WpCommitTimerV1Server>,
        tv_sec_hi: UInt32, tv_sec_lo: UInt32, tv_nsec: UInt32
    ) {
        guard let surface else {
            request.postError(.surfaceDestroyed, message: "wl_surface was destroyed")
            return
        }
        guard tv_nsec < 1_000_000_000 else {
            request.postError(.invalidTimestamp, message: "tv_nsec is not below one second")
            return
        }
        guard surface.pendingConstraints.timestampNs == nil else {
            request.postError(
                .timestampExists, message: "the pending update already has a timestamp")
            return
        }
        // A time past what nanoseconds hold is one that never comes.
        let seconds = UInt64(tv_sec_hi) << 32 | UInt64(tv_sec_lo)
        let (whole, overflowed) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
        let (timestamp, carried) = whole.addingReportingOverflow(UInt64(tv_nsec))
        surface.pendingConstraints.timestampNs = overflowed || carried ? .max : timestamp
    }
}
