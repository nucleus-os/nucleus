internal import Layers

private extension Dictionary {
    // Leave room for ordinary churn. Release a large high-water allocation
    // only after enough removals to pay for copying the surviving entries.
    mutating func trimPublicationCapacity() {
        guard capacity >= 1024, count <= capacity / 4 else { return }
        var survivors = Self(minimumCapacity: count)
        for (key, value) in self { survivors[key] = value }
        self = survivors
    }
}

extension ViewLayerPublisher {
    func trimLayerRegistry() {
        context.layers.trimPublicationCapacity()
    }

    struct VisualLayerCache: ~Sendable {
        var layer: Layer
        var parentViewID: ViewID?
        var rootPlacementID: WindowID?
        var siblingIndex: UInt32
        var frame: GeometryRect
        var opacity: Double
        var isHidden: Bool
        var boundsOrigin: Point
        var clipsToBounds: Bool
        var transform: Transform
        var cornerRadius: CornerRadius
        var shadow: Shadow?
        var backdropGroup: BackdropGroup
        var backdropMaterial: BackdropMaterial?
        var paint: PaintCacheEntry?
        var external: ExternalLayerFrame?
        var animationGeneration: UInt64
        var dirtyGenerations: ViewDirtyGenerations
        var subtreeGeneration: UInt64
        var childViewIDs: [ViewID]
    }

    struct PlacementLayerCache: ~Sendable {
        var layer: Layer
        var frame: GeometryRect
        var siblingIndex: UInt32
    }

    struct PublicationCacheDelta {
        #if PUBLICATION_PHASES
        final class Diagnostics {
            var visualLookups = 0
        }
        let diagnostics = Diagnostics()
        #endif
        var visualUpserts: [ViewID: VisualLayerCache] = [:]
        var visualRemovals: Set<ViewID> = []
        var placementUpserts: [WindowID: PlacementLayerCache] = [:]
        var placementRemovals: Set<WindowID> = []
        var hiddenLayerCountDelta = 0
        var paintInsertions: [PaintAppearance: PaintCacheEntry] = [:]
        var paintReferenceChanges: [PaintReferenceChange] = []

        mutating func change(_ entry: PaintCacheEntry, _ kind: PaintReferenceChange.Kind) {
            paintReferenceChanges.append(.init(entry: entry, kind: kind))
        }

        func visual(
            _ id: ViewID,
            base: [ViewID: VisualLayerCache]
        ) -> VisualLayerCache? {
            #if PUBLICATION_PHASES
            diagnostics.visualLookups += 1
            #endif
            guard !visualRemovals.contains(id) else { return nil }
            return visualUpserts[id] ?? base[id]
        }

        mutating func upsertVisual(
            _ state: VisualLayerCache,
            for id: ViewID
        ) {
            visualRemovals.remove(id)
            visualUpserts[id] = state
        }

        mutating func removeVisual(
            _ id: ViewID,
            base: [ViewID: VisualLayerCache]
        ) -> VisualLayerCache? {
            guard let state = visual(id, base: base) else { return nil }
            visualUpserts[id] = nil
            visualRemovals.insert(id)
            return state
        }

        func placement(
            _ id: WindowID,
            base: [WindowID: PlacementLayerCache]
        ) -> PlacementLayerCache? {
            guard !placementRemovals.contains(id) else { return nil }
            return placementUpserts[id] ?? base[id]
        }

        mutating func upsertPlacement(
            _ state: PlacementLayerCache,
            for id: WindowID
        ) {
            placementRemovals.remove(id)
            placementUpserts[id] = state
        }

        mutating func removePlacement(
            _ id: WindowID,
            base: [WindowID: PlacementLayerCache]
        ) -> PlacementLayerCache? {
            guard let state = placement(id, base: base) else { return nil }
            placementUpserts[id] = nil
            placementRemovals.insert(id)
            return state
        }
    }

    func apply(
        cacheDelta: inout PublicationCacheDelta, traversalUpdates: [TraversalUpdate],
        metrics: inout ViewPublicationMetrics
    ) {
        for viewID in cacheDelta.visualRemovals {
            visualLayers[viewID] = nil
        }
        if visualLayers.isEmpty {
            swap(&visualLayers, &cacheDelta.visualUpserts)
        } else {
            for (viewID, state) in cacheDelta.visualUpserts {
                visualLayers[viewID] = state
            }
        }
        for placementID in cacheDelta.placementRemovals {
            placementLayers[placementID] = nil
        }
        for (placementID, state) in cacheDelta.placementUpserts {
            placementLayers[placementID] = state
        }

        func accept(_ update: TraversalUpdate, into state: inout VisualLayerCache) {
            switch update.change {
            case .descendants, .snapshot: break
            case .paint: preconditionFailure("Missing paint binding")
            case .unchangedFrame(let generation):
                state.dirtyGenerations.geometry = generation
            case .placement(let edit, let generation):
                state.layer.applyPlacement(edit.frame)
                state.frame = edit.frame
                state.dirtyGenerations.geometry = generation
            case .translation(_, let frame, _, _, let generation):
                state.frame = frame
                state.dirtyGenerations.geometry = generation
            case .bound(let entry, let revision):
                if let edit = revision.placement {
                    state.layer.applyPlacement(edit.frame)
                    state.frame = edit.frame
                    state.dirtyGenerations.geometry = revision.geometry
                }
                if let entry {
                    state.layer.applyContent(.paint(entry.content))
                    state.paint = entry
                }
                state.dirtyGenerations.content = revision.content
                state.dirtyGenerations.accessibility = revision.accessibility
            }
            state.subtreeGeneration = update.subtree
            if let children = update.children { state.childViewIDs = children }
        }

        for update in traversalUpdates {
            guard let index = visualLayers.index(forKey: update.view.id) else { continue }
            accept(update, into: &visualLayers.values[index])
            // The sink can trigger edits while accepting this transaction.
            if update.view.subtreeDirtyGenerations.latest == update.subtree {
                update.view.clearDirtyChildren()
            }
        }

        hiddenVisualLayerCount += cacheDelta.hiddenLayerCountDelta
        metrics.paintCacheKeysReconciled = applyPaintCacheDelta(cacheDelta)
        if !cacheDelta.visualRemovals.isEmpty || !cacheDelta.placementRemovals.isEmpty {
            visualLayers.trimPublicationCapacity()
            placementLayers.trimPublicationCapacity()
            trimLayerRegistry()
        }
        if !cacheDelta.paintReferenceChanges.isEmpty {
            paintCache.trimPublicationCapacity()
        }
    }
}
