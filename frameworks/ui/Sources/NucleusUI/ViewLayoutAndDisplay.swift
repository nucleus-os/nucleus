#if canImport(Tracy)
internal import Tracy
#endif

/// The siblings still to visit at each level of a layout pass. Keep shallow
/// schedules local: only a deeper tree needs a buffer.
@MainActor
private struct LayoutWork: ~Copyable {
    /// One parent's children as they were when it finished. A callback can
    /// detach any of them, and the list keeps them alive until it is done.
    @MainActor
    struct Level {
        let parent: ObjectIdentifier
        let children: [View]
        /// The positions to visit, or none for all of them.
        let chosen: [Int32]
        var next = 0

        /// The next child that is still here and still has work.
        mutating func advance() -> NodeView? {
            while next < (chosen.isEmpty ? children.count : chosen.count) {
                let index = chosen.isEmpty ? next : Int(chosen[next])
                next += 1
                let child = NodeView(children[index])
                if child.borrow({ $0.hasLayoutWork && $0.isChild(of: parent) }) { return child }
            }
            return nil
        }
    }

    private var local: InlineArray<4, Level?> = .init(repeating: nil)
    private var count = 0
    private var spill = UniqueArray<Level>()

    mutating func append(_ level: Level) {
        if count < local.count {
            local[count] = level
        } else {
            spill.append(level)
        }
        count += 1
    }

    /// The next view to visit. It stays valid until the next call.
    mutating func next() -> NodeView? {
        while count > 0 {
            let spilled = count - local.count - 1
            if spilled >= 0 {
                if let child = spill[spilled].advance() { return child }
                _ = spill.removeLast()
            } else {
                if let child = local[count - 1]!.advance() { return child }
                local[count - 1] = nil
            }
            count -= 1
        }
        return nil
    }
}

/// The children of a view with pending work at or below them. They are known
/// by position, the first here and any more in the view. After an edit moves
/// them, every child is asked instead, as when much of a wide parent has work.
@MainActor
struct PendingChildren {
    static let all = PendingChildren(first: .max)
    var first: Int32 = -1
    var dense: Bool { first == .max }
    var isEmpty: Bool { first < 0 }

    mutating func childrenMoved() { if !isEmpty { self = .all } }

    // Return true only for an additional sparse index. The common case
    // uses one word and never asks the view for overflow storage.
    mutating func needsOverflow(
        _ index: Int32, among count: Int, others: @autoclosure () -> Int
    ) -> Bool {
        if isEmpty {
            first = index
        } else if !dense, first != index {
            if count > 16 && (others() + 2) * 8 < count { return true }
            self = .all
        }
        return false
    }
}

extension View {
    fileprivate func addPendingLayout(_ index: Int32) {
        if pendingLayout.needsOverflow(
            index, among: childViews.count, others: otherPendingLayout.count)
        {
            otherPendingLayout.append(index)
        }
    }

    /// The only child with work, or nil when there are none or several.
    private var onlyPendingLayout: Int? {
        if pendingLayout.isEmpty || pendingLayout.dense { return nil }
        if childViews.count > 16, !otherPendingLayout.isEmpty { return nil }
        return Int(pendingLayout.first)
    }

    // A single branch runs before every pending sibling. Keep it off
    // the stack, including at each ancestor along a deep edited path.
    fileprivate func takePendingLayout(into work: inout LayoutWork) -> View? {
        if pendingLayout.isEmpty { return nil }
        if let only = onlyPendingLayout {
            pendingLayout = PendingChildren()
            var child = childViews[only]
            // No callback can run between these links. Stop before a hook or
            // fork so reentrant work still observes the normal drain order.
            while !child.layoutNeedsUpdate, let next = child.onlyPendingLayout {
                child.pendingLayout = PendingChildren()
                #if LAYOUT_DIAGNOSTICS
                ViewLayoutDiagnostics.current.forwardedLinks += 1
                #endif
                child = child.childViews[next]
            }
            return child
        }
        var chosen: [Int32] = []
        if !otherPendingLayout.isEmpty {
            swap(&chosen, &otherPendingLayout)
            if pendingLayout.dense {
                chosen = []
            } else {
                chosen.append(pendingLayout.first)
                chosen.sort()
            }
        }
        pendingLayout = PendingChildren()
        work.append(
            LayoutWork.Level(parent: ObjectIdentifier(self), children: childViews, chosen: chosen))
        return nil
    }
}

extension View {
    public var needsIntrinsicContentSizeUpdate: Bool {
        intrinsicContentSizeNeedsUpdate
    }

    public var needsLayout: Bool { layoutNeedsUpdate }
    public var needsDisplay: Bool { displayNeedsUpdate }

