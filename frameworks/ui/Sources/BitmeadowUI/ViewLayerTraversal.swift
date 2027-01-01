internal import Layers

internal import enum BitmeadowComposition.LayerAnimationKeyPath
internal import struct BitmeadowGeometry.Rect

extension ViewLayerPublisher {
    struct ViewLayerSnapshot {
        var view: View
        var viewID: ViewID
        var parentViewID: ViewID?
        var rootPlacementID: WindowID?
        var siblingIndex: UInt32
        var frame: Rect
        var opacity: Double
        var isHidden: Bool
        var boundsOrigin: Point
        var clipsToBounds: Bool
        var transform: Transform
        var cornerRadius: CornerRadius
        var shadow: Shadow?
        var layerKind: LayerKind
        var backdropMaterial: BackdropMaterial
        var paintKey: PaintAppearance
        var paintDamage: Rect?
        var external: ExternalLayerFrame?
        var role: LayerRole
        var backdropGroup: BackdropGroup
        var actionPolicies: [ViewDirtyDomain: ActionPolicy]
        var dirtyGenerations: ViewDirtyGenerations
        var creationFrame: Rect?
        var creationOpacity: Double?
        var animationRequests: [ViewAnimationRequest]
    }

    struct PlacementSnapshot: Sendable, Equatable {
        var id: WindowID
        var frame: GeometryRect
        var siblingIndex: UInt32
    }

    struct TraversalUpdate {
        /// Capture only what this operation can acknowledge. The sink
        /// can write newer values before accepting the transaction.
        struct PaintRevision {
            let content: UInt64
            let accessibility: UInt64
            let geometry: UInt64
            let placement: LayerPlacement?
        }

        enum Change {
            case descendants
            case snapshot(Int)
            case paint(LayerID, PaintCacheEntry, PaintAppearance, Rect?, PaintRevision)
            case bound(PaintCacheEntry?, PaintRevision)
            case unchangedFrame(UInt64)
            case placement(LayerPlacement, generation: UInt64)
            case translation(
                layer: LayerID, frame: GeometryRect, clipped: Bool, policy: ActionPolicy,
                generation: UInt64)
        }

        var view: View
        var subtree: UInt64
        var children: [ViewID]?
        var change: Change = .descendants
    }

    private func isolatedChange(of view: View, from state: borrowing VisualLayerCache)
        -> TraversalUpdate.Change?
    {
        guard state.external == nil, view.externalLayerFrame == nil,
            view.semanticLayerKind != .backdrop,
            view.animations?.requests.isEmpty != false,
            view.propertyLinks.isEmpty
        else { return nil }
        var previous = state.dirtyGenerations
        if previous.content != view.dirtyGenerations.content {
            let base = previous.content
            previous.content = view.dirtyGenerations.content
            previous.accessibility = view.dirtyGenerations.accessibility
            let moved = previous.geometry != view.dirtyGenerations.geometry
            previous.geometry = view.dirtyGenerations.geometry
            guard previous == view.dirtyGenerations, let old = state.paint,
                !view.cachedAppearance.recording.isEmpty
            else { return nil }
            let frame = view.frame.canonicalized
            var placement: LayerPlacement?
            if moved {
                // A different cut can replace ink and move the same cell.
                // Both writes are independent, accepted by one transaction.
                guard old.key.recording.anchorsText, view.cachedAppearance.recording.anchorsText,
                    view.layerPresentation.actionPolicy == .none,
                    (view.storedMutationActionPolicies[.geometry] ?? ActionPolicy.none)
                        == ActionPolicy.none
                else { return nil }
                placement = LayerPlacement(
                    layer: state.layer.id, frame: frame, clipped: state.clipsToBounds)
            } else if frame != state.frame {
                return nil
            }
            return .paint(
                state.layer.id, old, view.paintKey,
                moved ? nil : paintDamage(view, from: base),
                .init(
                    content: previous.content, accessibility: previous.accessibility,
                    geometry: previous.geometry, placement: placement))
        }
        previous.geometry = view.dirtyGenerations.geometry
        guard previous == view.dirtyGenerations else { return nil }
        // An arrangement override can hold or replace a proposed frame.
        let frame = view.frame.canonicalized
        guard frame != state.frame else { return .unchangedFrame(previous.geometry) }
        let override = view.layerPresentation.actionPolicy
        let policy =
            override == .none
            ? view.storedMutationActionPolicies[.geometry] ?? .none : override
        // A clean anchored drawing already proved fit during display.
        // The accepted paint and the current content generation agree.
        if policy == .none, state.paint?.key.recording.anchorsText == true {
            return .placement(
                LayerPlacement(layer: state.layer.id, frame: frame, clipped: state.clipsToBounds),
                generation: previous.geometry)
        }
        guard frame.size == state.frame.size else { return nil }
        return .translation(
            layer: state.layer.id, frame: frame, clipped: state.clipsToBounds,
            policy: policy, generation: previous.geometry)
    }

