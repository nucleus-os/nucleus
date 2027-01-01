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
        self.init(
            layer.model.properties, layer.presentation,
            layer.backdropAttachment.map { $0.groupId == 0 ? layer.id : $0.groupId })
    }

    init(_ model: ModelProperties, _ presentation: PresentationState, _ group: UInt64?) {
        let transform = EffectiveLayer.composedTransform(model: model, presentation: presentation)
        if case .none = model.resizing {
            let bounds = EffectiveLayer.bounds(model: model, presentation: presentation)
            local = ResolvedLayerGeometry(
                bounds: bounds,
                localMatrix: M44.layerComposition(
                    position: EffectiveLayer.position(model: model, presentation: presentation),
                    anchorPoint: EffectiveLayer.anchorPoint(
                        model: model, presentation: presentation),
                    transform: transform, width: bounds.w, height: bounds.h))
        } else {
            local = nil
        }
        translates = transform.isTranslation
        scroll = EffectiveLayer.scrollOffset(model: model, presentation: presentation)
        self.group = group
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
    fileprivate(set) var paintedLayers: UInt64 = 0
    // The compiler can advance several publications between drawings.
    // A consumer may use this delta only from exactly the same baseline.
    fileprivate(set) var coalesced: (base: UInt64, revision: UInt64, ids: Set<UInt64>)?

    /// Only a retained plan proves that each placement names a single
    /// layer's painting. Locked or uncertain plans acquire their own list.
    package func paintings(for plan: FramePlan, from store: PaintContentStore) -> FramePaints? {
        guard let retained = plan.retained, paints.complete, paintStore == ObjectIdentifier(store)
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
        let cold = source !== scene.source || view.paintStore != ObjectIdentifier(paints)
        let adjacent = !cold && revision == scene.baseRevision
        let initial =
            cold && scene.baseRevision == nil && scene.changed.count == scene.tree.layers.count
        if cold {
            view = CompiledView(lease: scene.lease)
            view.paintStore = ObjectIdentifier(paints)
            imageUsers = [:]
            source = scene.source
            ids = initial ? scene.changed : Set(scene.tree.layers.keys)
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
        func compile(_ id: UInt64, registration: PaintContentStore.Registration? = nil) {
            var prepared: RenderClip?
            let record = scene.tree.layers.withGeometry(of: id) { model, presentation, group in
                let record = CompiledLayer(model, presentation, group)
                if let clip = model.clip {
                    prepared = ComposeHelpers.scaledClipForBounds(
                        clip: clip, modelBounds: model.bounds,
                        effectiveBounds: record.local?.bounds
                            ?? EffectiveLayer.bounds(model: model, presentation: presentation))
                }
                return record
            }
            if prepared != nil || view.clips[id] != nil { view.clips[id] = prepared }
            let old = view.tree.layers.bindings[id]
            let next = scene.tree.layers.bindings[id]
            if old != next {
                if case .paint(let handle) = old { remove(id, from: handle) }
                if case .paint(let handle) = next {
                    insert(id, into: handle, paints: paints, registration: registration)
                }
            }
            view.records[id] = record
        }
        // The lease describes one edge. Samples on either side or a gap
        // require the actual old and new trees, even at equal edit counts.
        if adjacent || initial,
            scene.tree.layers.changed.isEmpty, view.tree.layers.changed.isEmpty,
            let edits = scene.lease?.edits(in: paints), edits.count == ids.count
        {
            for edit in edits {
                if adjacent, !edit.previous.isNone {
                    if edit.previous != edit.paint {
                        remove(edit.id, from: edit.previous)
                        insert(
                            edit.id, into: edit.paint, paints: paints,
                            registration: edit.registration)
                    }
                } else {
                    compile(edit.id, registration: edit.registration)
                }
            }
        } else {
            for id in ids { compile(id) }
        }
        view.tree = scene.tree
        revision = scene.revision
        return ids.count
    }

    private func insert(
        _ id: UInt64, into handle: PaintContentHandle, paints: PaintContentStore,
        registration: PaintContentStore.Registration?
    ) {
        view.paintedLayers += 1
        view.paints.addUse(handle) {
            if registration == nil { paintLookups += 1 }
            return registration ?? paints.registration(handle)
        }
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
        view.paints.removeUse(handle)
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
