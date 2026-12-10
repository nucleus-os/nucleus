// wl_compositor on the router. Mints wl_surface and wl_region objects and owns
// the three shared request vtables (compositor/surface/region) plus the scene
// delegate every surface reports commits to.
//
// The compositor holds weak references to live surfaces only (Rule 9: each
// wl_surface is owned solely by its resource's user_data), used to drive the
// presentation tick across every surface.

internal import NucleusCompositorServer
import NucleusCompositorServerTypes
internal import NucleusCompositorWindowManager
import WaylandServer
import WaylandProtocolTypes
import WaylandServerC
import WaylandServerDispatch

struct PresentedSurfaceCommit: Sendable, Equatable {
    let surfaceID: WlSurfaceID
    let commitID: UInt64
}

struct SubmittedOutputFrame: Sendable, Equatable {
    let outputID: UInt64
    let outputGeneration: UInt64
    let submissionID: UInt64
    let sampledCommits: [PresentedSurfaceCommit]
    /// Every surface the frame showed on its output. The frame took their
    /// pending frame callbacks when it was composed, and its presentation
    /// completes them.
    let shownSurfaceIDs: Set<WlSurfaceID>
    /// The frame scanned a client buffer out directly, without composition.
    let zeroCopy: Bool
}

extension WlCompositor: WlCompositorRequests {
    func createSurface(
        _ request: WaylandRequest<WlCompositorServer>,
        id: WlNewId<WlSurfaceServer>
    ) {
        _ = makeSurface(id: id)
    }
    func createRegion(
        _ request: WaylandRequest<WlCompositorServer>,
        id: WlNewId<WlRegionServer>
    ) {
        _ = makeRegion(id: id)
    }
}

@MainActor
private final class WeakSurface {
    weak var surface: WlSurface?
    /// The surface's wire object id captured at registration, so the id→surface
    /// index can be cleaned up in `removeSurface` even after the resource (and thus
    /// `surface.objectId`) is gone.
    let objectId: UInt32
    /// Current renderer content identity. Mirrored here so a dead weak reference
    /// can still be removed from the presentation-sampling index.
    var renderIOSurfaceID: UInt32
    init(_ surface: WlSurface) {
        self.surface = surface
        self.objectId = surface.objectId
        self.renderIOSurfaceID = surface.renderIosurfaceId
    }
}

@MainActor
final class WlCompositor {
    let model: RouterModel
    /// The scene feeder, which knows the surfaces each output shows. Nil in
    /// protocol-only fixtures, which publish no scene.
    let feeder: SceneFeeder?
    private struct SubmittedFrameKey: Hashable {
        let outputID: UInt64
        let outputGeneration: UInt64
        let submissionID: UInt64
    }

    /// Scene/render seam; surfaces report commits and destruction here.
    weak var sceneDelegate: (any SurfaceSceneDelegate)?
    /// Buffer-scale hint sent to each surface on creation (v6+). The per-output
    /// resolution is `updateEnteredOutputs`, which recomputes preferred scale from
    /// the outputs a surface currently overlaps; this is the pre-membership default.
    var preferredBufferScale: Int32 = 1

    private var surfaces: [WeakSurface] = []
    /// `objectId -> WeakSurface` index for O(1) `surface(id:)` — the hot per-input /
    /// per-commit / per-hit-test-candidate lookup. Maintained in
    /// register/removeSurface.
    private var surfacesByObjectId: [UInt32: WeakSurface] = [:]
    private var nextSyntheticSurfaceID: UInt32 = .max
    /// Stable renderer content identity → surface. Frame submission reports these
    /// identities, so exact commit sampling must not scan every live surface once
    /// for every visible scene node.
    private var surfacesByRenderIOSurfaceID: [UInt32: WeakSurface] = [:]
    private var submittedFrames: [SubmittedFrameKey: SubmittedOutputFrame] = [:]
    /// Surfaces holding queued content updates or a set `wp_fifo_v1`
    /// barrier.
    var timedSurfaces: [WeakReference<WlSurface>] = []
    private struct DeferredBufferRelease {
        let buffer: WaylandResourceReference<WlBufferServer>
        let callback: WaylandResourceReference<WlCallbackServer>?
    }
    private var deferredBufferReleases: [UInt32: [DeferredBufferRelease]] = [:]

