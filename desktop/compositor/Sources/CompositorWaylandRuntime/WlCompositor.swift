// wl_compositor on the router. Mints wl_surface and wl_region objects and owns
// the three shared request vtables (compositor/surface/region) plus the scene
// delegate every surface reports commits to.
//
// The compositor holds weak references to live surfaces only (Rule 9: each
// wl_surface is owned solely by its resource's user_data), used to drive the
// presentation tick across every surface.

internal import FramePlanning
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowManager
import WaylandServer
import Tracy
import WaylandProtocolTypes
import WaylandServerDispatch

struct PresentedSurfaceCommit: Sendable, Equatable {
    let surfaceID: WlSurfaceID
    let commitID: UInt64
    let attachment: UInt64
    let views: [FrameContribution]
}

struct SubmittedOutputFrame: Sendable, Equatable {
    let outputID: UInt64
    let outputGeneration: UInt64
    let submissionID: UInt64
    let sampledCommits: [PresentedSurfaceCommit]
    let clientDriven: Bool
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
    var renderClientSurfaceID: UInt32
    init(_ surface: WlSurface) {
        self.surface = surface
        self.objectId = surface.objectId
        self.renderClientSurfaceID = surface.renderClientSurfaceID
    }
}

@MainActor
final class WlCompositor {
    let scheduling: SurfaceScheduling
    /// The scene feeder, which knows the surfaces each output shows. Nil in
    /// protocol-only fixtures, which publish no scene.
    let feeder: SceneFeeder?
    /// The units the X server counts in.
    let xwayland = XwaylandCoordinates()
    private var cadence: [UInt64: (binding: UInt64, surface: WlSurfaceID, attachment: UInt64)] = [:]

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
    private var surfacesByRenderClientSurfaceID: [UInt32: WeakSurface] = [:]
    private var submittedFrames: [SubmittedFrameKey: SubmittedOutputFrame] = [:]
    var estimates: [WlSurfaceID: CallbackOpportunity] = [:]
    private var pacingBindings: [UInt64: UInt64] = [:]

    func applyPacingBindings(_ bindings: [UInt64: UInt64]) {
        for (id, generation) in pacingBindings where bindings[id] != generation {
            cadence[id] = nil
            cancelEstimates(outputID: id)
            discardSubmittedFrames(outputID: id, outputGeneration: generation)
        }
        pacingBindings = bindings
    }

    func surfacesWithTimingDemand() -> [WlSurface] {
        surfaces.compactMap { $0.surface }.filter { $0.presentation.wantsTiming }
    }
    /// Surfaces holding queued content updates or a set `wp_fifo_v1`
    /// barrier.
    var timedSurfaces: [WeakReference<WlSurface>] = []
    let bufferUses = SurfaceBufferUses()