    func scheduleLayoutChild(_ child: View) {
        var index = child.siblingIndex
        var link = ViewLink(self)
        while let next = link.borrow({ current -> ViewLink? in
            let queued = current.hasLayoutWork
            current.addPendingLayout(index)
            if queued { return nil }
            index = current.siblingIndex
            return current.parentLink
        }), let next {
            link = next
        }
    }

    // Structural edits invalidate positions here. Above this view only
    // the path back to the root is affected.
    func markSubtreeNeedsDisplay() {
        let queued = subtreeDisplayNeedsUpdate
        pendingDisplay = .all
        if !queued { scheduleDisplay() }
    }

    private func scheduleDisplay() {
        var index = siblingIndex
        var link = parentLink
        while let next = link.borrow({ current -> ViewLink? in
            let queued = current.subtreeDisplayNeedsUpdate
            if current.pendingDisplay.needsOverflow(
                index, among: current.childViews.count, others: current.otherPendingDisplay.count)
            {
                current.otherPendingDisplay.append(index)
            }
            if queued { return nil }
            index = current.siblingIndex
            return current.parentLink
        }), let next {
            link = next
        }
    }

    package func invalidateDisplay(_ rect: Rect) {
        switch rect.coverage(of: bounds) {
        case .empty: return
        case .full: invalidateAllPaint()
        case .partial(let damage): invalidatePartialPaint(damage)
        }
        let queued = displayNeedsUpdate
        displayNeedsUpdate = true
        if !queued { scheduleDisplay() }
        if !uiContext.frameRequestPending { uiContext.requestFrame() }
    }

    /// Resolves the connected layout once before invoking manual layout hooks.
    public func layoutIfNeeded() {
        // A nonparticipant is its own scheduling root. A clean member
        // can still have work pending elsewhere in its connected tree.
        guard childSlot.participates || hasLayoutWork, !uiContext.deferringLayoutChanges
        else { return }
        if childSlot.participates {
            let root = layoutRoot
            if root.hasLayoutWork { root.drainLayout() }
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
        repeat {
            settleLayout(&work)
            while let child = work.next() { child.borrow { $0.settleLayout(&work) } }
            // A hook can schedule a branch after its parent finished.
        } while subtreeLayoutNeedsUpdate
    }

    /// Run this view's layout and hook, and then its pending children. An
    /// only child is handled here, several wait in `work`. A view that a
    /// callback moved elsewhere is left to its new parent.
    private func settleLayout(_ work: inout LayoutWork) {
        var view = self
        while true {
            let generation = view.attachmentGeneration
            #if LAYOUT_DIAGNOSTICS
            ViewLayoutDiagnostics.current.schedulerVisits += 1
            #endif
            guard view.hasLayoutWork else { return }
            if view.layoutNeedsUpdate {
                view.layoutNeedsUpdate = false
                view.intrinsicContentSizeNeedsUpdate = false
                if view.layoutMemberCount > 0 && !view.childSlot.participates {
                    view.solveLayout()
                    // A callback can queue edits that schedule another solve.
                    if view.layoutNeedsUpdate { continue }
                }
                #if LAYOUT_PHASES
                let start = ContinuousClock.now
                #endif
                view.trackLayout()
                #if LAYOUT_PHASES
                ViewLayoutDiagnostics.current.hooks += start.duration(to: .now)
                #elseif LAYOUT_DIAGNOSTICS
                ViewLayoutDiagnostics.current.layout(view)
                #endif
            }
            guard view.subtreeLayoutNeedsUpdate, view.attachmentGeneration == generation
            else { return }
            guard let child = view.takePendingLayout(into: &work) else { return }
            view = child
        }
    }

    public func displayIfNeeded() {
        guard !uiContext.deferringLayoutChanges, displayNeedsUpdate || subtreeDisplayNeedsUpdate
        else { return }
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
                view.trackDisplay(in: context)
                view.drawFocusRing(in: context)
                view.finishPaint(context.recording, damage: requestedDamage)
            }
            guard view.subtreeDisplayNeedsUpdate else { continue }
            let pending = view.pendingDisplay
            view.pendingDisplay = PendingChildren()
            if pending.dense {
                work.append(contentsOf: view.childViews.reversed())
            } else if view.otherPendingDisplay.isEmpty {
                work.append(view.childViews[Int(pending.first)])
            } else {
                view.otherPendingDisplay.append(pending.first)
                view.otherPendingDisplay.sort()
                for index in view.otherPendingDisplay.reversed() {
                    work.append(view.childViews[Int(index)])
                }
            }
            if !view.otherPendingDisplay.isEmpty { view.otherPendingDisplay = [] }
        }
    }
}
