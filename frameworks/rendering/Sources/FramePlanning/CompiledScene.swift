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

enum SceneDependency: Hashable {
    case image(UInt64), text(UInt64), effect(UInt64)
    case material(BackdropMaterialRole)
    case rasterScale
}

/// Paint handles name immutable command lists. Index commands once per
/// shared list, even when a transform changes on every frame.

private struct PaintConsumers {
    var layers = Set<UInt64>()
    let dependencies: Set<SceneDependency>

    init(_ content: PaintContentStore.Content?) {
        var edges = Set<SceneDependency>()
        if let content {
            for id in content.imageDependencies { edges.insert(.image(id)) }
            for command in content.commands {
                if case .text(let id) = command.sample { edges.insert(.text(id)) }
                if command.shading == .effect && command.effectHandle != 0 {
                    edges.insert(.effect(command.effectHandle))
                }
            }
        }
        dependencies = edges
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
    fileprivate var paintedLayers: UInt64 = 0
    // The compiler can advance several publications between drawings.
    // A consumer may use this delta only from exactly the same baseline.
    fileprivate(set) var coalesced: (base: UInt64, revision: UInt64, ids: Set<UInt64>)?

    /// All referenced paintings came from this scene. Share its pages only
    /// when the output uses the entire set. A restricted view must acquire
    /// exactly its own content, including when the session is locked.
    package func paintings(for plan: FramePlan, from store: PaintContentStore) -> FramePaints? {
        // Admission proved each textured placement is one paint and no
        // layer appears twice. Count placements even when they share a
        // handle. If any are absent, resolve only the output's own list.
        guard plan.reusable, hasAllPaints, paintStore == ObjectIdentifier(store),
            plan.counters.textureQuads == paintedLayers
        else { return nil }
        return paints
    }
}

/// One mutable index per renderer. Only the latest complete tree is held.
/// No device state or per-output damage history belongs to this cache.
package final class CompiledScene {
    /// The scene as it is now.
    package private(set) var view = CompiledView()
    private var source: RenderSnapshot.Source?
    private var revision: UInt64?
    private var pending: (revision: UInt64, ids: Set<UInt64>)?
    private var propertyConsumers: [SceneDependency: Set<UInt64>] = [:]
    private var consumers: [PaintContentHandle: PaintConsumers] = [:]
    private var paintsByDependency: [SceneDependency: Set<PaintContentHandle>] = [:]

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
        view.lease = scene.lease
        var ids: Set<UInt64>
        view.coalesced = nil
        let adjacent =
            source === scene.source && revision == scene.baseRevision
            && view.paintStore == ObjectIdentifier(paints)
        if source !== scene.source || view.paintStore != ObjectIdentifier(paints) {
            view = CompiledView(lease: scene.lease)
            view.paintStore = ObjectIdentifier(paints)
            propertyConsumers = [:]
            consumers = [:]
            paintsByDependency = [:]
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
            updateProperties(id, from: previous, to: layer)
            let old = previous?.content
            let next = layer?.content
            if old != next {
                if case .paint(let handle) = old { remove(id, from: handle) }
                if case .paint(let handle) = next { insert(id, into: handle, paints: paints) }
            }
            view.records[id] = layer.map(CompiledLayer.init)
        }
        view.hasAllPaints = view.paints.count == consumers.count
        view.tree = scene.tree
        revision = scene.revision
        return ids.count
    }

    private func updateProperties(_ id: UInt64, from previous: Layer?, to layer: Layer?) {
        func material(_ layer: Layer?) -> BackdropMaterialRole? {
            if let attachment = layer?.backdropAttachment { return attachment.materialRole }
            if case .backdrop(let backdrop) = layer?.kind { return backdrop.materialRole }
            return nil
        }
        func needsRaster(_ layer: Layer?) -> Bool {
            if case .paint = layer?.content { return true }
            return layer?.model.visualStyle?.shadow != nil
        }
        let old = material(previous)
        let next = material(layer)
        if old != next {
            if let old { propertyConsumers[.material(old)]?.remove(id) }
            if let next { propertyConsumers[.material(next), default: []].insert(id) }
        }
        let raster = needsRaster(layer)
        if raster != needsRaster(previous) {
            if raster {
                propertyConsumers[.rasterScale, default: []].insert(id)
            } else {
                propertyConsumers[.rasterScale]?.remove(id)
            }
        }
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
        if consumers[handle] == nil {
            let content = paints.content(handle)
            view.paints[handle] = content
            let entry = PaintConsumers(content)
            for dependency in entry.dependencies {
                paintsByDependency[dependency, default: []].insert(handle)
            }
            consumers[handle] = entry
        }
        consumers[handle]?.layers.insert(id)
    }

    private func remove(_ id: UInt64, from handle: PaintContentHandle) {
        view.paintedLayers -= 1
        consumers[handle]?.layers.remove(id)
        guard consumers[handle]?.layers.isEmpty == true,
            let entry = consumers.removeValue(forKey: handle)
        else { return }
        view.paints[handle] = nil
        for dependency in entry.dependencies {
            paintsByDependency[dependency]?.remove(handle)
            if paintsByDependency[dependency]?.isEmpty == true {
                paintsByDependency[dependency] = nil
            }
        }
    }

    func affected(by dependency: SceneDependency) -> Set<UInt64> {
        var ids = propertyConsumers[dependency] ?? []
        for handle in paintsByDependency[dependency] ?? [] {
            if let entry = consumers[handle] { ids.formUnion(entry.layers) }
        }
        return ids
    }

    /// Source bytes can change under an existing handle without a layer edit.
    package func affected(by mutations: [ImageStoreMutation]) -> Set<UInt64> {
        var result = Set<UInt64>()
        for mutation in mutations {
            switch mutation {
            case .replace(let id, _), .retry(let id), .evict(let id):
                result.formUnion(affected(by: .image(id)))
            }
        }
        return result
    }
}