    struct SiblingReorder {
        let parentLayer: Layer
        let desired: [ViewID]
        let moves: [(viewID: ViewID, index: UInt32)]
    }

    struct TraversalWorkItem {
        enum Hierarchy {
            case compare, rebuild, reordered
        }

        var view: View
        var parentViewID: ViewID?
        var rootPlacementID: WindowID?
        var siblingIndex: UInt32
        var hierarchy: Hierarchy

        func matches(_ state: borrowing VisualLayerCache) -> Bool {
            guard hierarchy != .rebuild, state.parentViewID == parentViewID,
                state.rootPlacementID == rootPlacementID
            else { return false }
            if hierarchy == .reordered { return true }
            return state.siblingIndex == siblingIndex
        }
    }

    func appendDirtyViewTrees(
        work: inout [TraversalWorkItem],
        siblingReorders: inout [SiblingReorder],
        snapshots: inout [ViewLayerSnapshot],
        traversalUpdates: inout [TraversalUpdate],
        removalCandidates: inout Set<ViewID>,
        structurallyPresent: inout Set<ViewID>,
        metrics: inout ViewPublicationMetrics
    ) {
        var dirtyChildren: [Int] = []
        while let item = work.popLast() {
            let view = item.view
            metrics.nodesVisited &+= 1
            // Read the retained fields in place. Only a structural edit needs
            // to carry the old children across snapshot creation.
            let index = visualLayers.index(forKey: view.id)
            let previous = index.map { visualLayers.values[$0].dirtyGenerations }
            let hierarchyChanged = index.map { !item.matches(visualLayers.values[$0]) } ?? true
            let ownChanged = previous != view.dirtyGenerations
            let subtree = view.subtreeDirtyGenerations.latest
            let subtreeChanged = index.map { visualLayers.values[$0].subtreeGeneration } != subtree

            guard hierarchyChanged || ownChanged || subtreeChanged
            else {
                metrics.cleanSubtreesSkipped &+= 1
                continue
            }

            let structureChanged = previous?.structure != view.dirtyGenerations.structure
            let state = structureChanged ? index.map { visualLayers.values[$0] } : nil
            let childIDs: [ViewID]?
            if structureChanged {
                let ids = view.childViews.map(\.id)
                childIDs = ids
                if let oldChildren = state?.childViewIDs, !oldChildren.isEmpty {
                    removalCandidates.formUnion(Set(oldChildren).subtracting(ids))
                }
                structurallyPresent.formUnion(ids)
            } else {
                childIDs = nil
            }

            var update = TraversalUpdate(view: view, subtree: subtree, children: childIDs)
            if ownChanged, !hierarchyChanged, item.hierarchy == .compare,
                let index, let change = isolatedChange(of: view, from: visualLayers.values[index])
            {
                if case .paint(_, _, _, _, let revision) = change {
                    if revision.placement != nil {
                        metrics.dirtyGeometry &+= 1
                        metrics.placementsAuthored &+= 1
                    }
                    metrics.dirtyContent &+= 1
                    if previous?.accessibility != view.dirtyGenerations.accessibility {
                        metrics.dirtyAccessibility &+= 1
                    }
                } else {
                    metrics.dirtyGeometry &+= 1
                }
                update.change = change
                if case .translation = change { metrics.translationsAuthored &+= 1 }
                if case .placement = change { metrics.placementsAuthored &+= 1 }
            } else if hierarchyChanged || ownChanged {
                recordDirtyDomains(
                    previous: previous,
                    current: view.dirtyGenerations,
                    metrics: &metrics)
                #if PUBLICATION_PHASES
                PublicationPhases.end(.traversal)
                #endif
                update.change = .snapshot(snapshots.count)
                snapshots.append(
                    makeSnapshot(
                        view,
                        acceptedContent: previous?.content,
                        parentViewID: item.parentViewID,
                        rootPlacementID: item.rootPlacementID,
                        siblingIndex: item.siblingIndex))
                metrics.snapshotsAuthored &+= 1
                #if PUBLICATION_PHASES
                PublicationPhases.end(.snapshot)
                #endif
            }

            traversalUpdates.append(update)

            if let childIDs {
                // A pure permutation updates every index in the commit delta.
                // Still visit each child for independent property and subtree edits.
                var hierarchy = TraversalWorkItem.Hierarchy.rebuild
                if let state,
                    let moves = retainedSiblingReorderMoves(from: state.childViewIDs, to: childIDs),
                    childIDs.allSatisfy({ id in
                        guard let child = visualLayers[id] else { return false }
                        return child.parentViewID == view.id && child.rootPlacementID == nil
                    })
                {
                    siblingReorders.append(
                        SiblingReorder(parentLayer: state.layer, desired: childIDs, moves: moves))
                    hierarchy = .reordered
                }
                for index in view.childViews.indices.reversed() {
                    work.append(
                        TraversalWorkItem(
                            view: view.childViews[index],
                            parentViewID: view.id,
                            rootPlacementID: nil,
                            siblingIndex: UInt32(clamping: index),
                            hierarchy: hierarchy))
                }
                continue
            }

            let pending = view.pendingChildCapacity
            guard pending != 0 else { continue }
            let queued = work.count + pending
            if queued > work.capacity {
                work.reserveCapacity(max(queued, work.capacity * 2))
            }
            let entries = traversalUpdates.count + queued
            if entries > traversalUpdates.capacity {
                traversalUpdates.reserveCapacity(max(entries, traversalUpdates.capacity * 2))
            }
            view.visitDirtyChildren(scratch: &dirtyChildren) { index, child in
                work.append(
                    TraversalWorkItem(
                        view: child,
                        parentViewID: view.id,
                        rootPlacementID: nil,
                        siblingIndex: UInt32(clamping: index),
                        hierarchy: .compare))
            }
        }
    }

