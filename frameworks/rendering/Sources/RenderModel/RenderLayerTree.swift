// Retained-layer nodes and the authoritative structural tree store.

package import BitmeadowComposition

// MARK: - Node identity + role

/// Backing-store layer identity. Mirrors `RenderLayer.LayerId`.
package enum LayerId: Equatable, Sendable {
    case rasterPhase(groupId: UInt64, phaseIndex: UInt32)
}

package typealias LayerRole = BitmeadowComposition.LayerRole
package typealias LayerResizing = BitmeadowComposition.LayerResizing
package typealias AutoresizingMask = BitmeadowComposition.AutoresizingMask

// MARK: - Damage

/// Per-node invalidation flags. Mirrors `InvalidationFlags` (the packed-struct
/// bools; `_padding` is layout-only and not modeled).
package struct InvalidationFlags: Equatable, Sendable {
    package var structure: Bool = false
    package var content: Bool = false
    package var property: Bool = false
    package var backingReallocate: Bool = false
    package var effectDependency: Bool = false

    package init(
        structure: Bool = false,
        content: Bool = false,
        property: Bool = false,
        backingReallocate: Bool = false,
        effectDependency: Bool = false
    ) {
        self.structure = structure
        self.content = content
        self.property = property
        self.backingReallocate = backingReallocate
        self.effectDependency = effectDependency
    }

    package static let none = InvalidationFlags()

    /// True when any flag is set. Mirrors `InvalidationFlags.any`.
    package func any() -> Bool {
        structure || content || property || backingReallocate || effectDependency
    }
}

/// Per-node damage state. Mirrors `DamageState`.
package struct DamageState: Equatable, Sendable {
    /// Proven by the publishing table only when no stable state changed
    /// since the preceding publication. Valid for that one edge only.
    var replacedPaint = PaintContentHandle.none
    package var bindingOnly: Bool { !replacedPaint.isNone }
    package var flags = InvalidationFlags()
    /// Layer-local logical rectangles that cover what the content changed since
    /// the last presented frame. `nil` while `flags.content` is true means
    /// full-bounds damage.
    package var localContentRects: [RenderRect]?
    /// The layer's earlier paintings that the damage reaches back to, oldest
    /// first: each shows what the layer paints now everywhere outside
    /// `localContentRects`. Pixels of any other painting prove nothing.
    package private(set) var paintings: [PaintContentHandle] = []

    /// More rectangles than this are kept as the one around them.
    package static let maximumContentRects = 16
    /// Older paintings than this many are forgotten, and pixels of one are
    /// then painted again in full.
    package static let maximumPaintings = 16

    package init(
        flags: InvalidationFlags = InvalidationFlags(),
        localContentRects: [RenderRect]? = nil
    ) {
        self.flags = flags
        self.localContentRects = localContentRects
    }

    /// The rectangle around `localContentRects`.
    package var localContentRect: RenderRect? {
        guard let rects = localContentRects, var union = rects.first else { return nil }
        for rect in rects.dropFirst() {
            let right = max(union.x + union.w, rect.x + rect.w)
            let bottom = max(union.y + union.h, rect.y + rect.h)
            union.x = min(union.x, rect.x)
            union.y = min(union.y, rect.y)
            union.w = right - union.x
            union.h = bottom - union.y
        }
        return union
    }

    /// The content changed inside `rects`, or anywhere when nil, after every
    /// change marked before. `paintings` are those that `rects` were measured
    /// from, for content the layer paints.
    package mutating func markContent(
        _ rects: [RenderRect]?, from paintings: [PaintContentHandle] = []
    ) {
        guard flags.content else {
            flags.content = true
            localContentRects = rects
            self.paintings = rects == nil ? [] : paintings
            bound()
            return
        }
        guard let current = localContentRects, let rects else {
            localContentRects = nil
            self.paintings = []
            return
        }
        localContentRects = current + rects.filter { !current.contains($0) }
        self.paintings += paintings.filter { !self.paintings.contains($0) }
        bound()
    }

    private mutating func bound() {
        paintings.removeFirst(max(0, paintings.count - Self.maximumPaintings))
        guard let rects = localContentRects, rects.count > Self.maximumContentRects else { return }
        localContentRects = localContentRect.map { [$0] }
    }
}

// MARK: - Layer node

