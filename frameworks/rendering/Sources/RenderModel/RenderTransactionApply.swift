// The authoritative retained-layer transaction and applier.
//
// Structural and model mutations define the retained tree:
// create/update nodes, detach, insert (with the root + cycle-fallback routing),
// remove, and the sparse property writes (position/anchor/transform/opacity/
// bounds/clip/scroll, the visual-style + shadow + content deltas, the compound
// frame, content-sample + background-effect, backdrop attachment), plus
// revision and damage bookkeeping. `RenderTransactionLowering` produces these
// transactions and `RetainedTreeStore` applies them.

// MARK: - Well-known context ids

internal import NucleusComposition
package import NucleusGraphics
#if PUBLICATION_PHASES
internal import Dispatch
#endif

/// The compositor's own producer slot. Mirrors `compositor_context_id`.
package let compositorContextId = ContextID(raw: 63)
/// The shell-overlay producer slot.
package let shellOverlayContextId = ContextID(raw: 62)

// MARK: - Transaction deltas

/// Compound position+bounds write applied atomically. Mirrors `animation.Frame`.
package struct Frame: Equatable, Sendable {
    package var left: Float
    package var top: Float
    package var right: Float
    package var bottom: Float

    package init(left: Float, top: Float, right: Float, bottom: Float) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }
}

/// Declare a new `Layer` with its initial property values. Mirrors
/// `LayerCreated`.
package struct LayerCreated: Sendable {
    package var nodeId: UInt64
    package var kind: LayerKind
    package var role: LayerRole = .generic
    package var backdropAttachment: BackdropAttachment?
    package var position = Point2D()
    package var anchorPoint = Point2D(x: 0.5, y: 0.5)
    package var transform = M44.identity
    package var opacity: Float = 1.0
    package var clip: RenderClip?
    package var bounds = Bounds()
    package var visualStyle: VisualStyle?
    package var initialContent: InitialContent = .none

    package init(
        nodeId: UInt64,
        kind: LayerKind,
        role: LayerRole = .generic,
        backdropAttachment: BackdropAttachment? = nil,
        position: Point2D = Point2D(),
        anchorPoint: Point2D = Point2D(x: 0.5, y: 0.5),
        transform: M44 = M44.identity,
        opacity: Float = 1.0,
        clip: RenderClip? = nil,
        bounds: Bounds = Bounds(),
        visualStyle: VisualStyle? = nil,
        initialContent: InitialContent = .none
    ) {
        self.nodeId = nodeId
        self.kind = kind
        self.role = role
        self.backdropAttachment = backdropAttachment
        self.position = position
        self.anchorPoint = anchorPoint
        self.transform = transform
        self.opacity = opacity
        self.clip = clip
        self.bounds = bounds
        self.visualStyle = visualStyle
        self.initialContent = initialContent
    }
}

/// Attach `nodeId` under `parentId` at `index`. Mirrors `LayerInserted`.
package struct LayerInserted: Sendable {
    package var nodeId: UInt64
    package var parentId: UInt64
    package var index: UInt32

    package init(nodeId: UInt64, parentId: UInt64, index: UInt32) {
        self.nodeId = nodeId
        self.parentId = parentId
        self.index = index
    }
}

/// Full removal — the layer ceases to exist. Mirrors `LayerRemoved`.
package struct LayerRemoved: Sendable {
    package var nodeId: UInt64

    package init(nodeId: UInt64) {
        self.nodeId = nodeId
    }
}

/// Parent detachment — the layer keeps identity, loses its tree place. Mirrors
/// `LayerDetached`.
package struct LayerDetached: Sendable {
    package var nodeId: UInt64

    package init(nodeId: UInt64) {
        self.nodeId = nodeId
    }
}

