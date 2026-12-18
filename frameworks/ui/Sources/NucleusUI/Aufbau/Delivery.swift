// Native child indices identify a run only for this attachment and this
// membership revision. Mixed slots and changes without a known parent
// keep the exact view and its attachment instead.
@MainActor
struct LayoutDelivery {
    fileprivate let owner: View
    private let generation: UInt64
    fileprivate let revision: UInt64
    // UIContext limits the entire view namespace to fewer than 2^31 views.
    fileprivate let start: Int32
    fileprivate var end: Int32

    init(_ view: View, child: Int = -1) {
        owner = view
        generation = view.layoutAttachment!.token.generation
        revision = view.layoutRevision
        start = Int32(child)
        end = start + 1
    }

    func forEach(_ body: (View, View?, LayoutFrame) -> Void) {
        guard let attachment = owner.layoutAttachment, attachment.token.generation == generation
        else { return }
        let store = attachment.store
        if start < 0 {
            if let frame = store.committedFrame(attachment.token) {
                body(owner, owner.parentView, frame)
            }
            return
        }
        guard owner.layoutRevision == revision else { return }
        let children = owner.childViews
        for index in Int(start)..<Int(end) {
            // Structural edits are deferred during delivery. A revision
            // change invalidates the remaining indices even on a reorder.
            guard owner.layoutRevision == revision else { return }
            let child = children[index]
            guard let current = child.layoutAttachment, current.store === store,
                let frame = store.committedFrame(current.token)
            else { continue }
            body(child, owner, frame)
        }
    }
}

// Only the active pass holds strong references. The root keeps the empty
// allocation between passes, including while delayed edits are drained.
@MainActor
struct LayoutChanges: ~Copyable {
    private var entries = UniqueArray<LayoutDelivery>()
    var bytes: Int { entries.capacity * MemoryLayout<LayoutDelivery>.stride }

    mutating func append(_ node: View) {
        entries.append(LayoutDelivery(node))
    }

    // The active parent has already advanced past this child. Its revision
    // is fixed for placement. A descendant that published in between ends
    // the previous run, even when the ordinals are adjacent.
    @inline(always)
    mutating func appendChild(_ node: View, in work: inout PlacementScratch) {
        let top = work.frames.count - 1
        let index = work.frames[top].index - 1
        let run = Int(work.frames[top].deliveryIndex)
        if run >= 0, run == entries.count - 1, Int(entries[run].end) == index {
            entries[run].end += 1
            return
        }
        let parent = work.nodes[top]
        guard parent.layoutUsesNativePrefix else {
            append(node)
            return
        }
        work.frames[top].deliveryIndex = Int32(entries.count)
        #if LAYOUT_PHASES
        let growth = entries.count == entries.capacity ? ContinuousClock.now : nil
        #endif
        entries.append(LayoutDelivery(parent, child: index))
        #if LAYOUT_PHASES
        LayoutDiagnostics.growth(
            growth, live: entries.count - 1, stride: MemoryLayout<LayoutDelivery>.stride)
        #endif
    }

    func forEach(_ body: (View, View?, LayoutFrame) -> Void) {
        for entry in entries { entry.forEach(body) }
    }

    consuming func recycle(in store: LayoutStore) {
        guard bytes > 0, bytes <= store.placementLimit else { return }
        entries.removeAll()
        store.deliveryScratch = consume self
    }

    #if LAYOUT_DIAGNOSTICS
    func record(in stats: ViewLayoutDiagnostics) {
        stats.deliveryBytes = max(stats.deliveryBytes, bytes)
        for entry in entries {
            let count = Int(entry.end - entry.start)
            stats.changed += count
            if count == 1 {
                stats.isolatedChanges += 1
            } else {
                stats.siblingRanges += 1
            }
        }
    }
    #endif
}