    init(model: RouterModel, feeder: SceneFeeder? = nil) {
        self.model = model
        self.feeder = feeder
    }

    func deferBufferRelease(
        iosurfaceID: UInt32,
        buffer: WaylandResourceReference<WlBufferServer>,
        callback: WaylandResourceReference<WlCallbackServer>?
    ) {
        guard iosurfaceID != 0 else {
            buffer.handle.sendRelease()
            if let callback {
                callback.handle.sendDone(callback_data: 0)
                callback.destroy()
            }
            return
        }
        deferredBufferReleases[iosurfaceID, default: []].append(
            DeferredBufferRelease(
                buffer: buffer,
                callback: callback))
    }

    /// The renderer retired one imported generation under this stable IOSurface id.
    /// Release entries FIFO because imports and GPU retirement preserve queue order.
    func retireBuffer(iosurfaceID: UInt32) {
        guard var releases = deferredBufferReleases[iosurfaceID], !releases.isEmpty else { return }
        let release = releases.removeFirst()
        if releases.isEmpty {
            deferredBufferReleases[iosurfaceID] = nil
        } else {
            deferredBufferReleases[iosurfaceID] = releases
        }
        release.buffer.handle.sendRelease()
        if let callback = release.callback {
            callback.handle.sendDone(callback_data: 0)
            callback.destroy()
        }
    }

    /// Live wl_output advertisements, retained for the compositor's lifetime (the
    /// router also retains them as global bind data). A surface maps an overlapping
    /// DisplayID to a bound wl_output resource for `wl_surface.enter`/`leave`.
    private(set) var outputs: [WlOutput] = []
    private var preparedOutputRemovals: Set<UInt64> = []

    func addOutput(_ output: WlOutput) { outputs.append(output) }

    /// Emit every output-bound teardown while the output and its bound resources
    /// are still resolvable. The composition root then migrates windows/focus
    /// using the old and fallback geometries before withdrawing the global.
    @discardableResult
    func prepareOutputRemoval(id: UInt64) -> Bool {
        guard output(id: id) != nil else { return false }
        guard preparedOutputRemovals.insert(id).inserted else {
            return true
        }
        discardSubmittedFrames(outputID: id)
        var sawDead = false
        for box in surfaces {
            guard let surface = box.surface else {
                sawDead = true
                continue
            }
            surface.removeEnteredOutput(id)
            if let layer = surface.role as? ZwlrLayerSurface,
                layer.outputID == id
            {
                layer.outputRemoved()
            }
            if let lock = surface.role as? ExtSessionLockSurface,
                lock.outputID == id
            {
                lock.outputRemoved()
            }
        }
        if sawDead { compactDeadSurfaces() }
        return true
    }

    /// Withdraw an output after its surface relationships and shell ownership
    /// have been prepared and window policy has migrated dependent state.
    func finishOutputRemoval(id: UInt64) -> WlOutput? {
        guard let index = outputs.firstIndex(where: { $0.outputId == id }) else {
            return nil
        }
        if !preparedOutputRemovals.contains(id) {
            _ = prepareOutputRemoval(id: id)
        }
        preparedOutputRemovals.remove(id)
        let output = outputs.remove(at: index)
        output.removeGlobal()
        return output
    }

    func removeOutput(id: UInt64) -> WlOutput? {
        guard prepareOutputRemoval(id: id) else { return nil }
        return finishOutputRemoval(id: id)
    }

    /// Reconfigure every role whose geometry is pinned to a changed output, and
    /// re-advise the preferred scale of every surface on it. This runs
    /// immediately after WlOutput applies the new state, so role configures,
    /// shell geometry, and scale advice observe the same output state.
    func outputStateChanged(id: UInt64) {
        guard let output = output(id: id) else { return }
        var sawDead = false
        for box in surfaces {
            guard let surface = box.surface else {
                sawDead = true
                continue
            }
            if surface.overlapsOutput(id) {
                surface.refreshPreferredScale()
            }
            if let layer = surface.role as? ZwlrLayerSurface,
                layer.outputID == id
            {
                layer.outputChanged(rect: output.logicalRect)
            }
            if let lock = surface.role as? ExtSessionLockSurface,
                lock.outputID == id
            {
                lock.outputChanged()
            }
        }
        if sawDead { compactDeadSurfaces() }
    }

