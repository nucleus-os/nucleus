package import RenderModel

/// An output's ordering, without a scene lease, device state or resource
/// contents. Each accepted version shares command pages and placement
/// indices with its predecessor. No version holds a previous plan alive.
struct RetainedPlan: Sendable {
    /// Admission budget for one optional ordered plan. Charge the fixed
    /// records and bounded content histories even for a sparse edit. This
    /// measures payload, not allocator overhead or the GPU image budget.
    static func fits(appearances: Int, operations: Int, bindings: Int) -> Bool {
        let budget = 32 * 1024 * 1024
        let placement =
            MemoryLayout<DrawnAppearance>.stride
            + DamageState.maximumContentRects * MemoryLayout<RegionRect>.stride
        // Either side of the visibility boundary may own a use count.
        let layer =
            2 * placement + MemoryLayout<Range<Int>>.stride
            + MemoryLayout<LayerAppearance>.stride * 4
            + MemoryLayout<(PaintContentHandle, Int)>.stride
            + MemoryLayout<(UInt64, PaintDamage)>.stride
            + DamageState.maximumPaintings * MemoryLayout<PaintContentHandle>.stride
        let command = MemoryLayout<PlanOp>.stride + MemoryLayout<Int>.stride
        // Restricted roots may share a larger handle index than they draw.
        let binding = MemoryLayout<LayerContent>.stride
        guard bindings <= budget / binding, appearances <= (budget - bindings * binding) / layer
        else { return false }
        let available =
            budget - bindings * binding - appearances * layer
            - PlanOperations.coverageBytes(appearances: appearances)
        return available >= 0 && operations <= available / command
    }

    final class Version: Sendable {}
    var version = Version()
    var predecessor: Version?
    let source: RenderSnapshot.Source
    let topology: UInt64
    let lock: UInt64
    let target: RenderTarget
    let contexts: [ContextID]
    let roots: [UInt64]?
    let entries: Set<UInt64>?
    var revision: UInt64
    var sampled: Set<UInt64>

    /// The stable traversal order includes layers clipped to nothing.
    let positions: [UInt64: Int]
    var lastOpaque = -1
    // A clipped appearance keeps its slot. Only pages containing changed
    // drawings detach from the preceding plan.
    private static let pageSize = 16
    private var pages: [[DrawnAppearance?]] = []

    subscript(owner: Int) -> DrawnAppearance? {
        get { pages[owner / Self.pageSize][owner % Self.pageSize] }
        set { pages[owner / Self.pageSize][owner % Self.pageSize] = newValue }
    }

    var changed: Set<Int> = []
    /// Full paint changes with the same content footprint and order.
    var rebound: Set<Int> = []
    /// The first operation whose appearance changed from the predecessor.
    /// A visibility change can shift the operation indices that follow.
    var firstChange = Int.max
    var visibilityChanged = false
    /// No counts are needed while the output shows the complete scene.
    var membership: FramePaints.Membership?

    // Start on the smaller side. Switch only at a twofold difference.
    // A restricted walk that fell back to visible counts cannot assume
    // it will find all the missing paints on a second walk.
    private func countExcluded(visible: UInt64, hidden: UInt64, layers: Int) -> Bool {
        guard let membership else { return hidden < visible }
        if membership.excluded { return hidden < 2 * visible }
        return positions.count == layers && 2 * hidden < visible
    }

    private func paint(
        _ id: UInt64, at owner: Int, in bindings: ContentBindings, excluded: Bool
    ) -> UInt64? {
        let visible = self[owner]?.contentArea != nil
        guard visible != excluded, case .paint(let handle) = bindings[id] else { return nil }
        return handle.raw
    }

