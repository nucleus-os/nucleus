package import RenderModel
internal import NucleusGraphics

/// Only values in the layer's own space survive between appearances.
/// Parent-dependent resizing, grid alignment and inherited clip/opacity
/// resolve during emission. Child ranges live in the revision's LayerOrder.
struct CompiledLayer: Sendable {
    let local: ResolvedLayerGeometry?
    let translates: Bool
    let scroll: Point2D
    let group: UInt64?

    init(_ layer: Layer) {
        if case .none = layer.model.properties.resizing {
            local = resolveLayerGeometry(layer, in: nil)
        } else {
            local = nil
        }
        translates = layer.composedTransform().isTranslation
        scroll = layer.effectiveScrollOffset()
        group = layer.backdropAttachment.map { $0.groupId == 0 ? layer.id : $0.groupId }
    }
}

/// One scene as a frame's walk reads it. It shares the publication's pages
/// and never changes, so frames of different displays walk it on any thread
/// while the scene it came from moves on. Edits detach only the pages
/// leading to changed records. Keep clips sparse.
package struct CompiledView: Sendable {
    // The view borrows the same pages and descriptions as the publication.
    // Its last reader returns their credit.
    fileprivate var lease: SnapshotLease?
    fileprivate(set) var tree = LayerTree()
    fileprivate(set) var records = LayerIndex<CompiledLayer>()
    fileprivate(set) var clips = LayerIndex<RenderClip>()
    fileprivate var paintStore: ObjectIdentifier?
    fileprivate var paints: FramePaints = [:]
    fileprivate var hasAllPaints = false
    fileprivate(set) var paintedLayers: UInt64 = 0
    // The compiler can advance several publications between drawings.
    // A consumer may use this delta only from exactly the same baseline.
    fileprivate(set) var coalesced: (base: UInt64, revision: UInt64, ids: Set<UInt64>)?

    /// Only a retained plan proves that each placement names a single
    /// layer's painting. Locked or uncertain plans acquire their own list.
    package func paintings(for plan: FramePlan, from store: PaintContentStore) -> FramePaints? {
        guard let retained = plan.retained, hasAllPaints, paintStore == ObjectIdentifier(store)
        else { return nil }
        if plan.counters.textureQuads == paintedLayers { return paints }
        guard let membership = retained.membership else { return nil }
        return paints.restricted(to: membership)
    }
}

