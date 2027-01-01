import BitmeadowGraphics
import CompositorServer
import WaylandServer
import WaylandServerDispatch

/// One field's double-buffered mutation. `set(nil)` is an explicit clear.
enum SurfacePendingField<T> {
    case unchanged
    case set(T?)
}

/// One immutable capture of every core and adjacent state mutation accepted by
/// `wl_surface.commit`. It can be applied immediately or cached as one unit by a
/// synchronized subsurface.
struct SurfaceTransaction {
    var charges: [WaylandCharge] = []
    let commitID: UInt64
    let bufferAttached: Bool
    let buffer: WaylandResourceReference<WlBufferServer>?
    let bufferUse: SurfaceBufferUse?
    let offsetX: Int32
    let offsetY: Int32
    let bufferScale: Int32
    let bufferTransform: BufferTransform
    let opaque: SurfacePendingField<RegionSnapshot>
    let input: SurfacePendingField<RegionSnapshot>
    let surfaceDamage: [WlRect]
    let bufferDamage: [WlRect]
    var frameCallbacks: [WaylandResourceReference<WlCallbackServer>]
    var presentationFeedbacks: [WaylandResourceReference<WpPresentationFeedbackServer>]
    let isInitial: Bool
    let auxViewportSource: WlFRect?
    let auxViewportSourceSet: Bool
    let auxViewportDestination: WlSize?
    let auxViewportDestinationSet: Bool
    let auxAlphaMultiplier: UInt32
    let auxAlphaMultiplierSet: Bool
    let auxColor: SurfaceColor?
    let auxColorSet: Bool
    let auxRepresentation: SurfaceRepresentation
    let auxRepresentationSet: Bool
    let syncAcquire: ClientSyncPoint?
    let syncRelease: ClientSyncPoint?
    /// Whether the attached buffer may be shown yet; nil when it may.
    let readiness: BufferReadiness?
    let effects: [() -> Void]
    /// The role's double-buffered state committed with this update.
    let roleState: SurfaceRoleState
    /// The subsurface stacking and child positions this update sets.
    let topology: SubsurfaceTopologyUpdate
    /// Synchronized children's cached updates, which apply with this one.
    let descendants: [SurfaceDescendantUpdate]
    /// When this update may apply, under `wp_fifo_v1` and
    /// `wp_commit_timer_v1`.
    let constraints: ContentUpdateConstraints

    /// Fold a later synchronized-subsurface commit into the state already
    /// cached for its parent. Wayland cached state accumulates until the parent
    /// commit; a state-only child commit must not erase an earlier buffer,
    /// region, viewport, alpha value, callback, or synchronization point.
    func mergingCachedState(
        from previous: SurfaceTransaction
    ) -> SurfaceTransaction {
        // The earlier damage named places on a surface that showed its buffer
        // another way.
        let remaps =
            previous.bufferScale != bufferScale || previous.bufferTransform != bufferTransform
            || (auxViewportSourceSet && auxViewportSource != previous.auxViewportSource)
            || (auxViewportDestinationSet
                && auxViewportDestination != previous.auxViewportDestination)
        return SurfaceTransaction(
            charges: previous.charges + charges,
            commitID: commitID,
            bufferAttached:
                bufferAttached || previous.bufferAttached,
            buffer: bufferAttached ? buffer : previous.buffer,
            bufferUse:
                bufferAttached
                ? bufferUse
                : previous.bufferUse,
            offsetX:
                bufferAttached ? offsetX : previous.offsetX,
            offsetY:
                bufferAttached ? offsetY : previous.offsetY,
            bufferScale: bufferScale,
            bufferTransform: bufferTransform,
            opaque:
                opaque.isUnchanged ? previous.opaque : opaque,
            input:
                input.isUnchanged ? previous.input : input,
            surfaceDamage:
                remaps
                ? [SurfaceDamage.whole]
                : SurfaceDamage.merging(previous.surfaceDamage, surfaceDamage),
            bufferDamage:
                SurfaceDamage.merging(previous.bufferDamage, bufferDamage),
            frameCallbacks:
                previous.frameCallbacks + frameCallbacks,
            presentationFeedbacks:
                bufferAttached
                ? presentationFeedbacks
                : previous.presentationFeedbacks
                    + presentationFeedbacks,
            isInitial: previous.isInitial || isInitial,
            auxViewportSource:
                auxViewportSourceSet
                ? auxViewportSource
                : previous.auxViewportSource,
            auxViewportSourceSet:
                auxViewportSourceSet
                || previous.auxViewportSourceSet,
            auxViewportDestination:
                auxViewportDestinationSet
                ? auxViewportDestination
                : previous.auxViewportDestination,
            auxViewportDestinationSet:
                auxViewportDestinationSet
                || previous.auxViewportDestinationSet,
            auxAlphaMultiplier:
                auxAlphaMultiplierSet
                ? auxAlphaMultiplier
                : previous.auxAlphaMultiplier,
            auxAlphaMultiplierSet:
                auxAlphaMultiplierSet
                || previous.auxAlphaMultiplierSet,
            auxColor:
                auxColorSet
                ? auxColor
                : previous.auxColor,
            auxColorSet:
                auxColorSet
                || previous.auxColorSet,
            auxRepresentation:
                auxRepresentationSet
                ? auxRepresentation
                : previous.auxRepresentation,
            auxRepresentationSet:
                auxRepresentationSet
                || previous.auxRepresentationSet,
            syncAcquire:
                bufferAttached
                ? syncAcquire
                : previous.syncAcquire,
            syncRelease:
                bufferAttached
                ? syncRelease
                : previous.syncRelease,
            readiness: bufferAttached ? readiness : previous.readiness,
            effects: previous.effects + effects,
            roleState: previous.roleState.merging(roleState),
            topology: previous.topology.merging(topology),
            descendants: previous.descendants + descendants,
            // A synchronized subsurface's update applies with its parent's,
            // so only a barrier it sets survives: the protocols ignore its
            // wait and its timestamp.
            constraints: ContentUpdateConstraints(
                setsBarrier: previous.constraints.setsBarrier || constraints.setsBarrier))
    }