    // A rejected or skipped recording can leave this publisher more
    // than one paint behind. The last delta only covers one step.
    private func paintDamage(_ view: View, from acceptedContent: UInt64?) -> Rect? {
        guard let damage = view.cachedPaintDamage, acceptedContent == view.paintDamageBase,
            view.cachedRecording.supportsLocalizedDamage
        else { return nil }
        return damage.canonicalized
    }

    func makeSnapshot(
        _ view: View,
        acceptedContent: UInt64?,
        parentViewID: ViewID?,
        rootPlacementID: WindowID?,
        siblingIndex: UInt32
    ) -> ViewLayerSnapshot {
        let presentation = view.layerPresentation
        let frame = view.frame
        let backdropMaterial =
            view.properties.backdropMaterial ?? view.semanticBackdropMaterial
        let requests = view.animations?.requests.values.sorted {
            if $0.generation != $1.generation {
                return $0.generation < $1.generation
            }
            return animationKeyPathOrder(animationKeyPath(of: $0))
                < animationKeyPathOrder(animationKeyPath(of: $1))
        }

        return ViewLayerSnapshot(
            view: view,
            viewID: view.id,
            parentViewID: parentViewID,
            rootPlacementID: rootPlacementID,
            siblingIndex: siblingIndex,
            frame: frame.canonicalized,
            opacity: view.alphaValue,
            isHidden: view.isHidden,
            boundsOrigin: view.boundsOrigin,
            clipsToBounds: view.clipsToBounds,
            transform: view.transform,
            cornerRadius: view.cornerRadius,
            shadow: view.shadow == .none ? nil : view.shadow,
            layerKind: view.semanticLayerKind,
            backdropMaterial: backdropMaterial,
            paintKey: view.paintKey,
            paintDamage: paintDamage(view, from: acceptedContent),
            external: view.externalLayerFrame,
            role: presentation.role,
            backdropGroup: presentation.backdropGroup,
            actionPolicies: presentation.actionPolicy == .none
                ? view.storedMutationActionPolicies
                : Dictionary(
                    uniqueKeysWithValues: ViewDirtyDomain.allCases.map {
                        ($0, presentation.actionPolicy)
                    }),
            dirtyGenerations: view.dirtyGenerations,
            creationFrame: presentation.creationFrame?.canonicalized,
            creationOpacity: presentation.creationOpacity,
            animationRequests: requests ?? [])
    }

    func recordDirtyDomains(
        previous: ViewDirtyGenerations?,
        current: ViewDirtyGenerations,
        metrics: inout ViewPublicationMetrics
    ) {
        for domain in ViewDirtyDomain.allCases {
            let changed =
                previous.map {
                    $0[domain] != current[domain]
                } ?? (current[domain] != 0)
            guard changed else { continue }
            switch domain {
            case .structure:
                metrics.dirtyStructure &+= 1
            case .geometry:
                metrics.dirtyGeometry &+= 1
            case .visibility:
                metrics.dirtyVisibility &+= 1
            case .style:
                metrics.dirtyStyle &+= 1
            case .content:
                metrics.dirtyContent &+= 1
            case .transform:
                metrics.dirtyTransform &+= 1
            case .scrolling:
                metrics.dirtyScrolling &+= 1
            case .accessibility:
                metrics.dirtyAccessibility &+= 1
            case .animation:
                metrics.dirtyAnimation &+= 1
            }
        }
    }