    /// Freeze the exact applied commits sampled by an accepted KMS submission.
    /// Page-flip completion consumes this immutable record and never scans mutable
    /// live-surface targeting state.
    ///
    /// `shownRootSurfaceIDs` are the window surfaces the frame showed on the
    /// output; their subsurfaces and popups are shown with them.
    func submitFrame(
        outputID: UInt64,
        outputGeneration: UInt64,
        submissionID: UInt64,
        sampledIOSurfaceIDs: [UInt64],
        shownRootSurfaceIDs: Set<UInt32>,
        zeroCopy: Bool = false
    ) {
        var sampled: [PresentedSurfaceCommit] = []
        sampled.reserveCapacity(sampledIOSurfaceIDs.count)
        for iosurfaceID in Set(sampledIOSurfaceIDs) where iosurfaceID != 0 {
            guard let renderID = UInt32(exactly: iosurfaceID),
                let surface = surface(renderIOSurfaceID: renderID),
                let commitID = surface.noteSampled(submissionID: submissionID)
            else { continue }
            sampled.append(
                PresentedSurfaceCommit(
                    surfaceID: surface.id, commitID: commitID))
        }
        sampled.sort {
            if $0.surfaceID != $1.surfaceID {
                return $0.surfaceID < $1.surfaceID
            }
            return $0.commitID < $1.commitID
        }
        let key = SubmittedFrameKey(
            outputID: outputID,
            outputGeneration: outputGeneration,
            submissionID: submissionID)
        let shown = shownSurfaceIDs(rootSurfaceIDs: shownRootSurfaceIDs)
        for surfaceID in shown {
            surface(id: surfaceID.rawValue)?.takeFrameCallbacks(submissionID: submissionID)
        }
        submittedFrames[key] = SubmittedOutputFrame(
            outputID: outputID,
            outputGeneration: outputGeneration,
            submissionID: submissionID,
            sampledCommits: sampled,
            shownSurfaceIDs: shown,
            zeroCopy: zeroCopy)
    }

    /// The surfaces shown with these window roots: each root and every
    /// subsurface and popup that leads to it.
    private func shownSurfaceIDs(rootSurfaceIDs: Set<UInt32>) -> Set<WlSurfaceID> {
        guard !rootSurfaceIDs.isEmpty else { return [] }
        var shown: Set<WlSurfaceID> = []
        var sawDead = false
        for box in surfaces {
            guard let surface = box.surface else {
                sawDead = true
                continue
            }
            if rootSurfaceIDs.contains(rootSurface(of: surface).objectId) {
                shown.insert(surface.id)
            }
        }
        if sawDead { compactDeadSurfaces() }
        return shown
    }

    /// The window surface `surface` belongs to: the surface its subsurface
    /// and popup parents lead to, or `surface` itself.
    func rootSurface(of surface: WlSurface) -> WlSurface {
        var current = surface
        var visited: Set<WlSurfaceID> = [current.id]
        while true {
            let parent: WlSurface?
            if let subsurfaceParent = current.subsurfaceTopology.parent {
                parent = subsurfaceParent
            } else if let xdg = current.role as? XdgSurface,
                let popupParent = xdg.popup?.parent?.surface
            {
                parent = popupParent
            } else {
                parent = nil
            }
            guard let parent, visited.insert(parent.id).inserted else { return current }
            current = parent
        }
    }

    /// A commit added frame callbacks to `surface`: every output its window
    /// is on presents next, so the callbacks complete without waiting on an
    /// unrelated redraw.
    func requestFrames(showing surface: WlSurface) {
        for outputID in rootSurface(of: surface).enteredOutputIDs {
            RenderBridge.requestFrame(server: model.server, outputId: outputID)
        }
    }

