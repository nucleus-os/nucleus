package import BitmeadowUI
#if canImport(Tracy)
internal import Tracy
#endif

/// One application export, preserving scene attachment order. Scene numbers
/// can be reused, so route actions by the currently published semantic IDs.
@MainActor
package final class AtSPIBridge {
    private var trees: [AccessibilityTree] = []
    private var published = Set<ObjectIdentifier>()
    private var owners: [AccessibilityID: AccessibilityTree] = [:]
    private var roots: [AccessibilityID] = []
    private var revision: UInt64 = 0
    private let applyUpdate: @MainActor (AccessibilityTreeUpdate) -> Void

    package init(
        scene: WindowScene? = nil,
        service: AtSPIService
    ) {
        applyUpdate = { service.apply(update: $0) }
        service.collections = self
        if let scene { attach(scene) }
    }

    init(
        scene: WindowScene,
        applyUpdate: @escaping @MainActor (AccessibilityTreeUpdate) -> Void
    ) {
        self.applyUpdate = applyUpdate
        attach(scene)
    }

    package func attach(_ scene: WindowScene) {
        let tree = scene.accessibilityTree
        guard !trees.contains(where: { $0 === tree }) else { return }
        trees.append(tree)
        tree.onNotificationsPending = { [weak self] in self?.publish() }
    }

    package func detach(_ scene: WindowScene) {
        let tree = scene.accessibilityTree
        guard let index = trees.firstIndex(where: { $0 === tree }) else { return }
        trees.remove(at: index)
        tree.onNotificationsPending = nil
        published.remove(ObjectIdentifier(tree))
        let removed = owners.compactMap { $0.value === tree ? $0.key : nil }.sorted()
        guard !removed.isEmpty else { return }
        for id in removed { owners[id] = nil }
        revision += 1
        roots.removeAll { owners[$0] == nil }
        applyUpdate(
            AccessibilityTreeUpdate(
                revision: revision, rootIDs: roots, inserted: [], updated: [],
                removed: removed, notifications: []))
    }

    @discardableResult
    package func publish() -> AccessibilityTreeUpdate {
        #if canImport(Tracy)
        let zone = Trace.beginZone("bitmeadow.atspi.publish", color: Trace.Color.blue)
        defer { zone.end() }
        #endif
        var update = AccessibilityTreeUpdate(
            revision: revision, rootIDs: [], inserted: [], updated: [],
            removed: [], notifications: [])
        for tree in trees {
            let delta = tree.publish()
            update.rootIDs += delta.rootIDs
            for id in delta.removed where owners[id] === tree {
                owners[id] = nil
                update.removed.append(id)
            }
            // A scene can have published before joining this application.
            let initial = published.insert(ObjectIdentifier(tree)).inserted
            let inserted =
                initial && (delta.revision > 1 || delta.inserted.isEmpty)
                ? tree.snapshot.nodes.values.sorted { $0.id < $1.id } : delta.inserted
            for node in inserted {
                precondition(owners[node.id] == nil)
                owners[node.id] = tree
            }
            update.inserted += inserted
            if !initial { update.updated += delta.updated }
            update.notifications += delta.notifications
        }
        guard !update.isEmpty || roots != update.rootIDs else { return update }
        roots = update.rootIDs
        revision += 1
        update.revision = revision
        applyUpdate(update)
        return update
    }

    @discardableResult
    package func perform(_ request: AccessibilityActionRequest) -> Bool {
        if let owner = owners[request.target] { return owner.perform(request) }
        return trees.contains { $0.perform(request) }
    }

    // MARK: Collections

    /// A collection item the published snapshot leaves out.
    func unpublishedNode(for id: AccessibilityID) -> AccessibilityNodeSnapshot? {
        guard owners[id] == nil else { return nil }
        for tree in trees {
            if let node = tree.node(for: id) { return node }
        }
        return nil
    }

    func itemIDs(of collection: AccessibilityID) -> [AccessibilityID] {
        owners[collection]?.itemIDs(of: collection) ?? []
    }

    func itemID(at index: Int, of collection: AccessibilityID) -> AccessibilityID? {
        owners[collection]?.itemID(at: index, of: collection)
    }

    func selectedItemIDs(of collection: AccessibilityID) -> [AccessibilityID] {
        owners[collection]?.selectedItemIDs(of: collection) ?? []
    }
}
