package import RenderModel
internal import NucleusGraphics

/// Only values in the layer's own space survive between appearances.
/// Parent-dependent resizing, grid alignment and inherited clip/opacity
/// resolve during emission. Child ranges live in the revision's LayerOrder.
struct CompiledLayer {
    let local: ResolvedLayerGeometry?
    let translates: Bool
    let visual: SceneHasher
    let composite: SceneHasher
    let scroll: Point2D
    let group: UInt64?

    init(_ layer: Layer) {
        if case .none = layer.model.properties.resizing {
            local = resolveLayerGeometry(layer, in: nil)
        } else {
            local = nil
        }
        translates = layer.composedTransform().isTranslation
        visual = localSignature(layer, revision: layer.model.visualRevision, includesContent: true)
        composite = localSignature(
            layer, revision: layer.model.compositeRevision, includesContent: false)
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

/// One mutable index per renderer. Only the latest complete tree is held.
/// No device state or per-output damage history belongs to this cache.
package final class CompiledScene {
    // The compiled baseline borrows the same pages and descriptions as the
    // publication. Replacing it returns its credit with the last other reader.
    private var lease: SnapshotLease?
    private var source: RenderSnapshot.Source?
    private var revision: UInt64?
    private(set) var tree = LayerTree()
    private(set) var records: [UInt64: CompiledLayer] = [:]
    private(set) var clips: [UInt64: RenderClip] = [:]
    private var propertyConsumers: [SceneDependency: Set<UInt64>] = [:]
    private var consumers: [PaintContentHandle: PaintConsumers] = [:]
    private var paintsByDependency: [SceneDependency: Set<PaintContentHandle>] = [:]

    package init() {}

    /// Return the number of layer records visited, including removals.
    @discardableResult
    package func update(_ scene: RenderSnapshot, paints: PaintContentStore) -> Int {
        lease = scene.lease
        let ids: Set<UInt64>
        if source !== scene.source {
            records = [:]
            clips = [:]
            propertyConsumers = [:]
            consumers = [:]
            paintsByDependency = [:]
            tree = LayerTree()
            source = scene.source
            ids = Set(scene.tree.layers.keys)
            records.reserveCapacity(ids.count)
        } else if revision == scene.revision {
            return 0
        } else if revision == scene.baseRevision {
            ids = scene.changed
        } else {
            ids = scene.tree.layers.detachedIDs(from: tree.layers)
        }
        for id in ids {
            let layer = scene.tree.get(id)
            let previous = tree.get(id)
            updateProperties(id, from: previous, to: layer)
            let old = previous?.presentedContent()
            let next = layer?.presentedContent()
            if old != next {
                if case .paint(let handle) = old { remove(id, from: handle) }
                if case .paint(let handle) = next { insert(id, into: handle, paints: paints) }
            }
            records[id] = layer.map(CompiledLayer.init)
        }
        tree = scene.tree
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
            if case .paint = layer?.presentedContent() { return true }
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
            clips[id] = ComposeHelpers.scaledClipForBounds(
                clip: clip,
                modelBounds: layer.model.properties.bounds, effectiveBounds: layer.effectiveBounds()
            )
        } else if previous?.model.properties.clip != nil {
            clips[id] = nil
        }
    }

    private func insert(_ id: UInt64, into handle: PaintContentHandle, paints: PaintContentStore) {
        if consumers[handle] == nil {
            let entry = PaintConsumers(paints.content(handle))
            for dependency in entry.dependencies {
                paintsByDependency[dependency, default: []].insert(handle)
            }
            consumers[handle] = entry
        }
        consumers[handle]?.layers.insert(id)
    }

    private func remove(_ id: UInt64, from handle: PaintContentHandle) {
        consumers[handle]?.layers.remove(id)
        guard consumers[handle]?.layers.isEmpty == true,
            let entry = consumers.removeValue(forKey: handle)
        else { return }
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