/// One mutable index per renderer. Only the latest complete tree is held.
/// No device state or per-output damage history belongs to this cache.
package final class CompiledScene {
    /// The scene as it is now.
    package private(set) var view = CompiledView()
    package private(set) var paintLookups = 0
    private var source: RenderSnapshot.Source?
    private var revision: UInt64?
    private var pending: (revision: UInt64, ids: Set<UInt64>)?
    private var uses: [PaintContentHandle: Int] = [:]
    /// Only images can replace their source under the same name.
    private var imageUsers: [UInt64: Set<UInt64>] = [:]

    package init() {}

    /// Observe every publication in order, even when no output takes it.
    /// Borrow the first set. Only a skipped publication needs a union.
    /// Abandon the optimization on discontinuities and unbounded churn.
    package func adopt(_ scene: RenderSnapshot) {
        guard source === scene.source, let revision else { pending = nil; return }
        if scene.revision == (pending?.revision ?? revision) { return }
        guard scene.baseRevision == (pending?.revision ?? revision),
            scene.tree.topology == view.tree.topology
        else { pending = nil; return }
        if pending == nil {
            pending = (scene.revision, scene.changed)
        } else {
            pending?.revision = scene.revision
            pending?.ids.formUnion(scene.changed)
        }
        if let pending, pending.ids.count > scene.tree.layers.count { self.pending = nil }
    }

    /// Return the number of layer records visited, including removals.
    @discardableResult
    package func update(_ scene: RenderSnapshot, paints: PaintContentStore) -> Int {
        paintLookups = 0
        view.lease = scene.lease
        var ids: Set<UInt64>
        view.coalesced = nil
        let adjacent =
            source === scene.source && revision == scene.baseRevision
            && view.paintStore == ObjectIdentifier(paints)
        if source !== scene.source || view.paintStore != ObjectIdentifier(paints) {
            view = CompiledView(lease: scene.lease)
            view.paintStore = ObjectIdentifier(paints)
            uses = [:]
            imageUsers = [:]
            source = scene.source
            ids = Set(scene.tree.layers.keys)
        } else if revision == scene.revision || revision == scene.baseRevision {
            // Two displays can sample the same revision at different times.
            // Restore anything only the old sample changed, too.
            ids = revision == scene.revision ? [] : scene.changed
            ids.formUnion(view.tree.layers.changed)
            ids.formUnion(scene.tree.layers.changed)
        } else if let revision, let pending, pending.revision == scene.revision {
            view.coalesced = (revision, scene.revision, pending.ids)
            ids = pending.ids
            ids.formUnion(view.tree.layers.changed)
            ids.formUnion(scene.tree.layers.changed)
        } else {
            ids = scene.tree.layers.detachedIDs(from: view.tree.layers)
        }
        pending = nil
        for id in ids {
            if adjacent, scene.damage[id]?.bindingOnly == true,
                !view.tree.layers.changed.contains(id), !scene.tree.layers.changed.contains(id),
                case .paint(let old) = view.tree.layers.bindings[id],
                case .paint(let next) = scene.tree.layers.bindings[id]
            {
                if old != next {
                    remove(id, from: old)
                    insert(id, into: next, paints: paints)
                }
                continue
            }
            let layer = scene.tree.get(id)
            let previous = view.tree.get(id)
            updateClip(id, from: previous, to: layer)
            let old = previous?.content
            let next = layer?.content
            if old != next {
                if case .paint(let handle) = old { remove(id, from: handle) }
                if case .paint(let handle) = next { insert(id, into: handle, paints: paints) }
            }
            view.records[id] = layer.map(CompiledLayer.init)
        }
        view.hasAllPaints = view.paints.count == uses.count
        view.tree = scene.tree
        revision = scene.revision
        return ids.count
    }

    private func updateClip(_ id: UInt64, from previous: Layer?, to layer: Layer?) {
        if let layer, let clip = layer.model.properties.clip {
            view.clips[id] = ComposeHelpers.scaledClipForBounds(
                clip: clip,
                modelBounds: layer.model.properties.bounds, effectiveBounds: layer.effectiveBounds()
            )
        } else if previous?.model.properties.clip != nil {
            view.clips[id] = nil
        }
    }

    private func insert(_ id: UInt64, into handle: PaintContentHandle, paints: PaintContentStore) {
        view.paintedLayers += 1
        if uses[handle] == nil {
            let registration = view.lease?.registration(handle, in: paints)
            if registration == nil { paintLookups += 1 }
            view.paints.bind(handle, to: registration ?? paints.registration(handle))
        }
        uses[handle, default: 0] += 1
        if let paint = view.paints.dynamic[handle] {
            for image in paint.imageDependencies { imageUsers[image, default: []].insert(id) }
        }
    }

    private func remove(_ id: UInt64, from handle: PaintContentHandle) {
        view.paintedLayers -= 1
        if let paint = view.paints.dynamic[handle] {
            for image in paint.imageDependencies {
                imageUsers[image]?.remove(id)
                if imageUsers[image]?.isEmpty == true { imageUsers[image] = nil }
            }
        }
        uses[handle]! -= 1
        if uses[handle] == 0 {
            uses[handle] = nil
            view.paints[handle] = nil
        }
    }

    /// Source bytes can change under an existing handle without a layer edit.
    package func affected(by mutations: [ImageStoreMutation]) -> Set<UInt64> {
        var result = Set<UInt64>()
        for mutation in mutations {
            switch mutation {
            case .replace(let id, _), .retry(let id), .evict(let id):
                if let users = imageUsers[id] { result.formUnion(users) }
            }
        }
        return result
    }
}