/// A retained render-layer node. Mirrors `RenderLayer.Layer` (minus the deferred
/// `backing`/`animations` fields — see file header).
package struct Layer: Sendable {
    package var id: UInt64
    package var parent: UInt64?
    /// Non-nil exactly when this layer is attached as a context root.
    package var rootContext: ContextID?
    package var children: LayerOrder = []
    package var kind: LayerKind
    package var role: LayerRole = .generic
    package var backdropAttachment: BackdropAttachment?
    package var foregroundVibrancy: ForegroundVibrancyMode = .inherit
    package var model = ModelState()
    package var presentation = PresentationState()
    /// LayerTable joins the stable node with its independently stored
    /// binding and pending damage when a caller needs a complete layer.
    package var content: LayerContent = .none
    package var damage = DamageState()
    /// In-flight animations driving this node's presentation overrides. Folded
    /// in by the producer feed and advanced each frame by `RetainedTreeStore.tick`
    package var animations: [AnimationRecord] = []
    /// Whether an animation moves the layer itself, or what it follows. A
    /// scroll moves the layer's content by whole pixels, so it does not count.
    package var isInMotion: Bool {
        for record in animations {
            if case .scroll = record.animation { continue }
            return true
        }
        return presentation.linked.isMoving
    }

    package init(id: UInt64, kind: LayerKind) {
        self.id = id
        self.kind = kind
    }

    // Effective accessors: presentation override beats the model. Delegates to
    // the shared `EffectiveLayer` precedence helpers (8.3).

    package func effectiveTransform() -> M44 {
        EffectiveLayer.transform(model: model.properties, presentation: presentation)
    }

    /// The transform the layer draws with: `effectiveTransform()` under the
    /// compositor-effect components.
    package func composedTransform() -> M44 {
        EffectiveLayer.composedTransform(model: model.properties, presentation: presentation)
    }

    package func effectiveBounds() -> Bounds {
        EffectiveLayer.bounds(model: model.properties, presentation: presentation)
    }

    package func effectivePosition() -> Point2D {
        EffectiveLayer.position(model: model.properties, presentation: presentation)
    }

    package func effectiveAnchorPoint() -> Point2D {
        EffectiveLayer.anchorPoint(model: model.properties, presentation: presentation)
    }

    package func effectiveScrollOffset() -> Point2D {
        EffectiveLayer.scrollOffset(model: model.properties, presentation: presentation)
    }

    /// How strongly the layer's backdrop material covers what is behind it.
    package func effectiveMaterialOpacity() -> Float {
        presentation.linked[.materialOpacity] ?? backdropAttachment?.opacity ?? 1
    }

    package func effectiveOpacity() -> Float {
        EffectiveLayer.opacity(model: model.properties, presentation: presentation)
    }

    package func effectiveCornerRadii() -> Float4 {
        EffectiveLayer.cornerRadii(model: model, presentation: presentation)
    }

    /// Whether this layer draws anything that contributes its own extent (vs
    /// being a pure structural container). Mirrors `layerContributesOwnExtent`.
    package func contributesOwnExtent() -> Bool {
        if model.visualStyle != nil { return true }
        if case .backdrop = kind { return true }
        switch content {
        case .none: return false
        default: return true
        }
    }
}

// MARK: - Tree store

/// Errors from structural tree mutations.
package enum LayerTreeError: Error, Equatable, Sendable {
    case missingLayer
    case missingParentLayer
    case layerCycle
}

