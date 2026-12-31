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
        let layer =
            2 * placement + MemoryLayout<Range<Int>>.stride
            + MemoryLayout<LayerAppearance>.stride * 4
        let command =
            MemoryLayout<PlanOp>.stride + 2 * MemoryLayout<Int>.stride
            + MemoryLayout<PaintContentHandle>.stride
            + DamageState.maximumPaintings * MemoryLayout<PaintContentHandle>.stride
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
    var localPaint: Set<UInt64> = []

    /// The stable traversal order includes layers clipped to nothing.
    var positions: [UInt64: Int] = [:]
    var lastOpaque = -1
    // An explicit nil masks a base drawing that scrolled out of view.
    var edits = LayerIndex<DrawnAppearance?>()
    var changed: Set<LayerAppearance> = []
    /// Full paint changes with the same content footprint and order.
    var rebound: Set<UInt64> = []
    /// The first operation whose appearance changed from the predecessor.
    /// A visibility change can shift the operation indices that follow.
    var firstChange = Int.max
    var visibilityChanged = false
    /// Built at the first partial view. Keep updating it across transitions
    /// back to full visibility so crossing the same edge stays incremental.
    var membership: FramePaints.Membership?

    mutating func selectPaints(in ops: PlanOperations) {
        var selected = FramePaints.Membership()
        ops.visitPaints { _, handle in selected.add(handle.raw) }
        membership = selected
    }

    init?(
        _ plan: FramePlan, snapshot: RenderSnapshot, target: RenderTarget,
        contexts: [ContextID], roots: [UInt64]?
    ) {
        // The stable topology path needs one placement per layer and
        // complete visibility. A hidden operation, remote expansion, or
        // external producer needs the full contribution and coverage walk.
        guard
            Self.fits(
                appearances: plan.appearances.count, operations: plan.ops.count,
                bindings: snapshot.tree.layers.bindings.count),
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
            var changes = changes(since: index.revision, in: snapshot)
        {
            changes.formUnion(index.sampled)
            changes.formUnion(snapshot.tree.layers.changed)
            changes.formUnion(index.localPaint)
            if let damage { changes.formUnion(damage.keys) }
            // Only the publisher can prove a content-only transition.
            // A skipped revision, a sample on either side or a local
            // damage mapping still needs ordinary lowering.
            var rebound = Set<UInt64>()
            if index.revision == snapshot.baseRevision, let damage {
                var outside = Set<UInt64>()
                for id in changes where snapshot.damage[id]?.bindingOnly == true {
                    guard let change = damage[id], change.flags.content,
                        change.localContentRects == nil, !index.localPaint.contains(id),
                        !index.sampled.contains(id), !snapshot.tree.layers.changed.contains(id)
                    else { continue }
                    if index.positions[id] != nil {
                        rebound.insert(id)
                    } else if index.entries != nil {
                        // A name alone cannot enter an unchanged set of roots.
                        outside.insert(id)
                    }
                }
                changes.subtract(outside)
                changes.subtract(rebound)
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
        var result = buildFramePlan(
            damage: damage, target: target, frame: frame,
            rootContexts: rootContexts, rootLayerIDs: rootLayerIDs,
            lockContexts: lockContexts, sampleTime: sampleTime)
        if eligible {
            result.retained = RetainedPlan(
                result, snapshot: snapshot, target: target,
                contexts: rootContexts, roots: rootLayerIDs)
            if result.retained != nil {
                result.seal(bindings: snapshot.tree.layers.bindings)
                if result.counters.textureQuads != paintedLayers {
                    result.retained?.selectPaints(in: result.ops)
                }
            }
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
        rebound: Set<UInt64>, paintedLayers: UInt64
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
        next.localPaint = []
        var replacements: [PlanOperations.Edit] = []
        replacements.reserveCapacity(patch.ops.count)
        var cursor = 0
        for owner in patch.appearances.indices {
            let appearance = patch.appearances[owner]
            let id = appearance.id
            // A changed ancestor lowers its entire subtree, including
            // descendants whose own edits only replaced their paint.
            if !next.rebound.isEmpty { next.rebound.remove(id.layer) }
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
                    guard drawing(id) != nil else { return nil }
                    result.counters.textureQuads -= 1
                    next.edits[id.layer] = .some(nil)
                } else {
                    guard var value = patch.base[id] else { return nil }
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
                case (.textureQuad, .textureQuad(let rhs)):
                    guard rhs.role == .paint, rhs.layerId == id.layer, rhs.texture?.isValid == true
                    else { return nil }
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
        if let first = next.rebound.lazy.compactMap({ index.positions[$0] }).min() {
            next.firstChange = min(next.firstChange, ops.range(of: first).lowerBound)
        }
        result.work.rebound = next.rebound.count
        result.ops.replace(replacements, from: patch.ops, work: &result.work)
        result.ops.bindings = snapshot.tree.layers.bindings
        if next.membership != nil {
            // A placement can leave the clip, enter it, or change paint
            // alongside geometry. Inspect only its old and new commands.
            func update(_ layer: UInt64) {
                guard let owner = index.positions[layer] else { return }
                let before = ops.paintOfOwner(owner)
                let after = result.ops.paintOfOwner(owner)
                guard before != after else { return }
                if let before { next.membership?.remove(before.raw) }
                if let after { next.membership?.add(after.raw) }
            }
            for id in next.changed { update(id.layer) }
            for layer in next.rebound { update(layer) }
        } else if result.counters.textureQuads != paintedLayers {
            next.selectPaints(in: result.ops)
        }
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
        guard let retained, let old = previous.retained, retained.predecessor === old.version else {
            return damage(
                since: previous.drawn, preservesContents: preservesContents,
                kept: kept, cursorDamage: cursorDamage)
        }
        var changes = FrameDamage.Changes(bounds: bounds)
        guard !frame.fullDamage && preservesContents else { return changes.whole }
        for layer in retained.rebound {
            let id = LayerAppearance(layer: layer)
            guard let value = retained.edits[layer] ?? base[id] else { continue }
            changes.add(
                value.contentArea ?? value.coverage, order: value.order,
                isContent: value.contentArea != nil)
        }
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