    init(scheduling: SurfaceScheduling, feeder: SceneFeeder? = nil) {
        self.scheduling = scheduling
        self.feeder = feeder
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
        cadence[id] = nil
        cancelEstimates(outputID: id)
        var sawDead = false
        for box in surfaces {
            guard let surface = box.surface else {
                sawDead = true
                continue
            }
            surface.removeEnteredOutput(id)
            if surface.presentation.pacingOutput == id {
                surface.presentation.selectOutput(nil)
                if surface.presentation.wantsCallback { requestFrames(showing: surface) }
            }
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

    /// Freeze what a frame for `outputID` may show: every surface's commit,
    /// and the callbacks the frame answers. `shownRootSurfaceIDs` are the
    /// window surfaces the output shows; their subsurfaces and popups are
    /// shown with them.
    func latchFrame(
        outputID: UInt64, shownRootSurfaceIDs: Set<UInt32>, lockGeneration: UInt64?,
        windows: [ShownWindow] = []
    ) -> LatchedFrame {
        var contents: [UInt32: LatchedFrame.Surface] = [:]
        var callbacks: [LatchedFrame.Surface] = []
        for surface in surfaces.lazy.compactMap(\.surface) {
            let state = surface.presentation
            guard state.currentCommitID != 0 else { continue }
            let hasContent = surface.renderClientSurfaceID != 0
            let latched = LatchedFrame.Surface(
                id: surface.id, presentation: state,
                commitID: hasContent ? state.latch(outputID: outputID) : state.currentCommitID,
                content: surface.renderContentGeneration)
            if hasContent { contents[surface.renderClientSurfaceID] = latched }
            if state.wantsCallback,
                shownRootSurfaceIDs.contains(rootSurface(of: surface).objectId)
            {
                callbacks.append(latched)
            }
        }
        return LatchedFrame(
            outputID: outputID, lockGeneration: lockGeneration, contents: contents,
            callbacks: callbacks, windows: windows)
    }

    /// The frame that latched `latched` showed nothing: its commits and
    /// callbacks wait for another.
    func releaseFrame(_ latched: LatchedFrame) {
        settle(latched, sampled: [:])
    }

    private func settle(_ latched: LatchedFrame, sampled: [UInt32: SubmittedFrameKey]) {
        for (renderID, surface) in latched.contents {
            surface.presentation.settleLatch(
                of: surface.commitID, outputID: latched.outputID, sampledBy: sampled[renderID])
        }
    }

    /// Freeze the exact applied commits sampled by an accepted KMS submission.
    /// Page-flip completion consumes this immutable record and never scans mutable
    /// live-surface targeting state.
    func submitFrame(
        _ latched: LatchedFrame,
        outputGeneration: UInt64,
        submissionID: UInt64,
        contributions: [FrameContribution],
        clientDriven: Bool = false
    ) {
        let outputID = latched.outputID
        let key = SubmittedFrameKey(
            outputID: outputID, outputGeneration: outputGeneration, submissionID: submissionID)
        var sampled: [PresentedSurfaceCommit] = []
        var acknowledged: [UInt32: SubmittedFrameKey] = [:]
        let appearances = Dictionary(grouping: contributions, by: \.clientSurfaceID)
        sampled.reserveCapacity(appearances.count)
        // The latch names the commit. The renderer names the content it
        // read, which is another commit's when an upload was still waiting
        // or a newer one had replaced it.
        for (clientSurfaceID, views) in appearances where clientSurfaceID != 0 {
            guard let renderID = UInt32(exactly: clientSurfaceID),
                let surface = latched.contents[renderID],
                views.allSatisfy({ $0.content == nil || $0.content == surface.content })
            else { continue }
            let commitID = surface.commitID
            acknowledged[renderID] = key
            if Trace.enabled {
                let zone = Trace.beginZone("desktop.sample")
                Trace.plot("frame.output", outputID)
                Trace.plot("frame.generation", outputGeneration)
                Trace.plot("frame.submission", submissionID)
                Trace.plot("frame.surface", UInt64(surface.id.rawValue))
                Trace.plot("frame.commit", commitID)
                Trace.plot("frame.content", surface.content)
                Trace.plot("frame.views", UInt64(views.count))
                Trace.plot("frame.backdrop", UInt64(views.contains { $0.backdropInput } ? 1 : 0))
                zone.end()
            }
            sampled.append(
                PresentedSurfaceCommit(
                    surfaceID: surface.id, commitID: commitID,
                    attachment: surface.content, views: views))
        }
        settle(latched, sampled: acknowledged)
        sampled.sort {
            if $0.surfaceID != $1.surfaceID {
                return $0.surfaceID < $1.surfaceID
            }
            return $0.commitID < $1.commitID
        }
        let submittedNs = contentClockNow()
        for waiting in latched.callbacks {
            let state = waiting.presentation
            guard state.pacingOutput == nil || state.pacingOutput == outputID else { continue }
            estimates[waiting.id] = nil
            state.completeFrameCallbacks(through: waiting.commitID, timestampNs: submittedNs)
            requestNextFrame(for: waiting)
        }
        submittedFrames[key] = SubmittedOutputFrame(
            outputID: outputID,
            outputGeneration: outputGeneration,
            submissionID: submissionID,
            sampledCommits: sampled,
            clientDriven: clientDriven)
    }

    /// The surfaces shown with these window roots: each root and every
    /// subsurface and popup that leads to it.
    func shownSurfaceIDs(rootSurfaceIDs: Set<UInt32>) -> Set<WlSurfaceID> {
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

    /// Every subsurface and popup that leads to `root`.
    func descendants(of root: WlSurface) -> [WlSurface] {
        surfaces.compactMap { box in
            guard let surface = box.surface, surface !== root,
                rootSurface(of: surface) === root
            else { return nil }
            return surface
        }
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

    /// A commit that followed `latched` while its frame was being composed
    /// asks for the frame that answers its own callbacks.
    func requestNextFrame(for latched: LatchedFrame.Surface) {
        guard latched.presentation.wantsCallback,
            let surface = surface(id: latched.id.rawValue),
            surface.presentation === latched.presentation
        else { return }
        requestFrames(showing: surface)
    }

    /// Request a clock opportunity. Damage independently schedules every
    /// output affected by an edit. While the chosen output composes, its
    /// frame answers the callbacks it latched and its reply asks again for
    /// the rest.
    func requestFrames(showing surface: WlSurface) {
        let visible = displaysShowing(surface).filter {
            !$0.clock.suspended && !preparedOutputRemovals.contains($0.id)
        }
        let chosen =
            visible.first { $0.id == surface.presentation.pacingOutput }
            ?? visible.min { $0.id < $1.id }
        if let chosen, chosen.clock.composing == nil { chosen.requestRedraw(.frameCallback) }
    }

    func presentSubmittedFrame(
        outputID: UInt64,
        outputGeneration: UInt64,
        submissionID: UInt64,
        timestampNs: UInt64,
        refreshNs: UInt32,
        sequence: UInt64,
        flags: UInt32, variableRefresh: Bool = false
    ) {
        let key = SubmittedFrameKey(
            outputID: outputID,
            outputGeneration: outputGeneration,
            submissionID: submissionID)
        guard let frame = submittedFrames.removeValue(forKey: key) else {
            return
        }
        let output = output(id: outputID)
        let previous = cadence.removeValue(forKey: outputID)
        for sampled in frame.sampledCommits {
            var evidence = WpPresentationFeedbackKind(rawValue: flags)
            evidence.subtract([.zeroCopy, .variableRate])
            if sampled.views.allSatisfy({ $0.path == .direct }) {
                evidence.insert(.zeroCopy)
                // Two consecutive client-driven direct updates establish
                // cadence. A mode switch, cursor refresh or competing
                // composition breaks the evidence.
                if variableRefresh, frame.clientDriven, frame.sampledCommits.count == 1 {
                    if let previous, previous.binding == outputGeneration,
                        previous.surface == sampled.surfaceID,
                        previous.attachment != sampled.attachment
                    {
                        evidence.insert(.variableRate)
                    }
                    cadence[outputID] = (outputGeneration, sampled.surfaceID, sampled.attachment)
                }
            }
            surface(id: sampled.surfaceID.rawValue)?.presentation.complete(
                commitID: sampled.commitID, key: key, output: output,
                timestampNs: timestampNs, refreshNs: refreshNs, sequence: sequence,
                flags: evidence, variableRefresh: variableRefresh)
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
                surface(id: sampled.surfaceID.rawValue)?.presentation.discard(
                    commitID: sampled.commitID, key: key)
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
        if box.renderClientSurfaceID != 0 {
            surfacesByRenderClientSurfaceID[box.renderClientSurfaceID] = box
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
        estimates[surface.id] = nil
        for box in surfaces where box.surface == nil || box.surface === surface {
            // Identity-checked so a reused object id (a new surface already indexed
            // under this id) is never clobbered by the departing one's cleanup.
            if surfacesByObjectId[box.objectId] === box { surfacesByObjectId[box.objectId] = nil }
            if box.renderClientSurfaceID != 0,
                surfacesByRenderClientSurfaceID[box.renderClientSurfaceID] === box
            {
                surfacesByRenderClientSurfaceID[box.renderClientSurfaceID] = nil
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
            surfacesByRenderClientSurfaceID[oldID] === box
        {
            surfacesByRenderClientSurfaceID[oldID] = nil
        }
        box.renderClientSurfaceID = surface.renderClientSurfaceID
        if box.renderClientSurfaceID != 0 {
            surfacesByRenderClientSurfaceID[
                box.renderClientSurfaceID] = box
        }
    }

    /// The live surfaces whose content the renderers know by a client
    /// surface ID.
    func surfacesShowingContent() -> [WlSurface] {
        surfacesByRenderClientSurfaceID.values.compactMap { box in
            guard let surface = box.surface, surface.renderClientSurfaceID != 0 else { return nil }
            return surface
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
        renderClientSurfaceID: UInt32
    ) -> WlSurface? {
        guard
            let box =
                surfacesByRenderClientSurfaceID[renderClientSurfaceID]
        else { return nil }
        guard let surface = box.surface else {
            surfacesByRenderClientSurfaceID[
                renderClientSurfaceID] = nil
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
            if box.renderClientSurfaceID != 0,
                surfacesByRenderClientSurfaceID[box.renderClientSurfaceID] === box
            {
                surfacesByRenderClientSurfaceID[
                    box.renderClientSurfaceID] = nil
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
        if let currentOutputID = scheduling.currentOutput(surfaceID: surface.objectId) {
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