/// The retained layer tree: an id→node map plus the ordered root child list.
/// Mirrors `RenderLayer.LayerTree`.
package struct LayerTree: Sendable {
    /// Any change of parentage or sibling order invalidates positional
    /// indices into a previously lowered scene.
    package private(set) var topology: UInt64 = 0
    package var layers = LayerTable()
    /// Ordered root layers per producer context. Remote-host expansion resolves
    /// the target context here, while the compositor frame starts from
    /// `compositorContextId`.
    package var contextRoots: [ContextID: LayerOrder] = [:]
    /// Which properties follow which.
    package internal(set) var links = PropertyLinkGraph.empty
    /// The presentation time what loops was last evaluated at.
    var linkTime: UInt64 = 0

    package init() {}

    /// Read a node by id. Mirrors `get`.
    package func get(_ id: UInt64) -> Layer? {
        layers[id]
    }

    /// Insert (or replace) a node keyed by its id. Mirrors `insertLayer`.
    package mutating func insertLayer(_ node: Layer) {
        layers[node.id] = node
    }

    /// Detach `id` from its parent (or the root list) and clear its parent
    /// pointer. No-op if absent. Mirrors `detach`.
    package mutating func detach(_ id: UInt64) {
        var ignored: UInt64 = 0
        detach(id, dictionaryProbes: &ignored)
    }

    package mutating func detach(
        _ id: UInt64,
        dictionaryProbes: inout UInt64
    ) {
        dictionaryProbes &+= 1
        guard let childIndex = layers.index(forKey: id) else { return }
        detach(
            id,
            at: childIndex,
            dictionaryProbes: &dictionaryProbes)
    }

    private mutating func detach(
        _ id: UInt64,
        at childIndex: UInt64,
        dictionaryProbes: inout UInt64
    ) {
        let child = layers[childIndex]!
        let parentID = child.parent
        let rootContext = child.rootContext
        guard parentID != nil || rootContext != nil else { return }
        topology &+= 1
        if let parentID {
            dictionaryProbes &+= 1
            if let parentIndex = layers.index(forKey: parentID) {
                layers.update(parentIndex) { parent in
                    parent.children.remove(id)
                }
            }
        }
        if let rootContext {
            dictionaryProbes &+= 1
            if let rootIndex = contextRoots.index(forKey: rootContext) {
                contextRoots.values[rootIndex].remove(id)
                if contextRoots.values[rootIndex].isEmpty {
                    contextRoots.remove(at: rootIndex)
                }
            }
        }
        layers.update(childIndex) { child in
            child.parent = nil
            child.rootContext = nil
        }
    }

    /// Detach `id` and remove it from the map. No-op if absent. Mirrors
    /// `removeLayer`.
    package mutating func removeLayer(_ id: UInt64) {
        var ignored: UInt64 = 0
        removeLayers([id], roots: [id], dictionaryProbes: &ignored) { _ in }
    }

    /// Remove each subtree once, then compact each surviving sibling list once.
    mutating func removeLayers(
        _ ids: some Collection<UInt64>,
        roots: Set<UInt64>,
        dictionaryProbes: inout UInt64,
        onRemove: (AnimationRecord) -> Void
    ) {
        guard !ids.isEmpty else { return }
        topology &+= 1
        var parents: Set<UInt64> = []
        var contexts: Set<ContextID> = []
        var pending: [UInt64] = []
        for id in ids {
            dictionaryProbes &+= 1
            guard let layer = layers.removeValue(forKey: id) else { continue }
            for animation in layer.animations { onRemove(animation) }
            if let parent = layer.parent { parents.insert(parent) }
            if let context = layer.rootContext { contexts.insert(context) }
            pending.append(contentsOf: layer.children)
        }
        // Removal from the map also marks a node visited when roots overlap.
        while let id = pending.popLast() {
            dictionaryProbes &+= 1
            if let layer = layers.removeValue(forKey: id) {
                for animation in layer.animations { onRemove(animation) }
                pending.append(contentsOf: layer.children)
            }
        }
        // Only explicit roots can have a surviving parent or context.
        for parent in parents {
            dictionaryProbes &+= 1
            guard let index = layers.index(forKey: parent) else { continue }
            layers.update(index) { $0.children.removeAll(where: roots.contains) }
        }
        for context in contexts {
            dictionaryProbes &+= 1
            guard let index = contextRoots.index(forKey: context) else { continue }
            contextRoots.values[index].removeAll(where: roots.contains)
            if contextRoots.values[index].isEmpty { contextRoots.remove(at: index) }
        }
    }

    /// Attach `id` as a root child at `index` (clamped). The node must exist.
    /// Mirrors `attachRoot`.
    package mutating func attachRoot(_ id: UInt64, index: Int, contextId: ContextID) throws {
        guard let childIndex = layers.index(forKey: id) else {
            throw LayerTreeError.missingLayer
        }
        var ignored: UInt64 = 0
        attachRoot(
            id,
            at: childIndex,
            index: index,
            contextId: contextId,
            dictionaryProbes: &ignored)
    }

    package mutating func attachRootValidated(
        _ id: UInt64,
        index: Int,
        contextId: ContextID,
        dictionaryProbes: inout UInt64
    ) {
        dictionaryProbes &+= 1
        guard let childIndex = layers.index(forKey: id) else {
            preconditionFailure("validated root attachment references a missing layer")
        }
        attachRoot(
            id,
            at: childIndex,
            index: index,
            contextId: contextId,
            dictionaryProbes: &dictionaryProbes)
    }

    private mutating func attachRoot(
        _ id: UInt64,
        at childIndex: UInt64,
        index: Int,
        contextId: ContextID,
        dictionaryProbes: inout UInt64
    ) {
        detach(
            id,
            at: childIndex,
            dictionaryProbes: &dictionaryProbes)
        dictionaryProbes &+= 1
        topology &+= 1
        if let rootIndex = contextRoots.index(forKey: contextId) {
            let insertionIndex = min(
                max(0, index),
                contextRoots.values[rootIndex].count)
            contextRoots.values[rootIndex].insert(id, at: insertionIndex)
        } else {
            dictionaryProbes &+= 1
            contextRoots[contextId] = [id]
        }
        layers.update(childIndex) { child in
            child.rootContext = contextId
        }
    }

    /// Ordered roots for a context.
    package func roots(for contextId: ContextID) -> [UInt64] {
        contextRoots[contextId].map(Array.init) ?? []
    }

    /// Whether `id` is attached beneath a root owned by `contextId`. Explicit
    /// presentation entry roots may be nested placement layers, so ownership is
    /// established by walking their parent chain to the context root.
    package func contains(_ id: UInt64, in contextId: ContextID) -> Bool {
        var cursor: UInt64? = id
        var visited = Set<UInt64>()
        while let current = cursor,
            visited.insert(current).inserted,
            let layer = layers[current]
        {
            if layer.rootContext == contextId { return true }
            cursor = layer.parent
        }
        return false
    }

    /// Attach `childId` under `parentId` at `index` (clamped), refusing to
    /// create a cycle. Both nodes must exist. Mirrors `attachChild`.
    package mutating func attachChild(parentId: UInt64, childId: UInt64, index: Int) throws {
        guard let parentIndex = layers.index(forKey: parentId) else {
            throw LayerTreeError.missingParentLayer
        }
        guard let childIndex = layers.index(forKey: childId) else {
            throw LayerTreeError.missingLayer
        }
        if wouldCreateCycle(childId: childId, parentId: parentId) {
            throw LayerTreeError.layerCycle
        }
        var ignored: UInt64 = 0
        attachChild(
            parentId: parentId,
            at: parentIndex,
            childId: childId,
            at: childIndex,
            index: index,
            dictionaryProbes: &ignored)
    }

    package mutating func attachChildValidated(
        parentId: UInt64,
        childId: UInt64,
        index: Int,
        dictionaryProbes: inout UInt64
    ) {
        dictionaryProbes &+= 2
        guard let childIndex = layers.index(forKey: childId),
            let parentIndex = layers.index(forKey: parentId)
        else {
            preconditionFailure("validated child attachment references a missing layer")
        }
        attachChild(
            parentId: parentId,
            at: parentIndex,
            childId: childId,
            at: childIndex,
            index: index,
            dictionaryProbes: &dictionaryProbes)
    }

    private mutating func attachChild(
        parentId: UInt64,
        at parentIndex: UInt64,
        childId: UInt64,
        at childIndex: UInt64,
        index: Int,
        dictionaryProbes: inout UInt64
    ) {
        detach(
            childId,
            at: childIndex,
            dictionaryProbes: &dictionaryProbes)
        topology &+= 1
        layers.update(childIndex) { child in
            child.parent = parentId
            child.rootContext = nil
        }
        layers.update(parentIndex) { parent in
            parent.children.insert(childId, at: min(max(0, index), parent.children.count))
        }
    }

    /// True when attaching `childId` under `parentId` would form a cycle (i.e.
    /// `childId` is `parentId` or an ancestor of it). Mirrors `wouldCreateCycle`.
    package func wouldCreateCycle(childId: UInt64, parentId: UInt64) -> Bool {
        if childId == parentId { return true }
        var cursor: UInt64? = parentId
        var visited = Set<UInt64>()
        while let id = cursor {
            if id == childId { return true }
            guard visited.insert(id).inserted,
                let layer = layers[id]
            else {
                return true
            }
            cursor = layer.parent
        }
        return false
    }
}
