package import RenderModel
import Tracy

extension RetainedTreeStore {
    /// Publish the scene as it is now. Nil when the store has no room, which
    /// its wake follows. No GPU object or completion callback enters the
    /// publication.
    package func publishScene(
        rootContexts: [UInt64: [ContextID]] = [:], rootLayers: [UInt64: [UInt64]] = [:],
        lockComposition: [UInt64: Set<ContextID>]? = nil, lockGeneration: UInt64 = 0
    ) -> ScenePublication? {
        let clock = ContinuousClock()
        let started = clock.now
        guard
            let scene = publish(
                rootContexts: rootContexts, rootLayers: rootLayers,
                lockComposition: lockComposition, lockGeneration: lockGeneration)
        else { return nil }
        let elapsedNs = elapsedNanoseconds(started, clock.now)
        if Trace.enabled {
            let usage = snapshotUsage
            Trace.plot("swift.renderer.scene.changed", UInt64(scene.changed.count))
            Trace.plot("swift.renderer.scene.publish_ns", elapsedNs)
            Trace.plot("swift.renderer.scene.snapshot_bytes", usage.bytes)
            Trace.plot("swift.renderer.scene.restoration_bytes", usage.restorationBytes)
            Trace.plot("swift.renderer.scene.revisions", UInt64(usage.revisions))
            Trace.plot("swift.renderer.scene.pending_releases", UInt64(usage.pending))
        }
        return ScenePublication(scene: scene, elapsedNs: elapsedNs)
    }
}