/// Sparse property write. Any field set to non-`nil` (or non-`.unchanged` for
/// deltas) is applied to `nodeId`'s model state. The `clip`/`backdropAttachment`
/// double-optionals: `nil` = no change, `.some(nil)` =
/// clear, `.some(value)` = replace.
package struct LayerPropertyUpdate: Sendable {
    package var nodeId: UInt64
    package var position: Point2D?
    package var anchorPoint: Point2D?
    package var transform: M44?
    package var opacity: Float?
    package var bounds: Bounds?
    package var clip: RenderClip??
    package var scrollOffset: Point2D?
    package var resizing: LayerResizing?
    package var framesClient: Bool?
    package var foregroundVibrancy: ForegroundVibrancyMode?
    package var visualStyle: VisualStyleDelta = .unchanged
    package var backgroundColor: NucleusGraphics.Color?
    package var cornerRadii: Float4?
    package var borderTop: BorderEdge?
    package var borderRight: BorderEdge?
    package var borderBottom: BorderEdge?
    package var borderLeft: BorderEdge?
    package var shadow: ShadowDelta = .unchanged
    package var content: ContentDelta = .unchanged
    /// Layer-local logical damage for a paint replacement. `nil` means the
    /// replacement affects the complete layer bounds.
    package var contentDamage: [RenderRect]?
    package var backdropAttachment: BackdropAttachment??
    package var backdropGroupID: UInt64?
    package var contentSample: ContentSample?
    package var backgroundEffect: Bool?
    package var backgroundEffectRegions: BackgroundEffectRegions?
    package var frame: Frame?
    package var usesDefaultFrameAction = false
    package var usesDefaultOpacityAction = false

    package init(nodeId: UInt64) { self.nodeId = nodeId }
}

/// Replace an existing painting without authoring layer properties.
package struct PaintReplacement: Sendable {
    package let nodeId: UInt64
    package let paint: PaintContentHandle
    package let damage: [RenderRect]?

    package init(nodeId: UInt64, paint: PaintContentHandle, damage: [RenderRect]? = nil) {
        self.nodeId = nodeId
        self.paint = paint
        self.damage = damage
    }
}

/// Absolute position and bounds, independent of the previous revision.
package struct LayerPlacement: Sendable {
    package let nodeId: UInt64
    package let frame: RenderRect
    package let clipped: Bool

    package init(nodeId: UInt64, frame: RenderRect, clipped: Bool) {
        self.nodeId = nodeId
        self.frame = frame
        self.clipped = clipped
    }
}

/// One producer commit: structural, property, and animation deltas for one
/// context.
package struct Transaction: Sendable {
    package var contextId: ContextID
    package var revision: UInt64 = 0
    package var groupId: UInt64 = 0
    package var groupSeq: UInt32 = 0
    package var created: [LayerCreated] = []
    package var inserted: [LayerInserted] = []
    package var removed: [LayerRemoved] = []
    package var detached: [LayerDetached] = []
    package var propertyUpdates: [LayerPropertyUpdate] = []
    package var placements: [LayerPlacement] = []
    package var paintReplacements: [PaintReplacement] = []
    package var animationsAdded: [AnimationRecord] = []
    package var animationsRemoved: [AnimationRemoval] = []
    package var linkChanges: [PropertyLinkChange] = []
    /// Completion token fired once every animation created by this transaction
    /// finishes. `0` = none.
    package var completionToken: UInt64 = 0

    package init(contextId: ContextID) { self.contextId = contextId }

    /// True when the transaction carries no deltas.
    package var isEmpty: Bool {
        created.isEmpty && inserted.isEmpty && removed.isEmpty && detached.isEmpty
            && propertyUpdates.isEmpty && placements.isEmpty && animationsAdded.isEmpty
            && animationsRemoved.isEmpty
            && paintReplacements.isEmpty && linkChanges.isEmpty && completionToken == 0
    }
}

// MARK: - Applier

