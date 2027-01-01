/// A compressed radix tree over the layer ID. Each four-bit digit names
/// a slot in a packed page. Consecutive IDs share one leaf. Skipping common
/// prefixes bounds the path to sixteen pages even for sparse 64-bit IDs.
package struct LayerIndex<Record: Sendable>: Sendable {
    package init() {}

    private struct Page: Sendable {
        var prefix: UInt64 = 0
        var shift = 0
        var occupied: UInt32 = 0
        var records: [Record] = []
        var branches: [Page] = []

        private func covers(_ id: UInt64) -> Bool {
            (id ^ prefix) >> (shift + 4) == 0
        }

        private func bit(_ id: UInt64) -> UInt32 {
            1 << ((id >> shift) & 15)
        }

        private func offset(_ bit: UInt32) -> Int {
            (occupied & (bit - 1)).nonzeroBitCount
        }

        func contains(_ id: UInt64) -> Bool {
            let mask = bit(id)
            guard covers(id), occupied & mask != 0 else { return false }
            return shift == 0 || branches[offset(mask)].contains(id)
        }

        func lookup<T>(_ id: UInt64, _ read: (Record) -> T) -> T? {
            let mask = bit(id)
            guard covers(id), occupied & mask != 0 else { return nil }
            let slot = offset(mask)
            return shift == 0 ? read(records[slot]) : branches[slot].lookup(id, read)
        }

        mutating func insert(_ record: Record, id: UInt64) -> Bool {
            if occupied == 0 {
                self = Page(prefix: id, occupied: 1 << (id & 15), records: [record])
                return true
            }
            if !covers(id) {
                // Branch at the first differing digit. The old page retains
                // its arrays without copying any payload.
                let split = (63 - (id ^ prefix).leadingZeroBitCount) & ~3
                self = Page(
                    prefix: prefix, shift: split,
                    occupied: 1 << ((prefix >> split) & 15), branches: [self])
            }
            let mask = bit(id)
            let slot = offset(mask)
            let fresh = occupied & mask == 0
            occupied |= mask
            if shift == 0 {
                if fresh { records.insert(record, at: slot) } else { records[slot] = record }
                return fresh
            }
            if fresh { branches.insert(Page(), at: slot) }
            return branches[slot].insert(record, id: id)
        }

        mutating func remove(_ id: UInt64) -> Record? {
            let mask = bit(id)
            guard covers(id), occupied & mask != 0 else { return nil }
            let slot = offset(mask)
            if shift == 0 {
                occupied &= ~mask
                return records.remove(at: slot)
            }
            let removed = branches[slot].remove(id)
            if branches[slot].occupied == 0 {
                occupied &= ~mask
                branches.remove(at: slot)
                if branches.count == 1 { self = branches[0] }
            }
            return removed
        }

        func visit(_ body: (Record) -> Void) {
            for record in records { body(record) }
            for child in branches { child.visit(body) }
        }

        // Match compressed prefixes even when insertion or deletion split
        // or collapsed a branch. A shared buffer proves the whole page
        // unchanged. Detached leaves conservatively contribute all 16 slots.
        func collectDetached(from other: Page, into ids: inout Set<UInt64>) {
            guard occupied != 0 else { return }
            if other.shift > shift, other.covers(prefix) {
                let mask = other.bit(prefix)
                if other.occupied & mask != 0 {
                    collectDetached(from: other.branches[other.offset(mask)], into: &ids)
                    return
                }
            }
            if shift == other.shift && covers(other.prefix) {
                if shift == 0 {
                    if LayerIndex.sharesStorage(records, other.records) { return }
                } else if LayerIndex.sharesStorage(branches, other.branches) {
                    return
                }
            }
            if shift == 0 {
                var bits = occupied
                while bits != 0 {
                    ids.insert((prefix & ~15) | UInt64(bits.trailingZeroBitCount))
                    bits &= bits - 1
                }
            }
            for child in branches { child.collectDetached(from: other, into: &ids) }
        }
    }

    private var root = Page()
    package private(set) var count = 0

    package subscript(_ id: UInt64) -> Record? {
        get { root.lookup(id) { $0 } }
        set {
            if let record = newValue {
                _ = insert(record, id: id)
            } else {
                _ = remove(id)
            }
        }
    }

    fileprivate func contains(_ id: UInt64) -> Bool { root.contains(id) }
    fileprivate func read<T>(_ id: UInt64, _ body: (Record) -> T) -> T? {
        root.lookup(id, body)
    }
    /// Visit the occupied slots in ascending key order.
    func visit(_ body: (Record) -> Void) { root.visit(body) }

    fileprivate mutating func insert(_ record: Record, id: UInt64) -> Bool {
        guard root.insert(record, id: id) else { return false }
        count += 1
        return true
    }

    fileprivate mutating func remove(_ id: UInt64) -> Record? {
        guard let removed = root.remove(id) else { return nil }
        count -= 1
        return removed
    }

    /// Recover skipped publications without retaining a delta log. Walk
    /// both ways to include tombstones as well as insertions.
    fileprivate func collectDetached(from old: Self, into ids: inout Set<UInt64>) {
        root.collectDetached(from: old.root, into: &ids)
        old.root.collectDetached(from: root, into: &ids)
    }

    private static func sharesStorage<T>(_ a: [T], _ b: [T]) -> Bool {
        // Both buffers remain borrowed throughout the comparison.
        a.withUnsafeBufferPointer { lhs in
            b.withUnsafeBufferPointer { rhs in
                unsafe lhs.baseAddress == rhs.baseAddress && lhs.count == rhs.count
            }
        }
    }

    /// Compare equal-topology revisions for the sparse publication benchmark.
    /// Count the populated slots of detached arrays, excluding allocator
    /// overhead, spare capacity and separately retained drawing resources.
    package func detachedStorage(from old: Self) -> (pages: UInt64, records: UInt64, bytes: UInt64)?
    {
        var pages: UInt64 = 0
        var records: UInt64 = 0
        var bytes: UInt64 = 0
        func visit(_ page: Page, _ previous: Page) -> Bool {
            guard page.prefix == previous.prefix, page.shift == previous.shift,
                page.occupied == previous.occupied
            else { return false }
            if page.shift == 0 {
                if !Self.sharesStorage(page.records, previous.records) {
                    pages += 1
                    records += UInt64(page.records.count)
                    bytes += UInt64(page.records.count * MemoryLayout<Record>.stride)
                }
            } else if !Self.sharesStorage(page.branches, previous.branches) {
                pages += 1
                bytes += UInt64(page.branches.count * MemoryLayout<Page>.stride)
                for i in page.branches.indices {
                    if !visit(page.branches[i], previous.branches[i]) { return false }
                }
            }
            return true
        }
        return visit(root, old.root) ? (pages, records, bytes) : nil
    }

    @MainActor
    fileprivate func capture(
        in storage: SnapshotStorage, into keys: inout SnapshotStorage.Links,
        leaf: (UInt64, [Record], inout SnapshotStorage.Links) -> Void
    ) {
        func visit(_ page: Page, _ keys: inout SnapshotStorage.Links) {
            if page.shift == 0 {
                leaf(page.prefix & ~15, page.records, &keys)
            } else {
                storage.buffer(page.branches, page: true, into: &keys) { children in
                    for branch in page.branches { visit(branch, &children) }
                }
            }
        }
        visit(root, &keys)
    }
}

