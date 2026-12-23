/// A compressed radix tree over the layer ID. Each four-bit digit names
/// a slot in a packed page. Consecutive IDs share one leaf. Skipping common
/// prefixes bounds the path to sixteen pages even for sparse 64-bit IDs.
package struct LayerTable: Sendable {
    private struct Page: Sendable {
        var prefix: UInt64 = 0
        var shift = 0
        var occupied: UInt32 = 0
        var records: [Layer] = []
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

        func lookup(_ id: UInt64) -> Layer? {
            let mask = bit(id)
            guard covers(id), occupied & mask != 0 else { return nil }
            let slot = offset(mask)
            return shift == 0 ? records[slot] : branches[slot].lookup(id)
        }

        mutating func update(_ id: UInt64, _ body: (inout Layer) -> Void) {
            let mask = bit(id)
            precondition(covers(id) && occupied & mask != 0)
            let slot = offset(mask)
            if shift == 0 { body(&records[slot]) } else { branches[slot].update(id, body) }
        }

        mutating func insert(_ layer: Layer, id: UInt64) -> Bool {
            if occupied == 0 {
                self = Page(prefix: id, occupied: 1 << (id & 15), records: [layer])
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
                if fresh { records.insert(layer, at: slot) } else { records[slot] = layer }
                return fresh
            }
            if fresh { branches.insert(Page(), at: slot) }
            return branches[slot].insert(layer, id: id)
        }

        mutating func remove(_ id: UInt64) -> Layer? {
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

        func visit(_ body: (UInt64, Layer) -> Void) {
            for layer in records { body(layer.id, layer) }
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
                    if LayerTable.sharesStorage(records, other.records) { return }
                } else if LayerTable.sharesStorage(branches, other.branches) {
                    return
                }
            }
            for layer in records { ids.insert(layer.id) }
            for child in branches { child.collectDetached(from: other, into: &ids) }
        }
    }

    /// Recover skipped publications without retaining a delta log. Walk
    /// both ways to include tombstones as well as insertions.
    package func detachedIDs(from old: Self) -> Set<UInt64> {
        var ids = Set<UInt64>()
        root.collectDetached(from: old.root, into: &ids)
        old.root.collectDetached(from: root, into: &ids)
        return ids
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
                    bytes += UInt64(page.records.count * MemoryLayout<Layer>.stride)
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
    func capture(in storage: SnapshotStorage, into keys: inout [SnapshotStorage.Key]) {
        func visit(_ page: Page, _ keys: inout [SnapshotStorage.Key]) {
            if page.shift == 0 {
                storage.buffer(page.records, page: true, into: &keys) { children in
                    for layer in page.records {
                        layer.children.capture(in: storage, into: &children)
                        storage.buffer(layer.animations, into: &children)
                        storage.buffer(layer.presentation.linked.entries, into: &children)
                        storage.buffer(
                            layer.presentation.backgroundEffectRegions.rects, into: &children)
                        storage.capture(layer.presentedContent(), into: &children)
                    }
                }
            } else {
                storage.buffer(page.branches, page: true, into: &keys) { children in
                    for branch in page.branches { visit(branch, &children) }
                }
            }
        }
        visit(root, &keys)
    }

    private var root = Page()
    package private(set) var count = 0
    package var isEmpty: Bool { count == 0 }
    private(set) var changed = Set<UInt64>()
    // IDs born and removed before the next publication have no reader.
    // Keep tombstones only for records that could be in the prior scene.
    private var created = Set<UInt64>()
    private(set) var animated = Set<UInt64>()

    package var keys: [UInt64] {
        var result = [UInt64]()
        result.reserveCapacity(count)
        root.visit { id, _ in result.append(id) }
        return result
    }

    package var values: [Layer] {
        var result = [Layer]()
        result.reserveCapacity(count)
        root.visit { _, layer in result.append(layer) }
        return result
    }

    func contains(_ id: UInt64) -> Bool { root.contains(id) }
    func index(forKey id: UInt64) -> UInt64? { root.contains(id) ? id : nil }

    package subscript(_ id: UInt64) -> Layer? {
        get { root.lookup(id) }
        set {
            guard let layer = newValue else {
                _ = removeValue(forKey: id)
                return
            }
            precondition(layer.id == id)
            if root.insert(layer, id: id) {
                count += 1
                if !changed.contains(id) { created.insert(id) }
            }
            noteChange(id, animating: !layer.animations.isEmpty)
        }
    }

    mutating func update(_ id: UInt64, _ body: (inout Layer) -> Void) {
        var animating = false
        root.update(id) { layer in
            body(&layer)
            animating = !layer.animations.isEmpty
        }
        noteChange(id, animating: animating)
    }

    private mutating func noteChange(_ id: UInt64, animating: Bool) {
        changed.insert(id)
        if (animating || !animated.isEmpty) && animating != animated.contains(id) {
            if animating { animated.insert(id) } else { animated.remove(id) }
        }
    }

    mutating func removeValue(forKey id: UInt64) -> Layer? {
        guard let layer = root.remove(id) else { return nil }
        count -= 1
        noteChange(id, animating: false)
        if created.remove(id) != nil { changed.remove(id) }
        return layer
    }

    mutating func drainChanges(_ consume: (UInt64, DamageState) -> Void) -> Set<UInt64> {
        created = []
        let ids = changed
        changed = []
        for id in ids {
            guard let damage = root.lookup(id)?.damage, damage.flags.any() else { continue }
            if damage.flags.structure || damage.flags.content { consume(id, damage) }
            root.update(id) { $0.damage = DamageState() }
        }
        return ids
    }
}