    func presentSubmittedFrame(
        outputID: UInt64,
        outputGeneration: UInt64,
        submissionID: UInt64,
        timestampNs: UInt64,
        refreshNs: UInt32,
        sequence: UInt64,
        flags: UInt32
    ) {
        let key = SubmittedFrameKey(
            outputID: outputID,
            outputGeneration: outputGeneration,
            submissionID: submissionID)
        guard let frame = submittedFrames.removeValue(forKey: key) else {
            return
        }
        let tvSec = timestampNs / 1_000_000_000
        let output = output(id: outputID)
        let timeMs = UInt32(truncatingIfNeeded: timestampNs / 1_000_000)
        for surfaceID in frame.shownSurfaceIDs {
            surface(id: surfaceID.rawValue)?.completeFrameCallbacks(
                submissionID: submissionID, timeMs: timeMs)
        }
        for sampled in frame.sampledCommits {
            surface(id: sampled.surfaceID.rawValue)?.completePresentation(
                commitID: sampled.commitID,
                submissionID: submissionID,
                output: output,
                timeMs: timeMs,
                tvSecHi: UInt32(truncatingIfNeeded: tvSec >> 32),
                tvSecLo: UInt32(truncatingIfNeeded: tvSec),
                tvNsec: UInt32(timestampNs % 1_000_000_000),
                refreshNs: refreshNs,
                seqHi: UInt32(truncatingIfNeeded: sequence >> 32),
                seqLo: UInt32(truncatingIfNeeded: sequence),
                flags: frame.zeroCopy
                    ? flags | WpPresentationFeedbackKind.zeroCopy.rawValue : flags)
        }
    }

    func discardSubmittedFrames(
        outputID: UInt64? = nil,
        outputGeneration: UInt64? = nil,
        submissionID: UInt64? = nil
    ) {
        let keys = submittedFrames.keys.filter {
            (outputID == nil || $0.outputID == outputID)
                && (outputGeneration == nil
                    || $0.outputGeneration == outputGeneration)
                && (submissionID == nil || $0.submissionID == submissionID)
        }
        for key in keys {
            guard let frame = submittedFrames.removeValue(forKey: key) else {
                continue
            }
            for sampled in frame.sampledCommits {
                surface(id: sampled.surfaceID.rawValue)?.discardPresentation(
                    commitID: sampled.commitID,
                    submissionID: frame.submissionID)
            }
            for surfaceID in frame.shownSurfaceIDs {
                surface(id: surfaceID.rawValue)?.returnFrameCallbacks(
                    submissionID: frame.submissionID)
            }
        }
    }

    /// The advertised output with this DisplayID, if any.
    func output(id: UInt64) -> WlOutput? {
        for output in outputs where output.outputId == id { return output }
        return nil
    }

    // MARK: surface registry (weak; for the presentation tick)

    func registerSurface(_ surface: WlSurface) {
        let box = WeakSurface(surface)
        surfaces.append(box)
        surfacesByObjectId[box.objectId] = box
        if box.renderIOSurfaceID != 0 {
            surfacesByRenderIOSurfaceID[box.renderIOSurfaceID] = box
        }
    }

    func allocateSurfaceIdentity(preferred wireObjectID: UInt32) -> UInt32 {
        if wireObjectID != 0,
            surfacesByObjectId[wireObjectID]?.surface == nil
        {
            return wireObjectID
        }
        while nextSyntheticSurfaceID == 0
            || surfacesByObjectId[nextSyntheticSurfaceID]?.surface != nil
        {
            nextSyntheticSurfaceID &-= 1
            precondition(
                nextSyntheticSurfaceID != 0,
                "compositor surface identity exhausted")
        }
        let result = nextSyntheticSurfaceID
        nextSyntheticSurfaceID &-= 1
        return result
    }

    var liveSurfaceIDs: Set<UInt32> {
        Set(surfaces.compactMap { $0.surface?.objectId })
    }

    func removeSurface(_ surface: WlSurface) {
        for box in surfaces where box.surface == nil || box.surface === surface {
            // Identity-checked so a reused object id (a new surface already indexed
            // under this id) is never clobbered by the departing one's cleanup.
            if surfacesByObjectId[box.objectId] === box { surfacesByObjectId[box.objectId] = nil }
            if box.renderIOSurfaceID != 0,
                surfacesByRenderIOSurfaceID[box.renderIOSurfaceID] === box
            {
                surfacesByRenderIOSurfaceID[box.renderIOSurfaceID] = nil
            }
        }
        surfaces.removeAll { $0.surface == nil || $0.surface === surface }
    }