/// Leaves contain only plain names. Detaching one copies no object
/// references, and retaining a plan cannot pin a drawing resource.
package struct ContentBindings: Sendable {
    private var index = LayerIndex<LayerContent>()
    package init() {}
    package var count: Int { index.count }

    package fileprivate(set) subscript(_ id: UInt64) -> LayerContent? {
        get { index[id] }
        set { index[id] = newValue }
    }

    /// A skipped publication compares only the slots under detached
    /// paths. Include deleted names and ignore shared siblings.
    package func changes(from old: Self) -> Set<UInt64> {
        var ids = Set<UInt64>()
        index.collectDetached(from: old.index, into: &ids)
        return ids.filter { index[$0] != old.index[$0] }
    }

    @MainActor
    fileprivate func capture(in storage: SnapshotStorage, into keys: inout SnapshotStorage.Links) {
        index.capture(in: storage, into: &keys, leaf: storage.bindings)
    }
}

/// Only the model tracks changes between publications. Compiled views
/// share the same storage rules without keeping another change history.
package struct LayerTable: Sendable {
    private var index = LayerIndex<Layer>()
    /// The first placement reads the original geometry. Further placements
    /// touch only these pages until an ordinary layer write folds it back in.
    private struct Placement: Sendable, Equatable {
        var position: Point2D
        var bounds: Bounds
        var clip: RenderClip?

        init(_ properties: ModelProperties) {
            position = properties.position
            bounds = properties.bounds
            clip = properties.clip
        }

        func apply(to properties: inout ModelProperties) {
            properties.position = position
            properties.bounds = bounds
            properties.clip = clip
        }
    }

    private var placements = LayerIndex<Placement>()
    package private(set) var bindings = ContentBindings()
    private var pending: [UInt64: DamageState] = [:]
    var hasPendingDamage: Bool { !pending.isEmpty }
    package var count: Int { index.count }
    package var isEmpty: Bool { count == 0 }
    /// Writes since publication drained the model changes. On a presentation
    /// copy these are just the sampled animations and their linked properties.
    package private(set) var changed = Set<UInt64>()
    // IDs born and removed before the next publication have no reader.
    // Keep tombstones only for records that could be in the prior scene.
    package private(set) var created = Set<UInt64>()
    package private(set) var animated = Set<UInt64>()

    package var keys: [UInt64] {
        var result = [UInt64]()
        result.reserveCapacity(count)
        index.visit { result.append($0.id) }
        return result
    }

    package var values: [Layer] {
        var result = [Layer]()
        result.reserveCapacity(count)
        index.visit { result.append(joined($0)) }
        return result
    }

    package enum ParentLookup {
        case known(UInt64?)
        case missing
    }

    /// Walking topology needs neither content bindings nor pending damage.
    package func parent(of id: UInt64) -> ParentLookup {
        index.read(id) { .known($0.parent) } ?? .missing
    }

    /// Borrow the stable node from its page. The walk reads placement,
    /// content and damage separately so none of them require copying the
    /// hierarchy or animation history into a temporary layer.
    func withPresentation(
        of id: UInt64, damage: [UInt64: DamageState]?,
        _ visit: (Layer, ModelProperties, LayerContent, DamageState) -> Void
    ) {
        _ = index.read(id) { stable in
            var properties = stable.model.properties
            placements[id]?.apply(to: &properties)
            let change = (damage ?? pending)[id] ?? DamageState()
            visit(stable, properties, bindings[id] ?? .none, change)
        }
    }

    package func contains(_ id: UInt64) -> Bool { index.contains(id) }
    func index(forKey id: UInt64) -> UInt64? { index.contains(id) ? id : nil }

    package func detachedIDs(from old: Self) -> Set<UInt64> {
        var ids = bindings.changes(from: old.bindings)
        index.collectDetached(from: old.index, into: &ids)
        placements.collectDetached(from: old.placements, into: &ids)
        return ids
    }

    /// Only stable pages. SnapshotStorage accounts for the placement and
    /// binding pages as well when measuring total retained bytes.
    package func detachedStorage(from old: Self) -> (pages: UInt64, records: UInt64, bytes: UInt64)?
    {
        index.detachedStorage(from: old.index)
    }

    @MainActor
    func capture(in storage: SnapshotStorage, into keys: inout SnapshotStorage.Links) {
        index.capture(in: storage, into: &keys) { _, layers, links in
            storage.buffer(layers, page: true, into: &links) { children in
                for layer in layers {
                    layer.children.capture(in: storage, into: &children)
                    storage.buffer(layer.animations, into: &children)
                    storage.buffer(layer.presentation.linked.entries, into: &children)
                    storage.buffer(
                        layer.presentation.backgroundEffectRegions.rects, into: &children)
                }
            }
        }
        bindings.capture(in: storage, into: &keys)
        placements.capture(in: storage, into: &keys) { _, records, links in
            storage.buffer(records, page: true, into: &links)
        }
    }

    private func joined(_ stable: Layer) -> Layer {
        var layer = stable
        placements[layer.id]?.apply(to: &layer.model.properties)
        layer.content = bindings[layer.id] ?? .none
        if let damage = pending[layer.id] { layer.damage = damage }
        return layer
    }

    package subscript(_ id: UInt64) -> Layer? {
        get { index[id].map(joined) }
        set {
            guard var layer = newValue else {
                _ = removeValue(forKey: id)
                return
            }
            precondition(layer.id == id)
            if placements.contains(id) { placements[id] = nil }
            if layer.content != (bindings[id] ?? .none) {
                bindings[id] = layer.content == .none ? nil : layer.content
            }
            layer.content = .none
            layer.damage.replacedPaint = .none
            pending[id] = layer.damage.flags.any() ? layer.damage : nil
            layer.damage = DamageState()
            if index.insert(layer, id: id) {
                if !changed.contains(id) { created.insert(id) }
            }
            noteChange(id, animating: !layer.animations.isEmpty)
        }
    }

    mutating func place(_ edit: LayerPlacement) {
        let id = edit.nodeId
        guard let prior = placements[id] ?? index.read(id, { Placement($0.model.properties) })
        else { return }
        let f = edit.frame
        var next = prior
        if edit.clipped {
            let empty = f.w <= 0 || f.h <= 0
            next.clip = RenderClip(
                rect: (0, 0, empty ? 0 : f.w, empty ? 0 : f.h),
                radii: (0, 0, 0, 0), antiAlias: true, transform: .identity)
        }
        next.position = Point2D(x: f.x, y: f.y)
        next.bounds = Bounds(w: f.w, h: f.h)
        var damage = pending[id] ?? DamageState()
        damage.replacedPaint = .none
        if next.bounds != prior.bounds {
            LayerPlacement.resize(
                to: next.bounds, clip: &next.clip, content: bindings[id], damage: &damage)
        }
        if next != prior {
            placements[id] = next
            damage.flags.property = true
        }
        if damage.flags.any() { pending[id] = damage }
        changed.insert(id)
    }

    mutating func update(_ id: UInt64, _ body: (inout Layer) -> Void) {
        var layer = self[id]!
        body(&layer)
        self[id] = layer
    }

    /// Apply after validation. Repeated replacements accumulate local
    /// damage until publication. Any ordinary write invalidates the proof
    /// that the preceding revision has identical geometry.
    mutating func replacePaint(_ edits: [PaintReplacement]) {
        guard !edits.isEmpty else { return }
        let capacity = min(count, edits.count)
        if changed.capacity < capacity { changed.reserveCapacity(capacity) }
        if pending.capacity < capacity { pending.reserveCapacity(capacity) }
        for edit in edits {
            let id = edit.nodeId
            guard case .paint(let old) = bindings[id] else { preconditionFailure() }
            if old != edit.paint { bindings[id] = .paint(edit.paint) }
            var initial = DamageState()
            if changed.insert(id).inserted { initial.replacedPaint = old }
            pending[id, default: initial].markContent(
                edit.damage, from: edit.damage == nil ? [] : [old])
        }
    }

    private mutating func noteChange(_ id: UInt64, animating: Bool) {
        changed.insert(id)
        if (animating || !animated.isEmpty) && animating != animated.contains(id) {
            if animating { animated.insert(id) } else { animated.remove(id) }
        }
    }

    mutating func removeValue(forKey id: UInt64) -> Layer? {
        guard let stable = index.remove(id) else { return nil }
        let layer = joined(stable)
        if placements.contains(id) { placements[id] = nil }
        bindings[id] = nil
        pending[id] = nil
        noteChange(id, animating: false)
        if created.remove(id) != nil { changed.remove(id) }
        return layer
    }

    mutating func drainChanges() -> (changed: Set<UInt64>, damage: [UInt64: DamageState]) {
        created = []
        defer {
            changed = []
            pending = [:]
        }
        // Transfer the accumulated journal intact. Property-only writes
        // participate in compilation but need no content damage.
        let excluded = pending.compactMap { id, damage in
            damage.flags.structure || damage.flags.content ? nil : id
        }
        if excluded.count == pending.count { return (changed, [:]) }
        for id in excluded { pending[id] = nil }
        return (changed, pending)
    }
}