    func removedCachedSubtrees(
        rootedAt roots: Set<ViewID>,
        keeping present: Set<ViewID>
    ) -> [ViewID] {
        guard !roots.isEmpty else { return [] }
        var removed = Set<ViewID>()
        var pending = Array(roots)
        while let viewID = pending.popLast() {
            // A surviving branch may have moved out of a removed ancestor.
            // Its own structural edits contribute separate removal candidates.
            guard !present.contains(viewID), removed.insert(viewID).inserted else { continue }
            pending.append(
                contentsOf: visualLayers[viewID]?.childViewIDs ?? [])
        }
        guard !removed.isEmpty else { return [] }
        return removalOrder(for: removed)
    }

    func removalOrder<S: Sequence>(
        for viewIDs: S
    ) -> [ViewID] where S.Element == ViewID {
        let requested = Set(viewIDs)
        var preorder: [ViewID] = []
        preorder.reserveCapacity(visualLayers.count)
        var work = Array(publishedRootViewIDs.reversed())
        while let viewID = work.popLast() {
            guard let state = visualLayers[viewID] else { continue }
            preorder.append(viewID)
            for childID in state.childViewIDs.reversed() {
                work.append(childID)
            }
        }
        precondition(
            preorder.count == visualLayers.count,
            "published view cache is not one tree rooted at its published roots")
        return preorder.reversed().filter(requested.contains)
    }

    func retainedSiblingReorderMoves(
        from old: [ViewID],
        to desired: [ViewID]
    ) -> [(viewID: ViewID, index: UInt32)]? {
        guard old.count == desired.count,
            Set(old) == Set(desired),
            old != desired
        else {
            return nil
        }

        var oldIndices: [ViewID: Int] = [:]
        oldIndices.reserveCapacity(old.count)
        for (index, viewID) in old.enumerated() {
            oldIndices[viewID] = index
        }
        let sequence = desired.compactMap { oldIndices[$0] }
        precondition(sequence.count == desired.count)

        var tailValues: [Int] = []
        var tailPositions: [Int] = []
        var predecessors = Array(repeating: -1, count: sequence.count)
        tailValues.reserveCapacity(sequence.count)
        tailPositions.reserveCapacity(sequence.count)
        for (position, value) in sequence.enumerated() {
            var lower = 0
            var upper = tailValues.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if tailValues[middle] < value {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            if lower > 0 {
                predecessors[position] = tailPositions[lower - 1]
            }
            if lower == tailValues.count {
                tailValues.append(value)
                tailPositions.append(position)
            } else {
                tailValues[lower] = value
                tailPositions[lower] = position
            }
        }

        var retainedPositions: Set<Int> = []
        var retained = tailPositions.last ?? -1
        while retained >= 0 {
            retainedPositions.insert(retained)
            retained = predecessors[retained]
        }

        var current = old
        var moves: [(viewID: ViewID, index: UInt32)] = []
        moves.reserveCapacity(desired.count - retainedPositions.count)
        for desiredIndex in desired.indices.reversed()
        where !retainedPositions.contains(desiredIndex) {
            let viewID = desired[desiredIndex]
            guard let currentIndex = current.firstIndex(of: viewID) else {
                preconditionFailure("retained sibling disappeared during reorder")
            }
            current.remove(at: currentIndex)
            let insertionIndex: Int
            if desiredIndex + 1 < desired.endIndex {
                guard
                    let anchor = current.firstIndex(
                        of: desired[desiredIndex + 1])
                else {
                    preconditionFailure("retained sibling reorder lost its anchor")
                }
                insertionIndex = anchor
            } else {
                insertionIndex = current.endIndex
            }
            current.insert(viewID, at: insertionIndex)
            moves.append((viewID, UInt32(clamping: insertionIndex)))
        }
        precondition(current == desired, "retained sibling reorder was incomplete")
        return moves
    }

    func animationKeyPath(
        of request: ViewAnimationRequest
    ) -> LayerAnimationKeyPath {
        switch request.operation {
        case .add(let animation): animation.keyPath
        case .remove(let keyPath): keyPath
        }
    }

    func animationKeyPathOrder(_ keyPath: LayerAnimationKeyPath) -> Int {
        switch keyPath {
        case .none: 0
        case .opacity: 1
        case .cornerRadius: 2
        case .positionX: 3
        case .positionY: 4
        case .boundsW: 5
        case .boundsH: 6
        case .anchorPointX: 7
        case .anchorPointY: 8
        case .transform: 9
        case .scrollOffsetX: 10
        case .scrollOffsetY: 11
        case .borderTopWidth: 12
        case .borderRightWidth: 13
        case .borderBottomWidth: 14
        case .borderLeftWidth: 15
        }
    }
}
