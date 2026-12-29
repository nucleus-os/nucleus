package import RenderModel

/// An output's ordering, without a scene lease, device state or resource
/// contents. Each accepted version shares command pages and placement
/// indices with its predecessor. No version holds a previous plan alive.
struct RetainedPlan: Sendable {
    /// Admission budget for one optional ordered plan. Charge the fixed
    /// records and bounded content histories even for a sparse edit. This
    /// measures payload, not allocator overhead or the GPU image budget.
    static func fits(appearances: Int, operations: Int) -> Bool {
        let budget = 32 * 1024 * 1024
        let placement =
            MemoryLayout<DrawnAppearance>.stride
            + DamageState.maximumContentRects * MemoryLayout<RegionRect>.stride
        let layer =
            2 * placement + MemoryLayout<Range<Int>>.stride
            + MemoryLayout<LayerAppearance>.stride * 4
        let command =
            MemoryLayout<PlanOp>.stride + MemoryLayout<Int?>.stride
            + MemoryLayout<FramePaintRequest>.stride
            + DamageState.maximumPaintings * MemoryLayout<PaintContentHandle>.stride
        return appearances <= budget / layer
            && operations <= (budget - appearances * layer) / command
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
    var localPaint: Set<UInt64> = []

    /// The stable traversal order includes layers clipped to nothing.
    var positions: [UInt64: Int] = [:]
    /// An operation with a paint handle used nowhere else can replace it
    /// without changing resource order or merging two requests.
    enum PaintUse: Sendable {
        case unique
        case shared
    }
    var paintUses = LayerIndex<PaintUse>()
    var lastOpaque = -1
    // An explicit nil masks a base drawing that scrolled out of view.
    var edits = LayerIndex<DrawnAppearance?>()
    var changed: Set<LayerAppearance> = []
    /// The first operation whose appearance changed from the predecessor.
    /// A visibility change can shift the operation indices that follow.
    var firstChange = Int.max
    var visibilityChanged = false

    init?(
        _ plan: FramePlan, snapshot: RenderSnapshot, target: RenderTarget,
        contexts: [ContextID], roots: [UInt64]?
    ) {
        // The stable topology path needs one placement per layer and
        // complete visibility. A hidden operation, remote expansion, or
        // external producer needs the full contribution and coverage walk.
        guard Self.fits(appearances: plan.appearances.count, operations: plan.ops.count),
            (roots?.count ?? 0) <= plan.appearances.count,
            snapshot.tree.layers.changed.count <= plan.appearances.count,
            plan.work.visited == plan.appearances.count,
            plan.ops.count == plan.work.lowered, !plan.needsExtendedRange,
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
        var cursor = 0
        for owner in plan.appearances.indices {
            let id = plan.appearances[owner].id
            guard id.index == 0 else { return nil }
            var sawPaint = false
            while cursor < plan.ops.count && plan.owners[cursor] == owner {
                let op = plan.ops[cursor]
                if op.opaqueArea != nil { lastOpaque = cursor }
                if case .textureQuad(let quad) = op {
                    guard !sawPaint, quad.layerId == id.layer, quad.role == .paint,
                        let handle = quad.texture, handle.isValid
                    else { return nil }
                    sawPaint = true
                    paintUses[handle.raw] =
                        paintUses[handle.raw] == nil
                        ? .unique : .shared
                    if quad.localPaintDamage != nil { localPaint.insert(id.layer) }
                }
                cursor += 1
            }
            positions[id.layer] = owner
        }
        guard cursor == plan.ops.count else { return nil }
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
            index.revision == snapshot.revision || index.revision == snapshot.baseRevision
        {
            var changes = index.revision == snapshot.revision ? [] : snapshot.changed
            changes.formUnion(index.sampled)
            changes.formUnion(snapshot.tree.layers.changed)
            changes.formUnion(index.localPaint)
            if let damage { changes.formUnion(damage.keys) }
            if changes.allSatisfy({ index.positions[$0] != nil }),
                let patch = PresentationWalk.lowerChanges(
                    changes, scene: self, target: target, frame: frame,
                    entries: index.entries, damage: damage),
                let next = previous.replacing(patch, snapshot: snapshot, index: index)
            {
                return next
            }
        }
        var result = buildFramePlan(
            damage: damage, target: target, frame: frame,
            rootContexts: rootContexts, rootLayerIDs: rootLayerIDs,
            lockContexts: lockContexts, sampleTime: sampleTime)
        if eligible {
            result.retained = RetainedPlan(
                result, snapshot: snapshot, target: target,
                contexts: rootContexts, roots: rootLayerIDs)
            if result.retained != nil { result.seal() }
        }
        return result
    }
}

extension FramePlan {
    package var reusable: Bool { retained != nil }
    package var reused: Bool { retained?.predecessor != nil }

