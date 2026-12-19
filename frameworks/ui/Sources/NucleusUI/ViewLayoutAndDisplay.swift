#if canImport(Tracy)
internal import Tracy
#endif

// Keep short hook schedules local. Only a wider pending frontier
// needs a buffer. A callback can detach any remaining entry.
@MainActor
private struct LayoutWork: ~Copyable {
    @MainActor
    struct Entry {
        let view: View
        let generation: UInt64

        init(_ view: View) {
            self.view = view
            generation = view.attachmentGeneration
        }
    }

    private var local: InlineArray<4, Entry?> = .init(repeating: nil)
    private var count = 0
    private var spill = UniqueArray<Entry>()

    mutating func append(_ child: View) {
        let entry = Entry(child)
        if count < local.count {
            local[count] = entry
            count += 1
        } else {
            if spill.capacity == 0 { spill.reserveCapacity(local.count * 2) }
            spill.append(entry)
        }
    }

    mutating func popLast() -> Entry? {
        if !spill.isEmpty { return spill.removeLast() }
        guard count > 0 else { return nil }
        count -= 1
        let entry = local[count]
        local[count] = nil
        return entry
    }
}

// Store identities, never children. Resolve order at drain time so edits
// before a flush can reorder or remove a pending branch. Dense batches
// use native order directly instead of building and sorting a second list.
@MainActor
struct LayoutSchedule {
    var slot: View.ChildSlot = .ordinary
    var needsLayout = false
    private var first: ViewID?
    private var others: [ViewID] = []
    private var dense = false
    var hasPendingChildren: Bool { first != nil }
    var hasWork: Bool { needsLayout || hasPendingChildren }
    var isCleanRoot: Bool { !slot.participates && !hasWork }

    mutating func insert(_ id: ViewID, count: Int) {
        guard let first else {
            self.first = id
            return
        }
        guard !dense, first != id else { return }
        if (others.count + 2) * 8 >= count {
            dense = true
        } else {
            others.append(id)
        }
    }

    // No callback can run between these links. Stop before a hook or
    // fork so reentrant work still observes the normal drain order.
    private mutating func takeOnlyChild() -> ViewID? {
        guard !needsLayout, !dense, others.isEmpty, let first else { return nil }
        self.first = nil
        return first
    }

    // A single branch runs before every pending sibling. Keep it off
    // the stack, including at each ancestor along a deep edited path.
    fileprivate mutating func drain(_ parent: View, into work: inout LayoutWork) -> LayoutWork
        .Entry?
    {
        guard let first else { return nil }
        self.first = nil
        if dense {
            for child in parent.childViews.reversed()
            where child.layoutNeedsUpdate || child.subtreeLayoutNeedsUpdate {
                work.append(child)
            }
        } else if others.isEmpty {
            if let index = parent.indexOfChild(first) {
                var child = parent.childViews[index]
                while let id = child.layoutSchedule.takeOnlyChild() {
                    #if LAYOUT_DIAGNOSTICS
                    ViewLayoutDiagnostics.current.forwardedLinks += 1
                    #endif
                    guard let next = child.indexOfChild(id) else { return nil }
                    child = child.childViews[next]
                }
                return LayoutWork.Entry(child)
            }
        } else {
            others.append(first)
            others.sort { (parent.indexOfChild($0) ?? -1) > (parent.indexOfChild($1) ?? -1) }
            var previous: ViewID?
            for id in others where id != previous {
                if let index = parent.indexOfChild(id) {
                    work.append(parent.childViews[index])
                }
                previous = id
            }
        }
        dense = false
        others.removeAll(keepingCapacity: others.capacity <= parent.childViews.count)
        return nil
    }
}

extension View {
    public var needsIntrinsicContentSizeUpdate: Bool {
        intrinsicContentSizeNeedsUpdate
    }

    public var needsLayout: Bool { layoutNeedsUpdate }
    public var needsDisplay: Bool { displayNeedsUpdate }

    func scheduleLayoutChild(_ id: ViewID) {
        var node: View? = self
        var branch = id
        while let current = node {
            let queued = current.layoutSchedule.hasWork
            current.layoutSchedule.insert(branch, count: current.childViews.count)
            if queued { return }
            branch = current.id
            node = current.parentView
        }
    }