    /// Every update this one carries, itself first, then its synchronized
    /// descendants' depth first.
    var subtree: [SurfaceTransaction] {
        [self] + descendants.flatMap(\.update.subtree)
    }

    /// Whether every buffer the update and its synchronized descendants
    /// attach may be shown. Asking observes each acquire fence that has
    /// signaled, which stops its descriptor waking the loop, so only content
    /// servicing and latching ask: they apply the update or leave it for a
    /// latch the loop arms. Every part is asked even after one is found
    /// waiting, so no signaled descriptor is left to wake the loop again.
    @MainActor var buffersAreReady: Bool {
        let stored = bufferUse?.read?.isReady != false
        let acquired = readiness?.isReady != false
        var descendantsReady = true
        for descendant in descendants where !descendant.update.buffersAreReady {
            descendantsReady = false
        }
        guard stored else {
            WaylandDiagnostics.bufferWait(.storage)
            return false
        }
        guard acquired else {
            WaylandDiagnostics.bufferWait(.acquire)
            return false
        }
        guard descendantsReady else { return false }
        WaylandDiagnostics.bufferWait(.ready)
        return true
    }

    /// Whether a buffer of the update or its synchronized descendants is
    /// still being read or has an acquire fence nothing has seen signaled.
    /// Asking observes nothing, so the loop may ask while it decides how to
    /// sleep.
    @MainActor var awaitsBuffers: Bool {
        bufferUse?.read?.isReady == false || readiness?.pendingDescriptor != nil
            || descendants.contains { $0.update.awaitsBuffers }
    }

    @MainActor var hasFailedRead: Bool {
        bufferUse?.read?.failed == true || descendants.contains { $0.update.hasFailedRead }
    }
}

/// A synchronized child's cached update, carried by its parent's update.
struct SurfaceDescendantUpdate {
    let surface: WeakReference<WlSurface>
    let update: SurfaceTransaction
}

/// The readiness constraints of one content update.
struct ContentUpdateConstraints: Equatable {
    /// `wp_fifo_v1.set_barrier`: applying the update sets the surface's
    /// barrier.
    var setsBarrier = false
    /// `wp_fifo_v1.wait_barrier`: the update is not ready while the surface's
    /// barrier is set.
    var waitsForBarrier = false
    /// `wp_commit_timer_v1.set_timestamp`: the presentation, on
    /// `CLOCK_MONOTONIC`, the update must not show before.
    var timestampNs: UInt64?

    var constrainsTiming: Bool { waitsForBarrier || timestampNs != nil }
}

extension SurfacePendingField {
    fileprivate var isUnchanged: Bool {
        if case .unchanged = self { return true }
        return false
    }
}
