package import FrameExecution
package import BitmeadowRendering
package import RenderModel

/// Publishes a retained scene to the render core that shows it, for a host
/// whose scene and renderer share the main actor. It owns what each output
/// shows of the scene and settles the store once every output shows its
/// latest revision. The core sees only publications, so a host that renders
/// on another executor publishes for itself and settles from its replies.
@MainActor
package final class ScenePublisher<GPU: RenderDevice & GraphiteDrawing> {
    package let store: RetainedTreeStore
    package let core: RenderCore<GPU>
    /// The contexts each output shows, and within them the only layers it
    /// enters the scene by. An output without an entry shows every root of
    /// the compositor context; an empty list shows nothing.
    private var rootContexts: [UInt64: [ContextID]] = [:]
    private var rootLayers: [UInt64: [UInt64]] = [:]

    /// - Parameter wake: Asks for a frame when a released snapshot makes room
    ///   for a publication the store refused.
    package init(
        store: RetainedTreeStore, core: RenderCore<GPU>, wake: any AsyncRenderWakeSink
    ) {
        self.store = store
        self.core = core
        store.publicationWake = { wake.signalRenderWork() }
    }

    /// The core belongs to the main actor here, so its release runs there.
    isolated deinit {}

    /// Show exactly `rootLayerIDs` of `contextID` on `outputID`, so windows
    /// that overlap in one context cannot leak into each other's surface. An
    /// empty list clears the output until its window has published a root.
    package func setOutputRoots(outputID: UInt64, contextID: UInt32, rootLayerIDs: [UInt64]) {
        var seen = Set<UInt64>()
        rootContexts[outputID] = contextID == 0 ? [] : [ContextID(raw: contextID)]
        rootLayers[outputID] = rootLayerIDs.filter { $0 != 0 && seen.insert($0).inserted }
    }

    /// Publish the scene as it is now and have the core adopt it. Nil when
    /// the store has no room.
    package func publish() -> ScenePublication? {
        guard
            let publication = store.publishScene(
                rootContexts: rootContexts, rootLayers: rootLayers)
        else {
            if store.snapshotUsage.pending == 0 { core.releaseSceneBaseline() }
            return nil
        }
        core.adopt(publication)
        return publication
    }

    /// Show the scene as it is now on every output of `backend` that is ready
    /// and has something new to draw. Returns whether any frame presented.
    @discardableResult
    package func renderReady<Backend: PresentationBackend>(
        backend: Backend, report: (OutputFrameReport) -> Void = { _ in }
    ) -> Bool
    where Backend.DrawingTarget == GPU.FrameTarget {
        guard let publication = publish() else { return false }
        let presented = core.renderReady(backend: backend, adopted: publication, report: report)
        settle()
        return presented
    }

    /// Stop showing the scene on `outputID`, which may have been the last
    /// output behind the latest revision.
    package func detachOutput(_ outputID: UInt64) {
        rootContexts[outputID] = nil
        rootLayers[outputID] = nil
        core.detachOutputGeometry(outputID: outputID)
        settle()
    }

    private func settle() {
        if core.everyOutputShows(store.revision) { store.markPresented() }
    }
}