    // Each layer appears at most once and each content area represents
    // exactly one paint. The hidden uses must account for the difference
    // from the entire scene, even when the output walks only some roots.
    mutating func selectPaints(in ops: PlanOperations, excluding hidden: UInt64? = nil) {
        if let hidden {
            var selected = FramePaints.Membership(excluded: true)
            for (id, owner) in positions {
                if let handle = paint(id, at: owner, in: ops.bindings, excluded: true) {
                    selected.add(handle)
                }
            }
            if selected.placements == hidden {
                membership = selected
                return
            }
        }
        var selected = FramePaints.Membership(excluded: false)
        ops.visitPaints { _, handle in selected.add(handle.raw) }
        membership = selected
    }

    mutating func updatePaints(
        from previous: FramePlan, index: RetainedPlan, to plan: FramePlan, patch: FramePlan,
        paintedLayers: UInt64, layers: Int
    ) {
        let visible = plan.counters.textureQuads
        guard visible != paintedLayers else { membership = nil; return }
        let hidden = paintedLayers - visible
        let excluded = countExcluded(visible: visible, hidden: hidden, layers: layers)
        // A previously complete output starts with zero excluded uses.
        if membership == nil && excluded {
            membership = FramePaints.Membership(excluded: true)
        }
        guard membership?.excluded == excluded else {
            selectPaints(in: plan.ops, excluding: excluded ? hidden : nil)
            return
        }
        // The content area proves whether the layer's paint was drawn.
        // Use the immutable bindings without reopening command pages.
        func update(_ owner: Int) {
            let id = plan.appearances[owner].id.layer
            let before = index.paint(id, at: owner, in: previous.ops.bindings, excluded: excluded)
            let after = paint(id, at: owner, in: plan.ops.bindings, excluded: excluded)
            guard before != after else { return }
            if let before { membership?.remove(before) }
            if let after { membership?.add(after) }
        }
        // A geometry edit can change the binding of an empty slot.
        for appearance in patch.appearances { update(positions[appearance.id.layer]!) }
        for owner in rebound { update(owner) }
        if excluded, membership?.placements != hidden { selectPaints(in: plan.ops) }
    }

    init?(
        _ plan: FramePlan, snapshot: RenderSnapshot, target: RenderTarget,
        contexts: [ContextID], roots: [UInt64]?
    ) {
        // Offscreen operations depend only on their placement and target.
        // Occluded ones also depend on other placements, so changes to
        // those still require the full coverage walk.
        guard
            Self.fits(
                appearances: plan.appearances.count, operations: plan.ops.count,
                bindings: snapshot.tree.layers.bindings.count),
            (roots?.count ?? 0) <= plan.appearances.count,
            snapshot.tree.layers.changed.count <= plan.appearances.count,
            plan.work.visited == plan.appearances.count,
            plan.lastAppearance.count == plan.appearances.count,
            !plan.work.occluded, !plan.needsExtendedRange,
            !plan.resourceSummary.hasOtherTextures
        else { return nil }
        source = snapshot.source
        topology = snapshot.tree.topology
        lock = snapshot.lockGeneration
        self.target = target
        self.contexts = contexts
        self.roots = roots
        entries = roots.map(Set.init)
        revision = snapshot.revision
        sampled = snapshot.tree.layers.changed
        positions = plan.lastAppearance
        let behind = plan.behindWindow
        let count = plan.appearances.count
        pages.reserveCapacity((count + Self.pageSize - 1) / Self.pageSize)
        var page: [DrawnAppearance?] = []
        var cursor = 0
        for owner in plan.appearances.indices {
            let id = plan.appearances[owner].id
            let start = cursor
            var sawPaint = false
            while cursor < plan.ops.count && plan.owners[cursor] == owner {
                let op = plan.ops[cursor]
                if op.opaqueArea != nil { lastOpaque = cursor }
                if case .textureQuad(let quad) = op {
                    guard !sawPaint, quad.layerId == id.layer, quad.role == .paint,
                        let handle = quad.texture, handle.isValid, op.footprint != nil
                    else { return nil }
                    sawPaint = true
                }
                cursor += 1
            }
            if page.isEmpty { page.reserveCapacity(min(count - owner, Self.pageSize)) }
            page.append(
                plan.drawing(of: owner, commands: start..<cursor, order: owner, behind: behind))
            if page.count == Self.pageSize {
                pages.append(page)
                page = []
            }
        }
        guard cursor == plan.ops.count else { return nil }
        if !page.isEmpty { pages.append(page) }
    }
}