    package func markSubtreeNeedsDisplay() {
        var node: View? = self
        while let current = node, !current.subtreeDisplayNeedsUpdate {
            current.subtreeDisplayNeedsUpdate = true
            node = current.parentView
        }
    }

    package func invalidateDisplay(_ rect: Rect) {
        switch rect.coverage(of: bounds) {
        case .empty: return
        case .full: invalidateAllPaint()
        case .partial(let damage): invalidatePartialPaint(damage)
        }
        displayNeedsUpdate = true
        if !uiContext.frameRequestPending { uiContext.requestFrame() }
        if let parent = invalidationParent, !parent.subtreeDisplayNeedsUpdate {
            parent.markSubtreeNeedsDisplay()
        }
    }

    /// Resolves the connected layout once before invoking manual layout hooks.
    public func layoutIfNeeded() {
        // A nonparticipant is its own scheduling root. A clean member
        // can still have work pending elsewhere in its connected tree.
        guard !layoutSchedule.isCleanRoot, !uiContext.deferringLayoutChanges else { return }
        if childSlot.participates {
            let root = layoutRoot
            if root.layoutSchedule.hasWork { root.drainLayout() }
        } else {
            drainLayout()
        }
    }

    private func drainLayout() {
        #if canImport(Tracy)
        let schedule = Trace.enabled ? Trace.beginZone("nucleus.layout.schedule") : nil
        defer { schedule?.end() }
        #endif
        var work = LayoutWork()
        var next: LayoutWork.Entry? = LayoutWork.Entry(self)
        while true {
            // A hook may have scheduled a branch after its parent drained.
            guard let entry = next ?? work.popLast() else {
                if !subtreeLayoutNeedsUpdate { return }
                next = LayoutWork.Entry(self)
                continue
            }
            next = nil
            let view = entry.view
            let generation = entry.generation
            guard view.attachmentGeneration == generation else { continue }
            #if LAYOUT_DIAGNOSTICS
            ViewLayoutDiagnostics.current.schedulerVisits += 1
            #endif
            guard view.layoutSchedule.hasWork else {
                continue
            }
            if view.layoutNeedsUpdate {
                view.layoutNeedsUpdate = false
                view.intrinsicContentSizeNeedsUpdate = false
                if view.layoutMemberCount > 0 && !view.childSlot.participates {
                    view.solveLayout()
                    // A callback can queue edits that schedule another solve.
                    if view.layoutNeedsUpdate {
                        next = entry
                        continue
                    }
                }
                #if LAYOUT_PHASES
                let start = ContinuousClock.now
                #endif
                view.layout()
                #if LAYOUT_PHASES
                ViewLayoutDiagnostics.current.hooks += start.duration(to: .now)
                #elseif LAYOUT_DIAGNOSTICS
                ViewLayoutDiagnostics.current.layout(view)
                #endif
            }
            if view.subtreeLayoutNeedsUpdate, view.attachmentGeneration == generation {
                next = view.layoutSchedule.drain(view, into: &work)
            }
        }
    }

    public func displayIfNeeded() {
        guard !uiContext.deferringLayoutChanges else { return }
        var work: [View] = [self]
        while let view = work.popLast() {
            guard view.displayNeedsUpdate || view.subtreeDisplayNeedsUpdate else {
                continue
            }
            if view.displayNeedsUpdate {
                let requestedDamage = view.takePaintDamage()
                view.displayNeedsUpdate = false
                let context = GraphicsContext(
                    textSystem: view.uiContext.services.textSystem)
                var style = view.storedStyle
                if style.border.isEmpty { style.cornerRadius = .zero }
                if style.backgroundColor != nil || !style.border.isEmpty {
                    let bounds = view.bounds
                    context.retain(&view.styleVisual, StyleInputs(style: style, size: bounds.size))
                    {
                        style.draw(in: $0, bounds: bounds)
                    }
                } else {
                    view.styleVisual = nil
                }
                view.draw(in: context)
                view.drawFocusRing(in: context)
                view.finishPaint(context.recording, damage: requestedDamage)
            }
            view.subtreeDisplayNeedsUpdate = false
            work.append(contentsOf: view.childViews.reversed())
        }
    }
}
