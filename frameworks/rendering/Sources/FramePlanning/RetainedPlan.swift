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

    /// The operation range of each appearance, including empty containers.
    var ranges: [UInt64: Range<Int>] = [:]
    /// An operation with a paint handle used nowhere else can replace it
    /// without changing resource order or merging two requests.
    enum PaintUse: Sendable {
        case unique(Int)
        case shared
    }
    var paintUses = LayerIndex<PaintUse>()
    var lastOpaque = -1
    var edits = LayerIndex<DrawnAppearance>()
    var changed: Set<LayerAppearance> = []
    /// The first operation whose appearance changed from the predecessor.
    /// Every other operation kept its slot and all textures are valid paints.
    var firstChange = Int.max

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
            let start = cursor
            while cursor < plan.ops.count && plan.owners[cursor] == owner {
                let op = plan.ops[cursor]
                if op.opaqueArea != nil { lastOpaque = cursor }
                if case .textureQuad(let quad) = op {
                    guard quad.role == .paint, let handle = quad.texture, handle.isValid
                    else { return nil }
                    paintUses[handle.raw] =
                        paintUses[handle.raw] == nil
                        ? .unique(paintUses.count) : .shared
                    if quad.localPaintDamage != nil { localPaint.insert(id.layer) }
                }
                cursor += 1
            }
            ranges[id.layer] = start..<cursor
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
            if changes.allSatisfy({ index.ranges[$0] != nil }),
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

    /// The same number of operations in the same slots, all of their
    /// coverage decisions still valid. A change in occlusion can expose an
    /// operation omitted by the earlier walk, so it cannot be patched here.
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
        next.localPaint = []
        var replacements: [PlanOperations.Edit] = []
        replacements.reserveCapacity(patch.ops.count)
        for owner in patch.appearances.indices {
            let appearance = patch.appearances[owner]
            let id = appearance.id
            guard id.index == 0, let range = index.ranges[id.layer] else { return nil }
            for position in range {
                let cursor = replacements.count
                guard cursor < patch.ops.count, patch.owners[cursor] == owner else { return nil }
                let old = ops[position]
                let new = patch.ops[cursor]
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
                        guard case .unique(let slot) = next.paintUses[before.raw]
                        else { return nil }
                        if before != after {
                            guard next.paintUses[after.raw] == nil else { return nil }
                            next.paintUses[before.raw] = nil
                            next.paintUses[after.raw] = .unique(slot)
                        }
                        result.resourceSummary.replacePaint(at: slot, with: rhs, handle: after)
                    }
                    if rhs.localPaintDamage != nil { next.localPaint.insert(id.layer) }
                case (.fillQuad, .fillQuad), (.visualStyle, .visualStyle),
                    (.shadowQuad, .shadowQuad):
                    break
                default: return nil
                }
                replacements.append(.init(slot: position, source: cursor))
            }
            if replacements.count < patch.ops.count && patch.owners[replacements.count] == owner {
                return nil
            }
            if range.isEmpty { continue }
            guard let old = drawing(id), var value = patch.base[id], old.window == value.window
            else { return nil }
            value.order = old.order
            if value != old || value.content != .none {
                next.firstChange = min(next.firstChange, range.lowerBound)
            }
            next.edits[id.layer] = value
            next.changed.insert(id)
        }
        guard replacements.count == patch.ops.count else { return nil }
        result.ops.replace(replacements, from: patch.ops, copied: &result.work.copied)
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
            guard let before = previous.drawing(id), let after = drawing(id) else {
                return changes.whole
            }
            changes.compare(before, after)
            changes.compared += 2
        }
        return changes.finish(backdrops: placedBackdrops, kept: kept, cursorDamage: cursorDamage)
    }

    /// A retained stack can save only work the repair would otherwise do.
    /// Do not walk a longer stationary prefix just to build its cache key.
    package func stationaryPrefix(from previous: FramePlan, candidates: Int)
        -> FrameComposition.Prefix?
    {
        if let retained, let old = previous.retained, retained.predecessor === old.version {
            guard retained.firstChange < candidates else { return nil }
            return stationaryPrefix(endingAt: retained.firstChange)
        }
        return stationaryPrefix(limit: candidates) { previous.drawing($0) }
    }
}