extension CompiledView {
    /// Reuse only the history supplied by this consumer, and only within
    /// the same target, publication lineage and lock generation.
    package func plan(
        for snapshot: RenderSnapshot, previous: FramePlan?, damage: [UInt64: DamageState]?,
        target: RenderTarget, frame: FrameInfo, rootContexts: [ContextID],
        rootLayerIDs: [UInt64]?, lockContexts: Set<ContextID>?,
        retain: Bool, sampleTime: (() -> UInt64)?
    ) -> FramePlan {
        let eligible = retain && lockContexts == nil && rootContexts.count == 1
        if eligible, let previous, let index = previous.retained,
            index.source === snapshot.source, index.target == target,
            index.topology == tree.topology, index.lock == snapshot.lockGeneration,
            index.contexts == rootContexts, index.roots == rootLayerIDs,
            var changes = changes(since: index.revision, in: snapshot)
        {
            changes.formUnion(index.sampled)
            changes.formUnion(snapshot.tree.layers.changed)
            if let damage { changes.formUnion(damage.keys) }
            // Only the publisher can prove a content-only transition.
            // A skipped revision, a sample on either side or a local
            // damage mapping still needs ordinary lowering.
            var rebound = Set<Int>()
            if index.revision == snapshot.baseRevision, let damage {
                for id in changes where snapshot.damage[id]?.bindingOnly == true {
                    guard let change = damage[id], change.flags.content,
                        change.localContentRects == nil,
                        !index.sampled.contains(id), !snapshot.tree.layers.changed.contains(id)
                    else { continue }
                    if let owner = index.positions[id] {
                        rebound.insert(owner)
                    } else if index.entries == nil {
                        continue
                    }
                    // A name alone cannot enter an unchanged set of roots.
                    changes.remove(id)
                }
            }
            if changes.allSatisfy({ index.positions[$0] != nil }),
                let patch = PresentationWalk.lowerChanges(
                    changes, scene: self, target: target, frame: frame,
                    entries: index.entries, damage: damage),
                let next = previous.replacing(
                    patch, snapshot: snapshot, index: index, rebound: rebound,
                    paintedLayers: paintedLayers)
            {
                return next
            }
        }
        var result = PresentationWalk.lower(
            tree: tree, compiled: self, damage: damage, target: target, frame: frame,
            rootContexts: rootContexts, rootLayerIDs: rootLayerIDs,
            lockContexts: lockContexts)
        result.discardHiddenOperations(sampleTime: sampleTime)
        if eligible,
            let index = RetainedPlan(
                result, snapshot: snapshot, target: target,
                contexts: rootContexts, roots: rootLayerIDs)
        {
            result.retained = index
            result.seal(bindings: snapshot.tree.layers.bindings)
            let visible = result.counters.textureQuads
            if visible != paintedLayers {
                let hidden = paintedLayers - visible
                result.retained?.selectPaints(
                    in: result.ops, excluding: hidden < visible ? hidden : nil)
            }
        } else {
            result.recordAppearances()
        }
        return result
    }

    private func changes(since revision: UInt64, in snapshot: RenderSnapshot) -> Set<UInt64>? {
        if revision == snapshot.revision { return [] }
        if revision == snapshot.baseRevision { return snapshot.changed }
        guard let coalesced, coalesced.base == revision, coalesced.revision == snapshot.revision
        else { return nil }
        return coalesced.ids
    }
}