    /// Keep coverage decisions valid. Above the last opaque operation a
    /// clipped painting may appear or disappear without hiding other layers.
    fileprivate func replacing(_ patch: Self, snapshot: RenderSnapshot, index: RetainedPlan)
        -> Self?
    {
        guard !patch.needsExtendedRange, patch.resourceSummary.backdrops.isEmpty else { return nil }
        var result = self
        result.frame = patch.frame
        result.resourceSummaryConstructionNs = 0
        result.work = patch.work
        var next = index
        next.predecessor = index.version
        next.version = .init()
        next.revision = snapshot.revision
        next.sampled = snapshot.tree.layers.changed
        next.changed = []
        next.firstChange = .max
        next.visibilityChanged = false
        next.localPaint = []
        var replacements: [PlanOperations.Edit] = []
        replacements.reserveCapacity(patch.ops.count)
        var cursor = 0
        for owner in patch.appearances.indices {
            let appearance = patch.appearances[owner]
            let id = appearance.id
            guard id.index == 0, let placement = index.positions[id.layer],
                appearances[placement].window == appearance.window
            else { return nil }
            let range = ops.range(of: placement)
            let start = cursor
            while cursor < patch.ops.count && patch.owners[cursor] == owner { cursor += 1 }
            let source = start..<cursor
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
                    guard case .unique = next.paintUses[handle.raw], drawing(id) != nil
                    else { return nil }
                    next.paintUses[handle.raw] = nil
                    result.resourceSummary.removePaint(at: placement)
                    result.counters.textureQuads -= 1
                    next.edits[id.layer] = .some(nil)
                } else {
                    guard next.paintUses[handle.raw] == nil, var value = patch.base[id]
                    else { return nil }
                    next.paintUses[handle.raw] = .unique
                    result.resourceSummary.replacePaint(at: placement, with: quad, handle: handle)
                    result.counters.textureQuads += 1
                    if quad.localPaintDamage != nil { next.localPaint.insert(id.layer) }
                    value.order = placement
                    next.edits[id.layer] = value
                }
                next.visibilityChanged = true
                next.changed.insert(id)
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
                case (.textureQuad(let lhs), .textureQuad(let rhs)):
                    guard rhs.role == .paint, let before = lhs.texture, let after = rhs.texture,
                        after.isValid
                    else { return nil }
                    if lhs.texture != rhs.texture || lhs.localPaintDamage != rhs.localPaintDamage {
                        guard case .unique = next.paintUses[before.raw]
                        else { return nil }
                        if before != after {
                            guard next.paintUses[after.raw] == nil else { return nil }
                            next.paintUses[before.raw] = nil
                            next.paintUses[after.raw] = .unique
                        }
                        result.resourceSummary.replacePaint(at: placement, with: rhs, handle: after)
                    }
                    if rhs.localPaintDamage != nil { next.localPaint.insert(id.layer) }
                case (.fillQuad, .fillQuad), (.visualStyle, .visualStyle),
                    (.shadowQuad, .shadowQuad):
                    break
                default: return nil
                }
            }
            guard let old = drawing(id), var value = patch.base[id], old.window == value.window
            else { return nil }
            value.order = old.order
            if value != old || value.content != .none {
                next.firstChange = min(next.firstChange, range.lowerBound)
            }
            next.edits[id.layer] = value
            next.changed.insert(id)
        }
        guard cursor == patch.ops.count else { return nil }
        result.ops.replace(replacements, from: patch.ops, copied: &result.work.copied)
        if next.visibilityChanged {
            guard RetainedPlan.fits(appearances: appearances.count, operations: result.ops.count),
                result.resourceSummary.rebaseFilters(from: ops, to: result.ops)
            else { return nil }
        }
        result.retained = next
        return result
    }

    /// With unchanged order, every appearance outside the edit is
    /// identical. Keep global order numbers for propagation through glass.
    package func damage(
        from previous: FramePlan, preservesContents: Bool, kept: FilteredSources,
        cursorDamage: [FrameCopyRegion]
    ) -> FrameDamage {
        guard let retained, let old = previous.retained, retained.predecessor === old.version else {
            return damage(
                since: previous.drawn, preservesContents: preservesContents,
                kept: kept, cursorDamage: cursorDamage)
        }
        var changes = FrameDamage.Changes(bounds: bounds)
        guard !frame.fullDamage && preservesContents else { return changes.whole }
        for id in retained.changed {
            switch (previous.drawing(id), drawing(id)) {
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
