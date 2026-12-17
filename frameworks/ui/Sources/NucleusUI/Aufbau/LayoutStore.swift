/// A slot survives native reorder and dense compaction. Generations come
/// from the UI context so even a transfer to a different store is distinct.
struct LayoutToken: Equatable {
    let slot: Int
    let generation: UInt64
}

@MainActor
struct LayoutAttachment {
    let store: LayoutStore
    let token: LayoutToken
}

/// The native hierarchy owns the views. This index owns only derived data.
@MainActor
final class LayoutStore {
    weak var root: View?
    var hasQueries = false

    // A traversal takes its buffers out of the store before any callbacks.
    // Nested work sees empty buffers. Returned capacities are bounded by
    // both the live tree size and a fixed ceiling for exceptional depths.
    var sizingScratch = SizingScratch()
    var placementScratch = PlacementScratch()
    var pendingPath = UniqueArray<View>()
    var planScratch = LayoutPass()
    var lastRootInput: (LayoutToken, LayoutProposal)?
    var sizingLimit: Int { min(256 * 1024, max(4096, count * 512)) }
    var placementLimit: Int { min(64 * 1024, max(4096, count * 512)) }
    var pathLimit: Int { min(256, max(8, count)) }
    var scratchBytes: Int {
        sizingScratch.bufferBytes + placementScratch.bufferBytes + planScratch.bytes
            + pendingPath.capacity * MemoryLayout<View>.stride
    }

    struct Child {
        let nativeIndex: Int
        let token: LayoutToken
    }

    struct Record {
        let token: LayoutToken
        var rules: LayoutRules
        var revision: UInt64 = 0
        var children: [Child] = []
        var state = LayoutState()
    }

    // Grow small roots on demand. Beyond the first page only the page
    // directory moves on growth. A removal returns each emptied page.
    private struct Records: ~Copyable {
        private static let width = 64
        private var pages = UniqueArray<[Record]>()
        // Live slots contain dense indices. Vacancies link to the next free
        // slot using its complement, with slots.count as the end sentinel.
        var slots = UniqueArray<Int>()
        private(set) var count = 0

        subscript(index: Int) -> Record {
            _read { yield pages[index / Self.width][index % Self.width] }
            _modify { yield &pages[index / Self.width][index % Self.width] }
        }

        mutating func withState<Result>(
            _ token: LayoutToken, _ body: (inout LayoutState) -> Result
        ) -> Result {
            let index = slots[token.slot]
            assert(self[index].token == token)
            return body(&self[index].state)
        }

        mutating func append(_ record: consuming Record) {
            if count % Self.width == 0 {
                var page: [Record] = []
                if count > 0 { page.reserveCapacity(Self.width) }
                pages.append(page)
            }
            pages[count / Self.width].append(record)
            count += 1
        }

        mutating func removeLast() -> Record {
            count -= 1
            let last = pages.count - 1
            let record = pages[last].removeLast()
            if pages[last].isEmpty {
                pages.removeLast()
                if pages.capacity > 8, pages.count <= pages.capacity / 4 {
                    pages.setCapacity(pages.count * 2)
                }
            } else if last == 0, count <= pages[0].capacity / 4, pages[0].capacity > 8 {
                pages[0] = pages[0].map { $0 }
            }
            return record
        }

        var capacityBytes: Int {
            var bytes = pages.capacity * MemoryLayout<[Record]>.stride
            for page in pages {
                bytes += page.capacity * MemoryLayout<Record>.stride
                for record in page {
                    bytes += record.children.capacity * MemoryLayout<Child>.stride
                }
            }
            return bytes
        }
    }

    private var records = Records()
    private var firstFree = 0

    init(root: View) {
        self.root = root
    }

    func insert(_ view: View, result: LayoutResult? = nil, rules: LayoutRules? = nil) {
        let slot = firstFree
        if slot == records.slots.count {
            firstFree += 1
            records.slots.append(records.count)
        } else {
            firstFree = ~records.slots[slot]
            records.slots[slot] = records.count
        }
        let token = LayoutToken(slot: slot, generation: view.uiContext.allocateGeneration())
        let rules = rules ?? view.compileLayoutRules()
        records.append(Record(token: token, rules: rules))
        records[records.count - 1].state.result = result
        view.layoutAttachment = LayoutAttachment(store: self, token: token)
    }

    func remove(_ token: LayoutToken) {
        let index = records.slots[token.slot]
        precondition(records[index].token == token)
        let last = records.removeLast()
        if index != records.count {
            records.slots[last.token.slot] = index
            records[index] = last
        }
        records.slots[token.slot] = ~firstFree
        firstFree = token.slot
        if records.count.nonzeroBitCount <= 1 {
            if sizingScratch.bufferBytes > sizingLimit { sizingScratch = SizingScratch() }
            if planScratch.bytes > sizingLimit { planScratch = LayoutPass() }
            if placementScratch.bufferBytes > placementLimit {
                placementScratch = PlacementScratch()
            }
            if pendingPath.capacity > pathLimit { pendingPath = UniqueArray() }
        }
        if records.slots.capacity > 16, records.count <= records.slots.capacity / 4,
            records.count.nonzeroBitCount <= 1, records.slots[records.slots.count - 1] < 0
        {
            // Survivors may have high slot numbers. Keep those identifiers
            // stable, but discard the vacant tail and rebuild its free list.
            while !records.slots.isEmpty, records.slots[records.slots.count - 1] < 0 {
                records.slots.removeLast()
            }
            records.slots.setCapacity(records.slots.count)
            firstFree = records.slots.count
            for slot in records.slots.indices.reversed() where records.slots[slot] < 0 {
                records.slots[slot] = ~firstFree
                firstFree = slot
            }
        }
    }