    func surfaceRenderIdentityChanged(
        _ surface: WlSurface,
        from oldID: UInt32
    ) {
        guard let box = surfacesByObjectId[surface.objectId],
            box.surface === surface
        else { return }
        if oldID != 0,
            surfacesByRenderIOSurfaceID[oldID] === box
        {
            surfacesByRenderIOSurfaceID[oldID] = nil
        }
        box.renderIOSurfaceID = surface.renderIosurfaceId
        if box.renderIOSurfaceID != 0 {
            surfacesByRenderIOSurfaceID[
                box.renderIOSurfaceID] = box
        }
    }

    /// The live surface with this process-unique compositor identity.
    func surface(id: UInt32) -> WlSurface? {
        guard let box = surfacesByObjectId[id] else { return nil }
        guard let s = box.surface else {
            surfacesByObjectId[id] = nil
            return nil
        }
        return s
    }

    private func surface(
        renderIOSurfaceID: UInt32
    ) -> WlSurface? {
        guard
            let box =
                surfacesByRenderIOSurfaceID[renderIOSurfaceID]
        else { return nil }
        guard let surface = box.surface else {
            surfacesByRenderIOSurfaceID[
                renderIOSurfaceID] = nil
            return nil
        }
        return surface
    }

    /// Compact dead-surface boxes from the list and the id index. Called by the
    /// surface-list walks only when a dead box was actually observed, so the common
    /// (nothing-died) presentation-tick / query path does not reallocate `surfaces`.
    private func compactDeadSurfaces() {
        surfaces.removeAll { box in
            guard box.surface == nil else { return false }
            if surfacesByObjectId[box.objectId] === box { surfacesByObjectId[box.objectId] = nil }
            if box.renderIOSurfaceID != 0,
                surfacesByRenderIOSurfaceID[box.renderIOSurfaceID] === box
            {
                surfacesByRenderIOSurfaceID[
                    box.renderIOSurfaceID] = nil
            }
            return true
        }
    }

    /// Count of live xdg popups whose parent is the surface with this wire id. The
    /// scanout planner reads this to disqualify a fullscreen surface from plane
    /// promotion when it has popups, replacing the `WLSurface.popups` read. Prunes
    /// dead surfaces on the walk, mirroring the other surface-list queries.
    func popupCount(forParentSurfaceId id: UInt32) -> UInt32 {
        guard let parent = surface(id: id) else { return 0 }
        var count: UInt32 = 0
        var sawDead = false
        for box in surfaces {
            guard let s = box.surface else {
                sawDead = true
                continue
            }
            if let xdg = s.role as? XdgSurface, let popup = xdg.popup,
                popup.parent?.surface === parent
            {
                count += 1
            }
        }
        if sawDead { compactDeadSurfaces() }
        return count
    }

    func hasMappedLayerSurface(on outputID: UInt64) -> Bool {
        var found = false
        var sawDead = false
        for box in surfaces {
            guard let surface = box.surface else {
                sawDead = true
                continue
            }
            if let layer = surface.role as? ZwlrLayerSurface,
                layer.mapped,
                layer.outputID == outputID
            {
                found = true
            }
        }
        if sawDead { compactDeadSurfaces() }
        return found
    }

    @MainActor
    private func surfaceTargetsOutput(_ surface: WlSurface, outputID: UInt64) -> Bool {
        if outputID == 0 { return true }
        // Role pins are authoritative: a layer/lock surface is bound to one output
        // regardless of geometric overlap.
        if let layer = surface.role as? ZwlrLayerSurface {
            return layer.outputID == outputID
        }
        if let lock = surface.role as? ExtSessionLockSurface {
            return lock.outputID == outputID
        }
        // Precise membership when the presentation walk has reported it — this covers
        // toplevels (including multi-output spans), popups, and subsurfaces, which the
        // window-id lookup below resolves only to a single dominant output.
        if surface.hasKnownOutputMembership {
            return surface.overlapsOutput(outputID)
        }
        if let window = model.server.windows.window(bySurfaceObjectId: surface.objectId),
            let currentOutputID = window.currentOutputID
        {
            return currentOutputID == outputID
        }
        // No membership reported yet and no owning window: keep the callback
        // conservative (deliver everywhere) rather than dropping it.
        return true
    }

    func makeRegion(id: WlNewId<WlRegionServer>) -> WlRegion? {
        id.create { handle in
            WlRegion(resource: handle)
        }
    }

}