extension FramePlan {
    /// The accepted plan indexes every layer visited under explicit roots,
    /// including clipped appearances. With unchanged topology a layer outside
    /// that index cannot enter the output. The caller checks delta continuity.
    package func excludesMotion(in scene: RenderSnapshot, on target: RenderTarget, outputID: UInt64)
        -> Bool
    {
        guard let index = retained, index.source === scene.source, index.target == target,
            index.topology == scene.tree.topology, index.lock == scene.lockGeneration,
            index.entries != nil, index.roots == scene.rootLayers[outputID],
            index.contexts == scene.rootContexts[outputID],
            scene.lockComposition == nil, !scene.tree.hasMovingLinks
        else { return false }
        return !scene.tree.layers.animated.contains { index.positions[$0] != nil }
    }

    package func excludesChanges(
        in scene: RenderSnapshot, on target: RenderTarget, outputID: UInt64,
        damaged: some Sequence<UInt64>
    ) -> Bool {
        guard let index = retained, excludesMotion(in: scene, on: target, outputID: outputID)
        else { return false }
        return !scene.changed.contains { index.positions[$0] != nil }
            && !damaged.contains { index.positions[$0] != nil }
            && !index.sampled.contains { index.positions[$0] != nil }
            && !scene.tree.layers.changed.contains { index.positions[$0] != nil }
    }

    package var reusable: Bool { retained != nil }
    package var reused: Bool { work.reused }

    /// Keep coverage decisions valid. Above the last opaque operation a
    /// clipped painting may appear or disappear without hiding other layers.
    fileprivate func replacing(
        _ patch: Self, snapshot: RenderSnapshot, index: RetainedPlan,
        rebound: Set<Int>, paintedLayers: UInt64
    )
        -> Self?
    {
        guard !patch.needsExtendedRange, patch.resourceSummary.backdrops.isEmpty else { return nil }
        var result = self
        result.frame = patch.frame
        result.resourceSummaryConstructionNs = 0
        result.work = patch.work
        result.work.reused = true
        var next = index
        next.predecessor = index.version
        next.version = .init()
        next.revision = snapshot.revision
        next.sampled = snapshot.tree.layers.changed
        next.changed = []
        next.rebound = rebound
        next.firstChange = .max
        next.visibilityChanged = false
        var replacements: [PlanOperations.Edit] = []
        replacements.reserveCapacity(patch.ops.count)
        var cursor = 0
        for owner in patch.appearances.indices {
            let appearance = patch.appearances[owner]
            let id = appearance.id
            // A changed ancestor lowers its entire subtree, including
            // descendants whose own edits only replaced their paint.
            guard id.index == 0, let placement = index.positions[id.layer],
                appearances[placement].window == appearance.window
            else { return nil }
            if !next.rebound.isEmpty { next.rebound.remove(placement) }
            let range = ops.range(of: placement)
            let start = cursor
            while cursor < patch.ops.count && patch.owners[cursor] == owner { cursor += 1 }
            // A single painting outside the output leaves the same empty
            // slot as one clipped out by a parent. The ordinary visibility
            // rules below still reject opaque crossings and filter changes.
            var source = start..<cursor
            if source.count == 1, let area = patch.ops[start].footprint, frame.excludes(area) {
                source = start..<start
            }
            if range.isEmpty && source.isEmpty { continue }
            replacements.append(.init(owner: placement, source: source))
            if range.count != source.count {
                guard range.lowerBound > index.lastOpaque, range.count + source.count == 1
                else { return nil }
                let removing = source.isEmpty
                let command = removing ? ops[range.lowerBound] : patch.ops[start]
                guard case .textureQuad(let quad) = command, quad.role == .paint,
                    quad.layerId == id.layer, let handle = quad.texture, handle.isValid,
                    command.opaqueArea == nil, command.footprint?.intersection(bounds) != nil
                else { return nil }
                result.work.coverageChecks += 1
                if removing {
                    guard index[placement] != nil else { return nil }
                    result.counters.textureQuads -= 1
                    next[placement] = nil
                } else {
                    guard
                        let value = patch.drawing(
                            of: owner, commands: source, order: placement, behind: [])
                    else { return nil }
                    result.counters.textureQuads += 1
                    next[placement] = value
                }
                next.visibilityChanged = true
                next.changed.insert(placement)
                continue
            }
            for (position, replacement) in zip(range, source) {
                let old = ops[position]
                let new = patch.ops[replacement]
                result.work.coverageChecks += 1
                guard old.opaqueArea == new.opaqueArea, let area = new.footprint,
                    area.intersection(bounds) != nil,
                    old.footprint == area || position >= index.lastOpaque
                else { return nil }
                switch (old, new) {
                case (.textureQuad, .textureQuad(let rhs)):
                    guard rhs.role == .paint, rhs.layerId == id.layer, rhs.texture?.isValid == true
                    else { return nil }
                case (.fillQuad, .fillQuad), (.visualStyle, .visualStyle),
                    (.shadowQuad, .shadowQuad):
                    break
                default: return nil
                }
            }
            guard let old = drawing(at: placement),
                let value = patch.drawing(
                    of: owner, commands: source, order: placement, behind: []),
                old.window == value.window
            else { return nil }
            if value != old || value.content != .none {
                next.firstChange = min(next.firstChange, range.lowerBound)
            }
            next[placement] = value
            next.changed.insert(placement)
        }
        guard cursor == patch.ops.count else { return nil }
        if let first = next.rebound.min() {
            next.firstChange = min(next.firstChange, ops.range(of: first).lowerBound)
        }
        result.work.rebound = next.rebound.count
        result.ops.replace(replacements, from: patch.ops, work: &result.work)
        result.ops.bindings = snapshot.tree.layers.bindings
        next.updatePaints(
            from: self, index: index, to: result, patch: patch, paintedLayers: paintedLayers,
            layers: snapshot.tree.layers.count)
        result.resourceSummary.paintDamage = patch.resourceSummary.paintDamage
        result.resourceSummary.seal(result.ops)
        guard
            RetainedPlan.fits(
                appearances: appearances.count, operations: result.ops.count,
                bindings: result.ops.bindings.count),
            !next.visibilityChanged
                || result.resourceSummary.rebaseFilters(from: ops, to: result.ops)
        else { return nil }
        result.retained = next
        return result
    }