/// Folds a committed `Transaction` into a `LayerTree`. Mirrors the retained-model
/// core of `applyTransaction`.
package enum TransactionApplier: Sendable {
    package enum ApplyError: Error, Equatable, Sendable {
        case insertion(nodeID: UInt64, parentID: UInt64, reason: LayerTreeError)
        case propertyUpdateMissingLayer(nodeID: UInt64)
        case invalidPaintReplacement(nodeID: UInt64)
        case invalidTopology(nodeID: UInt64)
        case link(PropertyLinkError)
    }

    /// Per-commit work counters used by retained-tree benchmarks.
    package struct ApplyDiagnostics: Equatable, Sendable {
        package fileprivate(set) var validationNodesVisited: UInt64 = 0
        package fileprivate(set) var validationAncestorSteps: UInt64 = 0
        package fileprivate(set) var applyDictionaryProbes: UInt64 = 0
        #if PUBLICATION_PHASES
        package fileprivate(set) var validatedAt: UInt64 = 0
        #endif

        package init() {}
    }

    private enum ParentOverride {
        case root
        case parent(UInt64)
    }

    private enum ParentLookup {
        case known(UInt64?)
        case missing
    }

    /// The transaction-local final topology. Unchanged parent links are read
    /// lazily from the retained tree; no full-tree shadow is constructed.
    private struct ValidationTopology {
        let tree: LayerTree
        let createdIDs: Set<UInt64>
        var parentOverrides: [UInt64: ParentOverride] = [:]

        func contains(
            _ id: UInt64,
            diagnostics: inout ApplyDiagnostics
        ) -> Bool {
            if createdIDs.contains(id) {
                return true
            }
            diagnostics.validationNodesVisited &+= 1
            return tree.layers.index(forKey: id) != nil
        }

        func parent(
            of id: UInt64,
            diagnostics: inout ApplyDiagnostics
        ) -> ParentLookup {
            if let override = parentOverrides[id] {
                switch override {
                case .root:
                    return .known(nil)
                case .parent(let parentID):
                    return .known(parentID)
                }
            }

            diagnostics.validationNodesVisited &+= 1
            if let index = tree.layers.index(forKey: id) {
                return .known(tree.layers[index]!.parent)
            }
            if createdIDs.contains(id) {
                return .known(nil)
            }
            return .missing
        }
    }

    /// Applies atomically. Invalid producer structure leaves the authoritative tree unchanged.
    @discardableResult
    package static func apply(_ txn: Transaction, to tree: inout LayerTree) -> Result<
        Void, ApplyError
    > {
        var diagnostics = ApplyDiagnostics()
        return apply(txn, to: &tree, diagnostics: &diagnostics)
    }

    /// Applies atomically and reports the amount of retained topology inspected
    /// and the dictionary work performed while applying the commit.
    @discardableResult
    package static func apply(
        _ txn: Transaction,
        to tree: inout LayerTree,
        diagnostics: inout ApplyDiagnostics,
        onRemove: (AnimationRecord) -> Void = { _ in }
    ) -> Result<Void, ApplyError> {
        diagnostics = ApplyDiagnostics()
        do {
            let removals = Set(txn.removed.lazy.map(\.nodeId))
            try validate(txn, removing: removals, against: tree, diagnostics: &diagnostics)
            let links = try links(after: txn, in: tree)
            #if PUBLICATION_PHASES
            diagnostics.validatedAt = DispatchTime.now().uptimeNanoseconds
            #endif
            applyValidated(
                txn, removing: removals, to: &tree, diagnostics: &diagnostics, onRemove: onRemove)
            apply(links, after: txn, to: &tree)
            return .success(())
        } catch let error {
            return .failure(error)
        }
    }

    /// The links as the transaction leaves them, or nil when it changes none.
    private static func links(
        after txn: Transaction, in tree: LayerTree
    ) throws(ApplyError) -> PropertyLinkGraph? {
        guard !txn.linkChanges.isEmpty else { return nil }
        let created = Set(txn.created.lazy.map(\.nodeId))
        for change in txn.linkChanges where change.link != nil {
            let layer = change.target.layer
            guard created.contains(layer) || tree.layers.contains(layer) else {
                throw .link(.missingLayer)
            }
        }
        do {
            return try tree.links.applying(txn.linkChanges)
        } catch {
            throw .link(error)
        }
    }

    /// Bring every follower up to date with what the transaction changed.
    private static func apply(
        _ links: PropertyLinkGraph?, after txn: Transaction, to tree: inout LayerTree
    ) {
        if let links {
            tree.links = links
            for change in txn.linkChanges where change.link == nil {
                tree.unlink(change.target)
            }
        }
        // A layer made and removed between two publications leaves no change
        // behind, so what followed it is found by looking at every link.
        if links == nil && txn.removed.isEmpty {
            tree.resolveLinks(touching: tree.layers.changed)
        } else {
            tree.links = tree.links.keeping(tree.layers.contains)
            tree.resolveLinks()
        }
    }

    /// Validate against transaction-local parent overrides. Copying the retained
    /// `LayerTree` here is constant-time; its dictionaries remain shared and are
    /// only read along touched ancestor chains.
    private static func validate(
        _ txn: Transaction,
        removing removalRoots: Set<UInt64>,
        against tree: LayerTree,
        diagnostics: inout ApplyDiagnostics
    ) throws(ApplyError) {
        var topology = ValidationTopology(
            tree: tree,
            createdIDs: Set(txn.created.lazy.map(\.nodeId)))

        topology.parentOverrides.reserveCapacity(txn.inserted.count)

        // Application detaches every node before processing insertions.
        for detachment in txn.detached
        where topology.contains(
            detachment.nodeId,
            diagnostics: &diagnostics)
        {
            topology.parentOverrides[detachment.nodeId] = .root
        }

        // Insertions are ordered writes to the final parent relation.
        for insertion in txn.inserted {
            guard
                topology.contains(
                    insertion.nodeId,
                    diagnostics: &diagnostics)
            else {
                throw ApplyError.insertion(
                    nodeID: insertion.nodeId,
                    parentID: insertion.parentId,
                    reason: .missingLayer)
            }
            if insertion.parentId != 0 {
                var ancestor: UInt64? = insertion.parentId
                var visited: Set<UInt64> = []
                while let current = ancestor {
                    diagnostics.validationAncestorSteps &+= 1
                    if current == insertion.nodeId {
                        throw ApplyError.insertion(
                            nodeID: insertion.nodeId,
                            parentID: insertion.parentId,
                            reason: .layerCycle)
                    }
                    switch topology.parent(
                        of: current,
                        diagnostics: &diagnostics)
                    {
                    case .known(let parent):
                        // A root ends the walk. A direct child of a root
                        // needs no allocation to detect ancestor cycles.
                        if parent != nil && !visited.insert(current).inserted {
                            throw ApplyError.invalidTopology(nodeID: current)
                        }
                        ancestor = parent
                    case .missing:
                        if current == insertion.parentId {
                            throw ApplyError.insertion(
                                nodeID: insertion.nodeId,
                                parentID: insertion.parentId,
                                reason: .missingParentLayer)
                        }
                        throw ApplyError.invalidTopology(nodeID: current)
                    }
                }
            }
            topology.parentOverrides[insertion.nodeId] =
                insertion.parentId == 0
                ? .root
                : .parent(insertion.parentId)
        }

        // A binding is proof of an existing node. Only a removal can
        // invalidate that proof through an ancestor. Never mix two ways
        // of authoring content on one node in the same transaction.
        if !txn.paintReplacements.isEmpty {
            var conflicts = topology.createdIDs
            for update in txn.propertyUpdates {
                if case .unchanged = update.content { continue }
                conflicts.insert(update.nodeId)
            }
            for edit in txn.paintReplacements {
                guard !edit.paint.isNone, !conflicts.contains(edit.nodeId),
                    case .paint = tree.layers.bindings[edit.nodeId]
                else { throw .invalidPaintReplacement(nodeID: edit.nodeId) }
            }
        }

        // The parent relation is now final. An earlier walk proved its entire
        // path reaches a root without crossing a removal. Only revisiting a
        // node in the current walk denotes a cycle.
        let properties = txn.propertyUpdates.count
        let geometry = properties + txn.placements.count
        let count = geometry + (removalRoots.isEmpty ? 0 : txn.paintReplacements.count)
        guard count != 0 else { return }
        // Include the parent and root so a single leaf does not grow the table.
        var visitedBy = [UInt64: Int](minimumCapacity: count + 2)
        for walk in 0..<count {
            let target: UInt64
            if walk < properties {
                target = txn.propertyUpdates[walk].nodeId
            } else if walk < geometry {
                target = txn.placements[walk - properties].nodeId
            } else {
                target = txn.paintReplacements[walk - geometry].nodeId
            }
            var current: UInt64? = target
            while let nodeID = current {
                if let previous = visitedBy.updateValue(walk, forKey: nodeID) {
                    guard previous != walk else {
                        throw ApplyError.invalidTopology(nodeID: nodeID)
                    }
                    break
                }
                diagnostics.validationAncestorSteps &+= 1
                if removalRoots.contains(nodeID) {
                    throw ApplyError.propertyUpdateMissingLayer(
                        nodeID: target)
                }
                switch topology.parent(
                    of: nodeID,
                    diagnostics: &diagnostics)
                {
                case .known(let parent):
                    current = parent
                case .missing:
                    if nodeID == target {
                        throw ApplyError.propertyUpdateMissingLayer(
                            nodeID: target)
                    }
                    throw ApplyError.invalidTopology(nodeID: nodeID)
                }
            }
        }
    }

    private static func applyValidated(
        _ txn: Transaction,
        removing removalRoots: Set<UInt64>,
        to tree: inout LayerTree,
        diagnostics: inout ApplyDiagnostics,
        onRemove: (AnimationRecord) -> Void
    ) {
        // Pass 1: create or update node records (no hierarchy wiring yet).
        for created in txn.created {
            applyCreated(
                created,
                to: &tree,
                dictionaryProbes: &diagnostics.applyDictionaryProbes)
        }
        // Pass 2: detaches before rewiring hierarchy.
        for d in txn.detached {
            tree.detach(
                d.nodeId,
                dictionaryProbes: &diagnostics.applyDictionaryProbes)
        }
        // Pass 3: connect parent/child relationships. Only parent zero denotes a root;
        // missing parents and cycles reject the whole transaction.
        for ins in txn.inserted {
            // UInt32.max appends. Both attachment paths bound the index by
            // the destination count, even when Int is only 32 bits wide.
            let idx = Int(clamping: ins.index)
            if ins.parentId == 0 {
                tree.attachRootValidated(
                    ins.nodeId,
                    index: idx,
                    contextId: txn.contextId,
                    dictionaryProbes: &diagnostics.applyDictionaryProbes)
            } else {
                tree.attachChildValidated(
                    parentId: ins.parentId,
                    childId: ins.nodeId,
                    index: idx,
                    dictionaryProbes: &diagnostics.applyDictionaryProbes)
            }
        }
        // Pass 4: removals.
        tree.removeLayers(
            txn.removed.lazy.map(\.nodeId), roots: removalRoots,
            dictionaryProbes: &diagnostics.applyDictionaryProbes, onRemove: onRemove)
        // Pass 5: sparse property updates.
        for pu in txn.propertyUpdates {
            diagnostics.applyDictionaryProbes &+= 1
            guard let index = tree.layers.index(forKey: pu.nodeId) else {
                continue
            }
            tree.layers.update(index) { applyPropertyUpdate(pu, to: &$0) }
        }
        for edit in txn.placements {
            diagnostics.applyDictionaryProbes &+= 1
            guard let index = tree.layers.index(forKey: edit.nodeId) else { continue }
            tree.layers.update(index) { node in
                let prior = node.model.properties
                let f = edit.frame
                if edit.clipped {
                    let empty = f.w <= 0 || f.h <= 0
                    node.model.properties.clip = RenderClip(
                        rect: (0, 0, empty ? 0 : f.w, empty ? 0 : f.h),
                        radii: (0, 0, 0, 0), antiAlias: true, transform: .identity)
                }
                node.model.properties.position = Point2D(x: f.x, y: f.y)
                applyBounds(Bounds(w: f.w, h: f.h), to: &node)
                if node.model.properties != prior { node.damage.flags.property = true }
            }
        }
        diagnostics.applyDictionaryProbes &+= UInt64(txn.paintReplacements.count)
        tree.layers.replacePaint(txn.paintReplacements)
    }

    // MARK: Created

    private static func applyCreated(
        _ created: LayerCreated,
        to tree: inout LayerTree,
        dictionaryProbes: inout UInt64
    ) {
        let initialContent = created.initialContent.resolved()
        let hasPaint: Bool = {
            if case .paint = initialContent { return true }
            return false
        }()
        let id = created.nodeId

        dictionaryProbes &+= 1
        if let index = tree.layers.index(forKey: id) {
            // Existing node — update properties.
            tree.layers.update(index) { node in
                let boundsChanged =
                    node.model.properties.bounds.w != created.bounds.w
                    || node.model.properties.bounds.h != created.bounds.h
                node.kind = created.kind
                node.role = created.role
                node.backdropAttachment = created.backdropAttachment
                node.model.properties.position = created.position
                node.model.properties.anchorPoint = created.anchorPoint
                node.model.properties.transform = created.transform
                node.model.properties.opacity = created.opacity
                node.model.properties.clip = created.clip
                node.model.properties.bounds = created.bounds
                node.model.visualStyle = created.visualStyle
                if case .none = initialContent {
                    // No content supplied; leave existing content untouched.
                } else {
                    node.content = initialContent
                    node.damage.markContent(nil)
                }
                node.damage.flags.structure = true
                if boundsChanged {
                    node.damage.flags.backingReallocate = true
                    if case .paint = node.content {
                        node.damage.markContent(nil)
                    }
                }
            }
        } else {
            // New node.
            var node = Layer(id: id, kind: created.kind)
            node.role = created.role
            node.backdropAttachment = created.backdropAttachment
            node.model.properties.position = created.position
            node.model.properties.anchorPoint = created.anchorPoint
            node.model.properties.transform = created.transform
            node.model.properties.opacity = created.opacity
            node.model.properties.clip = created.clip
            node.model.properties.bounds = created.bounds
            node.model.visualStyle = created.visualStyle
            node.content = initialContent
            if hasPaint {
                node.damage.markContent(nil)
            }
            node.damage.flags.structure = true
            dictionaryProbes &+= 1
            tree.insertLayer(node)
        }
    }

    // MARK: Property update

    private static func applyPropertyUpdate(_ pu: LayerPropertyUpdate, to node: inout Layer) {
        let priorProperties = node.model.properties
        let priorVisualStyle = node.model.visualStyle
        let priorBackdropAttachment = node.backdropAttachment
        let priorForegroundVibrancy = node.foregroundVibrancy
        let priorContentSample = node.presentation.contentSample
        let priorBackgroundEffect = node.presentation.backgroundEffect
        let priorBackgroundEffectRegions =
            node.presentation.backgroundEffectRegions
        if let p = pu.position { node.model.properties.position = p }
        if let a = pu.anchorPoint { node.model.properties.anchorPoint = a }
        if let t = pu.transform { node.model.properties.transform = t }
        if let o = pu.opacity { node.model.properties.opacity = o }
        if let attachmentOpt = pu.backdropAttachment {
            if var attachment = attachmentOpt {
                if pu.backdropGroupID == nil, let previous = node.backdropAttachment {
                    attachment.groupId = previous.groupId
                }
                node.backdropAttachment = attachment
            } else {
                node.backdropAttachment = nil
            }
        }
        if let groupID = pu.backdropGroupID, node.backdropAttachment != nil {
            node.backdropAttachment!.groupId = groupID
        }
        if let vibrancy = pu.foregroundVibrancy { node.foregroundVibrancy = vibrancy }
        if let bg = pu.backgroundEffect { node.presentation.backgroundEffect = bg }
        if let regions = pu.backgroundEffectRegions {
            node.presentation.backgroundEffectRegions = regions
        }
        if let clipOpt = pu.clip { node.model.properties.clip = clipOpt }

        if let b = pu.bounds { applyBounds(b, to: &node) }
        if let so = pu.scrollOffset { node.model.properties.scrollOffset = so }
        if let resizing = pu.resizing { node.model.properties.resizing = resizing }
        if let framesClient = pu.framesClient {
            node.model.properties.framesClient = framesClient
        }

        applyVisualStyleDelta(pu.visualStyle, to: &node)
        applyVisualStyleProperties(pu, to: &node)
        applyShadowDelta(pu.shadow, to: &node)
        applyContentDelta(
            pu.content,
            localDamage: pu.contentDamage,
            to: &node)

        if let sample = pu.contentSample {
            // Damage inside the content stands only where the layer shows the
            // same sample at the layer's own size: a sample that changed, or
            // content stretched across other bounds, moves every pixel.
            let bounds = node.model.properties.bounds
            let inPlace =
                pu.contentDamage != nil && sample == node.presentation.contentSample
                && abs(sample.logicalSize.w - bounds.w) <= 0.5
                && abs(sample.logicalSize.h - bounds.h) <= 0.5
            node.presentation.contentSample = sample
            if !inPlace { node.damage.markContent(nil) }
        } else if case .none = pu.content {
            node.presentation.contentSample = ContentSample()
        }

        if let f = pu.frame {
            applyFrame(f, to: &node)
        }

        let compositeChanged =
            node.model.properties != priorProperties
            || node.model.visualStyle != priorVisualStyle
            || node.backdropAttachment != priorBackdropAttachment
            || node.foregroundVibrancy != priorForegroundVibrancy
            || node.presentation.contentSample != priorContentSample
            || node.presentation.backgroundEffect
                != priorBackgroundEffect
            || node.presentation.backgroundEffectRegions
                != priorBackgroundEffectRegions
        if compositeChanged {
            node.damage.flags.property = true
        }
    }

    /// Visual-style delta: a `.set` equal to the current style is suppressed (no
    /// revision bump). Mirrors the `pu.visual_style` switch.
    private static func applyVisualStyleDelta(_ delta: VisualStyleDelta, to node: inout Layer) {
        switch delta {
        case .set(let style):
            if let current = node.model.visualStyle {
                if current != style {
                    node.model.visualStyle = style
                }
            } else {
                node.model.visualStyle = style
            }
        case .clear:
            if node.model.visualStyle != nil {
                node.model.visualStyle = nil
            }
        case .unchanged:
            break
        }
    }

    /// Applies independently authored style properties after a whole-style
    /// replacement. Missing fields preserve retained state.
    private static func applyVisualStyleProperties(
        _ update: LayerPropertyUpdate,
        to node: inout Layer
    ) {
        guard
            update.backgroundColor != nil
                || update.cornerRadii != nil
                || update.borderTop != nil
                || update.borderRight != nil
                || update.borderBottom != nil
                || update.borderLeft != nil
        else { return }

        var style = node.model.visualStyle ?? VisualStyle()
        if let backgroundColor = update.backgroundColor { style.backgroundColor = backgroundColor }
        if let cornerRadii = update.cornerRadii { style.cornerRadii = cornerRadii }
        if let borderTop = update.borderTop { style.borderTop = borderTop }
        if let borderRight = update.borderRight { style.borderRight = borderRight }
        if let borderBottom = update.borderBottom { style.borderBottom = borderBottom }
        if let borderLeft = update.borderLeft { style.borderLeft = borderLeft }
        node.model.visualStyle = style
    }

    /// Independent shadow delta — applied AFTER the visual-style replace, so a
    /// single update can replace the style then patch the shadow. Adding a
    /// shadow to a layer with no style creates a default-initialized style.
    /// Mirrors the `pu.shadow` switch.
    private static func applyShadowDelta(_ delta: ShadowDelta, to node: inout Layer) {
        switch delta {
        case .set(let newShadow):
            if node.model.visualStyle != nil {
                let same = node.model.visualStyle!.shadow == newShadow
                if !same {
                    node.model.visualStyle!.shadow = newShadow
                }
            } else {
                var style = VisualStyle()
                style.shadow = newShadow
                node.model.visualStyle = style
            }
        case .clear:
            if node.model.visualStyle != nil, node.model.visualStyle!.shadow != nil {
                node.model.visualStyle!.shadow = nil
            }
        case .unchanged:
            break
        }
    }

    /// Paint always replaces. An external surface
    /// republished on the same layer changes nothing unless the update
    /// carries content damage: a producer's new frame of the surface damages
    /// that. A snapshot rebind to the same handle is suppressed. Mirrors the
    /// `pu.content` switch (minus the refcount retain/release, which is
    /// renderer-owned).
    private static func applyContentDelta(
        _ delta: ContentDelta,
        localDamage: [RenderRect]?,
        to node: inout Layer
    ) {
        switch delta {
        case .paint(let handle):
            if !handle.isNone {
                var replaced: [PaintContentHandle] = []
                if case .paint(let shown) = node.content { replaced = [shown] }
                node.content = .paint(handle)
                node.damage.markContent(localDamage, from: replaced)
            }
        case .external(let newId):
            let same: Bool = {
                if case .external(let cur) = node.content { return cur == newId }
                return false
            }()
            if same {
                if let localDamage { node.damage.markContent(localDamage) }
            } else {
                node.content = .external(newId)
                node.damage.markContent(nil)
            }
        case .snapshot(let handle):
            let same: Bool = {
                if case .snapshot(let cur) = node.content { return cur == handle }
                return false
            }()
            if !same {
                node.content = .snapshot(handle)
                node.damage.markContent(nil)
            }
        case .none:
            if case .none = node.content {
                // already cleared
            } else {
                node.content = .none
            }
        case .unchanged:
            break
        }
    }

    /// Compound frame write — position + bounds atomically, with the same
    /// bounds-change side effects as a `bounds` write. Mirrors the `pu.frame`
    /// block.
    private static func applyFrame(_ f: Frame, to node: inout Layer) {
        let newPosition = Point2D(x: f.left, y: f.top)
        node.model.properties.position = newPosition
        applyBounds(Bounds(w: f.right - f.left, h: f.bottom - f.top), to: &node)
    }

    private static func applyBounds(_ newBounds: Bounds, to node: inout Layer) {
        let boundsChanged =
            node.model.properties.bounds.w != newBounds.w
            || node.model.properties.bounds.h != newBounds.h
        if boundsChanged {
            node.model.properties.bounds = newBounds
            if node.model.properties.clip != nil {
                node.model.properties.clip!.rect.2 = newBounds.w
                node.model.properties.clip!.rect.3 = newBounds.h
            }
            if case .paint = node.content {
                node.damage.flags.backingReallocate = true
                node.damage.markContent(nil)
            }
        }
    }
}
