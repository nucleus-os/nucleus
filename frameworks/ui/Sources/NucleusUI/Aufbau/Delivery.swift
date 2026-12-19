import NucleusGeometry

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
        visit { node, parent, _, frame in body(node, parent, frame) }
    }

    @inline(always)
    fileprivate func visit(_ body: (borrowing View, View?, Int, LayoutFrame) -> Void) {
        guard let attachment = owner.layoutAttachment, attachment.token.generation == generation
        else { return }
        let store = attachment.store
        if start < 0 {
            if let frame = store.committedFrame(of: owner) {
                #if LAYOUT_DIAGNOSTICS
                LayoutDiagnostics.current.isolatedFrameReads += 1
                #endif
                body(owner, owner.parentView, -1, frame)
            }
            return
        }
        let children = owner.childViews
        for index in Int(start)..<Int(end) {
            // Structural edits are deferred during delivery. A revision
            // change invalidates the remaining indices even on a reorder.
            guard owner.layoutRevision == revision else { return }
            // A current native ordinal names a live member. Its attachment
            // already holds the slot binding. Compaction only moves the
            // record behind that slot. End the read before calling out.
            guard let frame = store.committedFrame(of: children[index]) else { continue }
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.current.memberFrameReads += 1
            #endif
            body(children[index], owner, index, frame)
        }
    }
}

// Only the active pass holds strong references. The root keeps the empty
// allocation between passes, including while delayed edits are drained.
@MainActor
struct LayoutChanges: ~Copyable {
    // A large mount can exceed the retention limit. Keep the next
    // isolated edit or sibling run local until another entry arrives.
    private var single: LayoutDelivery?
    private var entries = UniqueArray<LayoutDelivery>()
    var bytes: Int { entries.capacity * MemoryLayout<LayoutDelivery>.stride }

    mutating func append(_ node: View) {
        append(LayoutDelivery(node))
    }

    private mutating func append(_ entry: LayoutDelivery) {
        if entries.capacity == 0 && single == nil {
            single = entry
            return
        }
        #if LAYOUT_PHASES
        let live = single == nil ? entries.count : 1
        let growth = live >= entries.capacity ? ContinuousClock.now : nil
        #endif
        if let single {
            entries.reserveCapacity(2)
            entries.append(single)
            self.single = nil
        }
        entries.append(entry)
        #if LAYOUT_PHASES
        LayoutDiagnostics.growth(growth, live: live, stride: MemoryLayout<LayoutDelivery>.stride)
        #endif
    }

    // The active parent has already advanced past this child. Its revision
    // is fixed for placement. A descendant that published in between ends
    // the previous run, even when the ordinals are adjacent.
    @inline(always)
    mutating func appendChild(_ node: View, in work: inout PlacementScratch) {
        let top = work.frames.count - 1
        let index = work.frames[top].index - 1
        if extend(work.frames[top].deliveryIndex, at: index) { return }
        let parent = work.nodes[top]
        guard parent.layoutUsesNativePrefix else {
            append(node)
            return
        }
        work.frames[top].deliveryIndex = beginRun(parent, at: index)
    }

    @inline(always)
    mutating func appendNative(_ parent: View, at index: Int, run cursor: inout Int32) {
        if !extend(cursor, at: index) { cursor = beginRun(parent, at: index) }
    }

    @inline(always)
    private mutating func extend(_ cursor: Int32, at index: Int) -> Bool {
        let run = Int(cursor)
        if run == 0, let single, Int(single.end) == index {
            self.single!.end += 1
            return true
        }
        if run >= 0, run == entries.count - 1, Int(entries[run].end) == index {
            entries[run].end += 1
            return true
        }
        return false
    }

    private mutating func beginRun(_ parent: View, at index: Int) -> Int32 {
        let cursor = single == nil ? Int32(entries.count) : 1
        append(LayoutDelivery(parent, child: index))
        return cursor
    }

    func forEach(_ body: (View, View?, LayoutFrame) -> Void) {
        single?.forEach(body)
        for entry in entries { entry.forEach(body) }
    }

    // Finish the native translation range before any override. It can
    // read or publish the prefix, or decline to apply its own frame.
    func deliver(to root: View) {
        let context = root.uiContext
        func apply(_ entry: LayoutDelivery) {
            if entry.start < 0 && entry.owner === root { return }
            if entry.start >= 0 { context.selectDeliveryParent(entry.owner) }
            var run = View.TranslationRun()
            entry.visit { node, parent, index, frame in
                guard parent?.isArrangedSubviewExiting(node) != true else {
                    entry.owner.finishTranslations(&run)
                    return
                }
                #if LAYOUT_DIAGNOSTICS
                ViewLayoutDiagnostics.current.arrange(node)
                #endif
                if entry.end - entry.start > 1, type(of: node) == View.self,
                    entry.owner.acceptTranslation(node, at: index, to: frame, run: &run)
                {
                    return
                }
                if run.start != run.end { entry.owner.finishTranslations(&run) }
                if index < 0 { context.selectDeliveryParent(parent) }
                #if LAYOUT_PHASES
                let start = ContinuousClock.now
                #endif
                context.arrange(
                    node, at: index,
                    in: Rect(
                        x: frame.x, y: frame.y,
                        width: frame.size.width, height: frame.size.height))
                #if LAYOUT_PHASES
                ViewLayoutDiagnostics.current.arranging += start.duration(to: .now)
                #endif
            }
            if run.start != run.end { entry.owner.finishTranslations(&run) }
        }
        context.withFrameDelivery(in: root.window) {
            if let single { apply(single) }
            for entry in entries { apply(entry) }
        }
    }

    consuming func recycle(in store: LayoutStore) {
        guard bytes > 0, bytes <= store.placementLimit else { return }
        entries.removeAll()
        store.deliveryScratch = consume self
    }

    #if LAYOUT_DIAGNOSTICS
    func record(in stats: ViewLayoutDiagnostics) {
        stats.deliveryBytes = max(stats.deliveryBytes, bytes)
        func countEntry(_ entry: LayoutDelivery) {
            let count = Int(entry.end - entry.start)
            stats.changed += count
            if count == 1 {
                stats.isolatedChanges += 1
            } else {
                stats.siblingRanges += 1
            }
        }
        if let single { countEntry(single) }
        for entry in entries { countEntry(entry) }
    }
    #endif
}