    func denseIndex(_ token: LayoutToken) -> Int? {
        guard records.slots.indices.contains(token.slot) else { return nil }
        let index = records.slots[token.slot]
        return index >= 0 && records[index].token == token ? index : nil
    }

    func rules(_ token: LayoutToken) -> LayoutRules {
        let index = records.slots[token.slot]
        assert(records[index].token == token)
        return records[index].rules
    }

    func updateRules(_ token: LayoutToken, _ rules: LayoutRules) {
        let index = records.slots[token.slot]
        assert(records[index].token == token)
        records[index].rules = rules
    }

    func withState<Result>(_ token: LayoutToken, _ body: (inout LayoutState) -> Result) -> Result {
        // Only the current attachment may borrow. Callbacks and structural
        // edits run outside this access. Queued work must validate first.
        records.withState(token, body)
    }

    func updateChildren(of parent: View, appending child: View? = nil) {
        let index = records.slots[parent.layoutAttachment!.token.slot]
        // Native order already supplies a range of attached slots in
        // pure containers. Trailing manual children leave it intact.
        if parent.layoutMemberCount == parent.childViews.count || parent.layoutMemberCount == 0 {
            if !parent.layoutUsesNativePrefix { records[index].children = [] }
            parent.layoutUsesNativePrefix = true
        } else if !parent.layoutUsesNativePrefix, let child,
            records[index].revision == parent.layoutRevision,
            records[index].children.count + 1 == parent.layoutMemberCount,
            parent.childViews.last === child
        {
            records[index].children.append(
                Child(
                    nativeIndex: parent.childViews.count - 1, token: child.layoutAttachment!.token))
        } else {
            rebuildChildren(of: parent, at: index)
        }
        parent.layoutRevision += 1
        records[index].revision = parent.layoutRevision
    }

    private func rebuildChildren(of parent: View, at index: Int) {
        var children: [Child] = []
        children.reserveCapacity(parent.layoutMemberCount)
        for (offset, view) in parent.childViews.enumerated() where view.childSlot.participates {
            let attachment = view.layoutAttachment!
            precondition(attachment.store === self)
            children.append(Child(nativeIndex: offset, token: attachment.token))
        }
        precondition(children.count == parent.layoutMemberCount)
        parent.layoutUsesNativePrefix = false
        records[index].children = children
        records[index].revision = parent.layoutRevision
    }

    func child(of parent: View, at ordinal: Int) -> View {
        let index = records.slots[parent.layoutAttachment!.token.slot]
        if records[index].revision != parent.layoutRevision {
            rebuildChildren(of: parent, at: index)
        }
        let entry = records[index].children[ordinal]
        let child = parent.childViews[entry.nativeIndex]
        precondition(child.layoutAttachment?.token == entry.token)
        return child
    }

    var count: Int { records.count }

    var capacityBytes: Int {
        records.capacityBytes + records.slots.capacity * MemoryLayout<Int>.stride
    }
}

extension View {
    /// A manual view needs no solver storage until it acquires members
    /// or is explicitly queried by the solver.
    func ensureLayoutAttachment() -> LayoutAttachment {
        if let layoutAttachment { return layoutAttachment }
        LayoutStore(root: self).insert(self)
        return layoutAttachment!
    }

    func attachLayoutChild(_ child: View) {
        // Wrapping a subtree in a new parent must remain constant work
        // even when a deep hierarchy is built from the leaf up.
        if layoutAttachment == nil, let existing = child.layoutAttachment,
            !existing.store.hasQueries,
            existing.store.root === child
        {
            existing.store.root = self
            existing.store.insert(self)
        } else {
            child.moveLayout(to: ensureLayoutAttachment().store)
        }
        layoutMemberCount += 1
        layoutMembershipChanged(appending: child)
    }

    func detachLayoutChild(_ child: View) {
        layoutMemberCount -= 1
        child.childSlot = .ordinary
        child.moveLayout(to: LayoutStore(root: child))
        if child.layoutMemberCount > 0 { child.layoutNeedsUpdate = true }
    }

    /// Preserve the last published geometry for comparison. All other
    /// data depends on the old root, including ordinals and pending work.
    private func moveLayout(to destination: LayoutStore) {
        if layoutMemberCount == 0 {
            transferRecord(to: destination)
            return
        }
        var stack = [self]
        transferRecord(to: destination)
        while let parent = stack.popLast() {
            for child in parent.childViews where child.childSlot.participates {
                child.transferRecord(to: destination)
                if child.layoutMemberCount > 0 { stack.append(child) }
            }
            destination.updateChildren(of: parent)
        }
    }

    private func transferRecord(to destination: LayoutStore) {
        let result = layoutResult
        var rules: LayoutRules?
        if let old = layoutAttachment {
            rules = old.store.rules(old.token)
            #if LAYOUT_DIAGNOSTICS
            old.store.withState(old.token) { $0.countInvalidated(includePrimary: true) }
            #endif
            old.store.remove(old.token)
        }
        destination.insert(self, result: result, rules: rules)
    }

    /// A surviving child of a destroyed root has no owning parent. Its
    /// first independent operation gives it a fresh connected store.
    func restoreOrphanedLayout() {
        if let attachment = layoutAttachment, attachment.store.root == nil {
            moveLayout(to: LayoutStore(root: self))
        }
    }
}
