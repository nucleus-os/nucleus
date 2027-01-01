package import Layers
#if canImport(Tracy)
internal import Tracy
#endif

internal import enum NucleusComposition.LayerKind

package struct ViewLayerRootPlacement: Sendable, Equatable {
    package var id: WindowID
    package var frame: Rect

    package init(id: WindowID, frame: Rect) {
        self.id = id
        self.frame = frame
    }
}

package struct ViewLayerRootPublication: ~Sendable {
    package var view: View
    package var placement: ViewLayerRootPlacement?

    package init(view: View, placement: ViewLayerRootPlacement? = nil) {
        self.view = view
        self.placement = placement
    }
}

@MainActor
package final class ViewLayerPublisher: ~Sendable {
    package let context: Context

    var rootLayer: Layer?
    var rootCreated = false
    var rootAttached = false
    var rootParentID: LayerID?
    var rootSiblingIndex: UInt32 = UInt32.max
    weak var semanticContext: UIContext?
    var visualLayers: [ViewID: VisualLayerCache] = [:]
    var placementLayers: [WindowID: PlacementLayerCache] = [:]
    var paintCache: [PaintCacheKey: PaintCacheEntry] = [:]
    var recentLabels = LabelPaints()
    var publishedRootViewIDs: [ViewID] = []
    /// The links the renderer holds, by the view that follows.
    var linkedViews: [ViewID: PublishedLinks] = [:]
    var hiddenVisualLayerCount = 0
    package private(set) var lastMetrics = ViewPublicationMetrics()

    package init(context: Context) {
        self.context = context
    }

    isolated deinit {
        do {
            try invalidate()
        } catch {
            preconditionFailure(
                "view-layer publisher teardown failed: \(error)")
        }
    }

    package func publish(
        roots: [View],
        rootParent: Layer? = nil,
        rootSiblingIndex: UInt32 = UInt32.max
    ) throws(UIError) -> [PublishedVisualContent] {
        try publish(
            roots: roots.map { ViewLayerRootPublication(view: $0) },
            rootParent: rootParent,
            rootSiblingIndex: rootSiblingIndex
        )
    }

    package func publish(
        roots: [ViewLayerRootPublication],
        rootParent: Layer? = nil,
        rootSiblingIndex: UInt32 = UInt32.max
    ) throws(UIError) -> [PublishedVisualContent] {
        precondition(
            rootParent == nil || rootParent?.context === context,
            "published root parent belongs to another visual context"
        )
        #if canImport(Tracy)
        let traceZone = Trace.beginZone("nucleus.view_layer.publish", color: Trace.Color.blue)
        defer { traceZone.end() }
        #endif

        if let firstContext = roots.first?.view.uiContext {
            precondition(
                roots.allSatisfy { $0.view.uiContext === firstContext },
                "one publication cannot mix UI contexts"
            )
            semanticContext = firstContext
        }

        // Layout and display produce pure semantic snapshots. No visual mutation
        // occurs until the commit sink accepts the journal assembled below.
        let started = ViewPublicationMetrics.measureTime ? ContinuousClock.now : nil
        let display = LayoutScheduler.run(roots: roots.map(\.view), measure: started != nil)
        #if PUBLICATION_PHASES
        PublicationPhases.end(.schedule)
        #endif

        var metrics = ViewPublicationMetrics()
        if let started {
            metrics.displayNs = display
            metrics.scheduleNs = UInt64(started.duration(to: .now) / .nanoseconds(1))
        }
        let sameRoots = publishedRootViewIDs.elementsEqual(roots.lazy.map(\.view.id))
        if sameRoots,
            canSkipPublication(
                roots: roots,
                rootParent: rootParent,
                rootSiblingIndex: rootSiblingIndex)
        {
            metrics.nodesVisited = UInt64(roots.count)
            metrics.cleanSubtreesSkipped = UInt64(roots.count)
            metrics.layersRetained = UInt64(visualLayers.count)
            metrics.layersHidden = UInt64(hiddenVisualLayerCount)
            for handle in semanticContext?.takeTransactionCompletions() ?? [] {
                handle.resolve(.completed)
            }
            lastMetrics = metrics
            publishMetrics(metrics)
            return publishedContents(for: roots)
        }

        var snapshots: [ViewLayerSnapshot] = []
        var traversalUpdates: [TraversalUpdate] = []
        var removalCandidates: Set<ViewID> = sameRoots ? [] : Set(publishedRootViewIDs)
        var structurallyPresent: Set<ViewID> = []
        var placementSnapshots: [PlacementSnapshot] = []
        var siblingReorders: [SiblingReorder] = []
        var traversalWork: [TraversalWorkItem] = []
        for (index, publication) in roots.enumerated().reversed() {
            traversalWork.append(
                TraversalWorkItem(
                    view: publication.view,
                    parentViewID: nil,
                    rootPlacementID: publication.placement?.id,
                    siblingIndex: publication.placement == nil
                        ? UInt32(clamping: index)
                        : 0,
                    hierarchy: .compare))
        }
        placementSnapshots.reserveCapacity(roots.count)
        for (index, publication) in roots.enumerated() {
            guard let placement = publication.placement else { continue }
            placementSnapshots.append(
                PlacementSnapshot(
                    id: placement.id,
                    frame: placement.frame.canonicalized,
                    siblingIndex: UInt32(clamping: index)
                ))
        }
        appendDirtyViewTrees(
            work: &traversalWork,
            siblingReorders: &siblingReorders,
            snapshots: &snapshots,
            traversalUpdates: &traversalUpdates,
            removalCandidates: &removalCandidates,
            structurallyPresent: &structurallyPresent,
            metrics: &metrics)
        if !removalCandidates.isEmpty {
            structurallyPresent.formUnion(roots.lazy.map(\.view.id))
        }
        let removedViewIDs = removedCachedSubtrees(
            rootedAt: removalCandidates, keeping: structurallyPresent)
        #if PUBLICATION_PHASES
        PublicationPhases.end(.traversal)
        #endif
        #if canImport(Tracy)
        Trace.plot("swift.nucleus.view_layer.snapshots", UInt64(snapshots.count))
        #endif

        try publish(
            snapshots: snapshots,
            siblingReorders: siblingReorders,
            placements: placementSnapshots,
            removedViewIDs: removedViewIDs,
            traversalUpdates: &traversalUpdates,
            rootParent: rootParent,
            rootSiblingIndex: rootSiblingIndex,
            metrics: &metrics
        )
        for snapshot in snapshots {
            if let generation = visualLayers[snapshot.viewID]?.animationGeneration {
                snapshot.view.markAnimationRequestsPublished(through: generation)
            }
        }
        if !sameRoots { publishedRootViewIDs = roots.map(\.view.id) }
        metrics.layersRetained = UInt64(visualLayers.count)
        metrics.layersHidden = UInt64(hiddenVisualLayerCount)
        if let started {
            metrics.publicationNs = UInt64(started.duration(to: .now) / .nanoseconds(1))
        }
        lastMetrics = metrics
        publishMetrics(metrics)

        return publishedContents(for: roots)
    }

    func publishedContents(
        for roots: [ViewLayerRootPublication]
    ) -> [PublishedVisualContent] {
        roots.enumerated().compactMap { index, publication in
            guard let state = visualLayers[publication.view.id] else { return nil }
            let rootLayerID =
                publication.placement.flatMap {
                    placementLayers[$0.id]?.layer.id.rawValue
                } ?? state.layer.id.rawValue
            return PublishedVisualContent(
                id: publication.placement?.id.rawValue ?? publication.view.id.rawValue,
                rootLayerID: rootLayerID,
                orderIndex: UInt32(clamping: index),
                visible: !publication.view.isHidden
            )
        }
    }

    private func canSkipPublication(
        roots: [ViewLayerRootPublication],
        rootParent: Layer?,
        rootSiblingIndex: UInt32
    ) -> Bool {
        guard rootCreated,
            rootAttached,
            rootParentID == rootParent?.id,
            self.rootSiblingIndex == rootSiblingIndex,
            placementLayers.count
                == roots.lazy.filter({ $0.placement != nil }).count
        else {
            return false
        }
        for (index, publication) in roots.enumerated() {
            let view = publication.view
            guard let state = visualLayers[view.id],
                state.parentViewID == nil,
                state.rootPlacementID == publication.placement?.id,
                state.siblingIndex
                    == (publication.placement == nil
                        ? UInt32(clamping: index)
                        : 0),
                state.dirtyGenerations == view.dirtyGenerations,
                state.subtreeGeneration == view.subtreeDirtyGenerations.latest
            else {
                return false
            }
            if let placement = publication.placement {
                guard let placementState = placementLayers[placement.id],
                    placementState.siblingIndex
                        == UInt32(clamping: index),
                    placementState.frame == placement.frame.canonicalized
                else {
                    return false
                }
            }
        }
        return true
    }

    package func visualLayer(for view: View) -> Layer? {
        visualLayers[view.id]?.layer
    }

    package func placementLayer(for window: Window) -> Layer? {
        placementLayers[window.id]?.layer
    }

    package var publishedRootLayer: Layer? {
        rootCreated && rootAttached ? rootLayer : nil
    }

    package var retainedPaintRegistrationCount: Int {
        paintCache.count
    }

    package var publishedVisualLayerCount: Int {
        visualLayers.count
    }

    package func invalidate() throws(UIError) {
        guard rootCreated, let rootLayer else {
            visualLayers.removeAll()
            placementLayers.removeAll()
            linkedViews.removeAll()
            paintCache.removeAll()
            recentLabels = LabelPaints()
            publishedRootViewIDs.removeAll()
            hiddenVisualLayerCount = 0
            lastMetrics = ViewPublicationMetrics()
            return
        }

        var transaction = LayerTransaction(context: context)
        let orderedViewIDs = removalOrder(for: visualLayers.keys)
        for viewID in orderedViewIDs {
            if let state = visualLayers[viewID] {
                transaction.mutations.append(.removed(state.layer.id))
            }
        }
        for placement in placementLayers.values {
            transaction.mutations.append(.removed(placement.layer.id))
        }
        transaction.mutations.append(.removed(rootLayer.id))

        do {
            try transaction.commit(.publication)
            applyAcceptedMutations(transaction.mutations)
            trimLayerRegistry()
            visualLayers.removeAll()
            placementLayers.removeAll()
            linkedViews.removeAll()
            paintCache.removeAll()
            recentLabels = LabelPaints()
            self.rootLayer = nil
            rootCreated = false
            rootAttached = false
            rootParentID = nil
            rootSiblingIndex = UInt32.max
            publishedRootViewIDs.removeAll()
            hiddenVisualLayerCount = 0
            lastMetrics = ViewPublicationMetrics()
        } catch let error {
            transaction.abort()
            throw UIError(error)
        }
    }

    func publish(
        snapshots: [ViewLayerSnapshot],
        siblingReorders: [SiblingReorder],
        placements: [PlacementSnapshot],
        removedViewIDs: [ViewID],
        traversalUpdates: inout [TraversalUpdate],
        rootParent: Layer?,
        rootSiblingIndex: UInt32,
        metrics: inout ViewPublicationMetrics
    ) throws(UIError) {
        var transaction = LayerTransaction(context: context)
        var cacheDelta = PublicationCacheDelta()
        cacheDelta.visualUpserts.reserveCapacity(snapshots.count)
        if visualLayers.isEmpty {
            // Each new visual needs both a creation and an insertion.
            transaction.mutations.reserveCapacity(2 * snapshots.count)
        }
        var newLayerIDs: [LayerID] = []
        var didMutate = false
        let transactionCompletionHandles =
            semanticContext?.takeTransactionCompletions() ?? []
        var transactionCompletionToken: PresentationCompletionToken?

        let root = ensureRootLayer()
        if !rootCreated {
            transaction.mutations.append(.created(root.id, root.descriptor))
            didMutate = true
        }
        if !rootAttached || rootParentID != rootParent?.id
            || self.rootSiblingIndex != rootSiblingIndex
        {
            transaction.mutations.append(
                .inserted(
                    layer: root.id,
                    parent: rootParent?.id,
                    index: rootSiblingIndex
                ))
            didMutate = true
        }

        // Pass 1: create every missing placement and view layer. The transaction batch has a
        // complete create set before any hierarchy or property record.
        for placement in placements
        where cacheDelta.placement(placement.id, base: placementLayers) == nil {
            let descriptor = LayerDescriptor(
                kind: .container,
                frame: placement.frame,
                opacity: 1
            )
            let layer = context.makeLayer(descriptor)
            newLayerIDs.append(layer.id)
            transaction.mutations.append(.created(layer.id, descriptor))
            cacheDelta.upsertPlacement(
                PlacementLayerCache(
                    layer: layer,
                    frame: placement.frame,
                    siblingIndex: UInt32.max
                ), for: placement.id)
            didMutate = true
        }

        for snapshot in snapshots
        where cacheDelta.visual(snapshot.viewID, base: visualLayers) == nil {
            let initialFrame = snapshot.creationFrame ?? snapshot.frame
            let initialOpacity = snapshot.creationOpacity ?? snapshot.opacity
            let initialBackdrop =
                snapshot.layerKind == .backdrop
                ? snapshot.backdropMaterial
                : .none
            let descriptor = LayerDescriptor(
                kind: snapshot.layerKind,
                role: snapshot.role,
                frame: initialFrame,
                opacity: initialOpacity,
                isHidden: snapshot.isHidden,
                backdropMaterial: initialBackdrop,
                backdropGroupID: snapshot.backdropGroup.rawValue
            )
            let layer = context.makeLayer(descriptor)
            newLayerIDs.append(layer.id)
            transaction.mutations.append(.created(layer.id, descriptor))
            cacheDelta.upsertVisual(
                VisualLayerCache(
                    layer: layer,
                    parentViewID: nil,
                    rootPlacementID: nil,
                    siblingIndex: UInt32.max,
                    frame: initialFrame,
                    opacity: initialOpacity,
                    isHidden: snapshot.isHidden,
                    boundsOrigin: .zero,
                    clipsToBounds: false,
                    transform: .identity,
                    cornerRadius: .zero,
                    shadow: nil,
                    backdropGroup: .none,
                    backdropMaterial: snapshot.layerKind == .backdrop ? initialBackdrop : nil,
                    paint: nil,
                    external: nil,
                    animationGeneration: 0,
                    dirtyGenerations: ViewDirtyGenerations(),
                    subtreeGeneration: 0,
                    childViewIDs: []
                ), for: snapshot.viewID)
            if snapshot.isHidden {
                cacheDelta.hiddenLayerCountDelta += 1
            }
            didMutate = true
            metrics.layersCreated &+= 1
        }

        // Pass 2: establish or change hierarchy after every referenced layer
        // has a create record.
        for placement in placements {
            guard
                var state = cacheDelta.placement(
                    placement.id,
                    base: placementLayers
                )
            else { continue }
            if state.siblingIndex != placement.siblingIndex {
                transaction.mutations.append(
                    .inserted(
                        layer: state.layer.id,
                        parent: root.id,
                        index: placement.siblingIndex
                    ))
                state.siblingIndex = placement.siblingIndex
                cacheDelta.upsertPlacement(state, for: placement.id)
                didMutate = true
            }
        }

        for reorder in siblingReorders {
            for (index, viewID) in reorder.desired.enumerated() {
                guard
                    var state = cacheDelta.visual(
                        viewID,
                        base: visualLayers
                    )
                else { continue }
                state.siblingIndex = UInt32(clamping: index)
                cacheDelta.upsertVisual(state, for: viewID)
            }
            for move in reorder.moves {
                guard
                    let state = cacheDelta.visual(
                        move.viewID,
                        base: visualLayers
                    )
                else { continue }
                transaction.mutations.append(
                    .inserted(
                        layer: state.layer.id,
                        parent: reorder.parentLayer.id,
                        index: move.index
                    ))
                didMutate = true
                metrics.layersReparented &+= 1
            }
        }

        for snapshot in snapshots {
            guard
                var state = cacheDelta.visual(
                    snapshot.viewID,
                    base: visualLayers
                )
            else { continue }
            if state.parentViewID != snapshot.parentViewID
                || state.rootPlacementID != snapshot.rootPlacementID
                || state.siblingIndex != snapshot.siblingIndex
            {
                let parent =
                    snapshot.parentViewID.flatMap {
                        cacheDelta.visual($0, base: visualLayers)?.layer
                    } ?? snapshot.rootPlacementID.flatMap {
                        cacheDelta.placement($0, base: placementLayers)?.layer
                    } ?? root
                transaction.mutations.append(
                    .inserted(
                        layer: state.layer.id,
                        parent: parent.id,
                        index: snapshot.siblingIndex
                    ))
                state.parentViewID = snapshot.parentViewID
                state.rootPlacementID = snapshot.rootPlacementID
                state.siblingIndex = snapshot.siblingIndex
                cacheDelta.upsertVisual(state, for: snapshot.viewID)
                didMutate = true
                metrics.layersReparented &+= 1
            }
        }

        do {
            // Pass 3: sparse property/content changes and semantic animation
            // requests target a now-created, now-inserted visual layer.
            transaction.placements.reserveCapacity(Int(metrics.placementsAuthored))
            if newLayerIDs.isEmpty, metrics.dirtyGeometry > metrics.placementsAuthored {
                transaction.reservePropertyUpdates(
                    Int(metrics.dirtyGeometry - metrics.placementsAuthored))
            }
            for placement in placements {
                guard
                    var state = cacheDelta.placement(
                        placement.id,
                        base: placementLayers
                    )
                else { continue }
                if state.frame != placement.frame {
                    transaction.mutations.append(
                        .properties(
                            layer: state.layer.id,
                            LayerPropertyUpdate.decomposedFrame(placement.frame)
                        ))
                    state.frame = placement.frame
                    cacheDelta.upsertPlacement(state, for: placement.id)
                    didMutate = true
                }
            }

            #if PUBLICATION_PHASES
            PublicationPhases.end(.topology)
            #endif
            let replacements = max(0, Int(metrics.dirtyContent) - snapshots.count)
            transaction.paintReplacements.reserveCapacity(replacements)
            cacheDelta.paintReferenceChanges.reserveCapacity(2 * replacements)
            for position in traversalUpdates.indices {
                let entry = traversalUpdates[position]
                let snapshot: ViewLayerSnapshot
                switch entry.change {
                case .descendants, .unchangedFrame: continue
                case .bound: preconditionFailure("Paint already staged")
                case .paint(let layer, let previous, let recording, let damage, let revision):
                    if let edit = revision.placement {
                        transaction.placements.append(edit)
                        didMutate = true
                        metrics.propertyUpdates &+= 1
                    }
                    if recording == previous.key.recording {
                        traversalUpdates[position].change = .bound(nil, revision)
                        continue
                    }
                    let size = recording.anchoredLayout?.inkExtent ?? entry.view.frame.size
                    let paint = try bind(
                        recording, width: Float(size.width), height: Float(size.height),
                        replacing: previous, editedLabel: entry.view is Label,
                        cacheDelta: &cacheDelta, metrics: &metrics)
                    transaction.paintReplacements.append(
                        .init(layer: layer, paint: paint.content, damage: damage))
                    traversalUpdates[position].change = .bound(paint, revision)
                    didMutate = true
                    metrics.paintReplacements &+= 1
                    if damage != nil {
                        metrics.localizedPaintUpdates &+= 1
                        metrics.damageRegions &+= 1
                    } else {
                        metrics.fullPaintUpdates &+= 1
                    }
                    #if PUBLICATION_PHASES
                    PublicationPhases.end(.content)
                    #endif
                    continue
                case .placement(let edit, _):
                    transaction.placements.append(edit)
                    didMutate = true
                    metrics.propertyUpdates &+= 1
                    continue
                case .translation(let layer, let frame, let clipped, let policy, _):
                    let update = geometryUpdate(frame: frame, clipped: clipped, policy: policy)
                    transaction.mutations.append(.properties(layer: layer, update))
                    didMutate = true
                    metrics.propertyUpdates &+= 1
                    #if PUBLICATION_PHASES
                    PublicationPhases.end(.properties)
                    #endif
                    continue
                case .snapshot(let index):
                    snapshot = snapshots[index]
                }
                guard
                    var state = cacheDelta.visual(
                        snapshot.viewID,
                        base: visualLayers
                    )
                else { continue }
                let wasHidden = state.isHidden
                let layer = state.layer.id
                publishProperties(for: snapshot, state: &state) { update in
                    transaction.mutations.append(.properties(layer: layer, update))
                    didMutate = true
                    metrics.propertyUpdates &+= 1
                }
                #if PUBLICATION_PHASES
                PublicationPhases.end(.properties)
                #endif
                if snapshot.external != nil || state.external != nil {
                    publishExternal(
                        snapshot: snapshot,
                        state: &state,
                        transaction: &transaction,
                        cacheDelta: &cacheDelta,
                        didMutate: &didMutate)
                } else {
                    try publishPaint(
                        snapshot: snapshot,
                        state: &state,
                        transaction: &transaction,
                        cacheDelta: &cacheDelta,
                        didMutate: &didMutate,
                        metrics: &metrics
                    )
                }
                if state.isHidden != wasHidden {
                    cacheDelta.hiddenLayerCountDelta +=
                        state.isHidden ? 1 : -1
                }
                #if PUBLICATION_PHASES
                PublicationPhases.end(.content)
                #endif
                publishAnimations(
                    snapshot: snapshot,
                    state: &state,
                    transaction: &transaction,
                    didMutate: &didMutate,
                    metrics: &metrics
                )
                #if PUBLICATION_PHASES
                PublicationPhases.end(.animations)
                #endif
                state.dirtyGenerations = snapshot.dirtyGenerations
                cacheDelta.upsertVisual(state, for: snapshot.viewID)
                #if PUBLICATION_PHASES
                PublicationPhases.end(.stageCache)
                #endif
            }

            // Pass 4: remove absent descendants deepest-first. This avoids a
            // parent removal implicitly erasing a child before its one explicit
            // removal record is applied.
            for viewID in removedViewIDs {
                guard
                    let state = cacheDelta.removeVisual(
                        viewID,
                        base: visualLayers
                    )
                else { continue }
                if state.isHidden {
                    cacheDelta.hiddenLayerCountDelta -= 1
                }
                stagePaintReferenceRemoval(
                    for: state,
                    cacheDelta: &cacheDelta)
                transaction.mutations.append(.removed(state.layer.id))
                didMutate = true
                metrics.layersRemoved &+= 1
            }

            let seenPlacements = Set(placements.map(\.id))
            for placementID in placementLayers.keys
            where !seenPlacements.contains(placementID) {
                guard
                    let state = cacheDelta.removePlacement(
                        placementID,
                        base: placementLayers
                    )
                else { continue }
                transaction.mutations.append(.removed(state.layer.id))
                didMutate = true
            }

            let mutationCount = transaction.mutations.count
            let links = publishLinks(
                snapshots: snapshots,
                layersChanged: !newLayerIDs.isEmpty || !removedViewIDs.isEmpty,
                cacheDelta: cacheDelta,
                transaction: &transaction)
            if transaction.mutations.count != mutationCount { didMutate = true }

            let upserts = cacheDelta.visualUpserts
            let additional =
                upserts.isEmpty
                ? traversalUpdates.count
                : traversalUpdates.count { upserts.index(forKey: $0.view.id) == nil }
            metrics.cacheUpserts = UInt64(
                upserts.count + cacheDelta.placementUpserts.count + additional)
            metrics.cacheRemovals = UInt64(
                cacheDelta.visualRemovals.count
                    + cacheDelta.placementRemovals.count)

            guard didMutate else {
                transaction.abort()
                apply(
                    cacheDelta: &cacheDelta, traversalUpdates: traversalUpdates, metrics: &metrics)
                linkedViews = links
                for handle in transactionCompletionHandles {
                    handle.resolve(.completed)
                }
                return
            }

            transactionCompletionToken = bindTransactionCompletions(
                transactionCompletionHandles,
                to: &transaction)
            #if PUBLICATION_PHASES
            PublicationPhases.end(.completion)
            metrics.stagedLookups = cacheDelta.diagnostics.visualLookups
            metrics.retainedCacheCapacity = visualLayers.capacity
            #endif
            metrics.stagedBytes =
                snapshots.count * MemoryLayout<ViewLayerSnapshot>.stride
                + traversalUpdates.count * MemoryLayout<TraversalUpdate>.stride
                + cacheDelta.visualUpserts.count * MemoryLayout<VisualLayerCache>.stride
                + transaction.mutations.count * MemoryLayout<LayerMutation>.stride
                + transaction.placements.count * MemoryLayout<LayerPlacement>.stride
                + transaction.paintReplacements.count * MemoryLayout<LayerPaintReplacement>.stride

            try transaction.commit(.publication)
            metrics.commits &+= 1
            applyAcceptedMutations(transaction.mutations)
            #if PUBLICATION_PHASES
            PublicationPhases.end(.accepted)
            #endif
            apply(cacheDelta: &cacheDelta, traversalUpdates: traversalUpdates, metrics: &metrics)
            #if PUBLICATION_PHASES
            PublicationPhases.end(.cache)
            #endif
            linkedViews = links
            rootCreated = true
            rootAttached = true
            rootParentID = rootParent?.id
            self.rootSiblingIndex = rootSiblingIndex
        } catch let error {
            transaction.abort()
            for id in newLayerIDs {
                context.layers.removeValue(forKey: id)
            }
            discardUnacceptedRootIfNeeded()
            if !newLayerIDs.isEmpty { trimLayerRegistry() }
            resolveRejectedCompletions(
                snapshots: snapshots,
                transactionToken: transactionCompletionToken,
                handles: transactionCompletionHandles)
            throw UIError(error)
        }
    }

}
