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
        var subtreeDirtyGenerations: ViewDirtyGenerations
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
        var paintInsertions: [PaintCacheKey: PaintCacheEntry] = [:]
        var paintReferenceChanges: [ObjectIdentifier: PaintReferenceChange] = [:]

        mutating func change(_ entry: PaintCacheEntry, by delta: Int, edited: Bool = false) {
            let id = ObjectIdentifier(entry)
            var change = paintReferenceChanges[id] ?? PaintReferenceChange(entry: entry)
            change.delta += delta
            change.edited = change.edited || edited
            paintReferenceChanges[id] = change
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

    func apply(cacheDelta: inout PublicationCacheDelta, traversalUpdates: [TraversalUpdate]) {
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

        for update in traversalUpdates {
            guard let index = visualLayers.index(forKey: update.view.id) else { continue }
            if case .translation(_, let frame, _, _) = update.change {
                visualLayers.values[index].frame = frame
            } else if case .bound(let entry) = update.change {
                visualLayers.values[index].layer.applyContent(.paint(entry.content))
                visualLayers.values[index].paint = entry
            }
            visualLayers.values[index].dirtyGenerations = update.dirty
            visualLayers.values[index].subtreeDirtyGenerations = update.subtree
            if let children = update.children {
                visualLayers.values[index].childViewIDs = children
            }
            // The sink can trigger edits while accepting this transaction.
            if update.view.subtreeDirtyGenerations == update.subtree {
                update.view.clearDirtyChildren()
            }
        }

        hiddenVisualLayerCount += cacheDelta.hiddenLayerCountDelta
        applyPaintCacheDelta(cacheDelta)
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