    /// With unchanged order, every appearance outside the edit is
    /// identical. Keep global order numbers for propagation through glass.
    package func damage(
        from previous: FramePlan, preservesContents: Bool, kept: FilteredSources,
        cursorDamage: [FrameCopyRegion]
    ) -> FrameDamage {
        var changes = FrameDamage.Changes(bounds: bounds)
        guard !frame.fullDamage && preservesContents else { return changes.whole }
        guard let retained, let old = previous.retained, retained.predecessor === old.version else {
            return damage(
                since: previous.drawn, preservesContents: preservesContents,
                kept: kept, cursorDamage: cursorDamage)
        }
        for owner in retained.rebound {
            guard let value = retained[owner] else { continue }
            changes.add(
                value.contentArea ?? value.coverage, order: value.order,
                isContent: value.contentArea != nil)
        }
        for owner in retained.changed {
            switch (previous.drawing(at: owner), drawing(at: owner)) {
            case (.some(let before), .some(let after)):
                changes.compare(before, after)
                changes.compared += 2
            case (.some(let value), nil), (nil, .some(let value)):
                changes.add(value.coverage, order: value.order)
                changes.compared += 1
            case (nil, nil): return changes.whole
            }
        }
        return changes.finish(backdrops: placedBackdrops, kept: kept, cursorDamage: cursorDamage)
    }

    /// A retained stack can save only work the repair would otherwise do.
    /// Do not walk a longer stationary prefix just to build its cache key.
    package func stationaryPrefix(from previous: FramePlan, candidates: Int)
        -> FrameComposition.Prefix?
    {
        if let retained, !retained.visibilityChanged, let old = previous.retained,
            retained.predecessor === old.version
        {
            guard retained.firstChange < candidates else { return nil }
            return stationaryPrefix(endingAt: retained.firstChange)
        }
        return stationaryPrefix(limit: candidates) { previous.drawing($0) }
    }
}
