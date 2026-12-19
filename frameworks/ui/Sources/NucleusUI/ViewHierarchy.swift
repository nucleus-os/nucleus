extension View {
    func canAdopt(_ child: View) -> Bool {
        child.uiContext === uiContext && child !== self
            && (child.childViews.isEmpty || !isDescendant(of: child))
    }

    /// The native order is also the layout order. A slot owns membership,
    /// never a second array of children that can survive reparenting.
    func children(in slot: ChildSlot) -> [View] {
        childViews.filter { $0.childSlot == slot }
    }

    func appendChild(_ child: View, in slot: ChildSlot) {
        if uiContext.deferringLayoutChanges {
            uiContext.layoutEdits.append { self.appendChild(child, in: slot) }
            return
        }
        guard canAdopt(child) else { return }
        let owner = child.parentView
        if owner === self && (child.childSlot == slot || child.childSlot != .ordinary) { return }
        insertValidatedSubview(child, at: childViews.count, owner: owner)
        // A detach, appearance or frame request callback can change ownership.
        guard child.parentView === self else { return }
        // Reattach the existing members before the new child joins
        // their slot. A retiring store cannot accept new records.
        if slot.participates, layoutAttachment?.store.retiring == true { _ = layoutRoot }
        child.childSlot = slot
        if slot.participates {
            attachLayoutChild(child)
        } else {
            layoutMembershipChanged()
        }
    }

    func removeChild(_ child: View, from slot: ChildSlot) {
        guard child.parentView === self, child.childSlot == slot else { return }
        child.removeFromSuperview()
    }

    /// Validate the whole edit before removing anything. Reorder only the
    /// specified slot, preserving private siblings and retained identities.
    func replaceChildren(_ desired: [View], in slot: ChildSlot) {
        if uiContext.deferringLayoutChanges {
            uiContext.layoutEdits.append { self.replaceChildren(desired, in: slot) }
            return
        }
        var positions: [ViewID: Int] = [:]
        positions.reserveCapacity(desired.count)
        var additions = 0
        for (index, child) in desired.enumerated() {
            guard canAdopt(child), positions.updateValue(index, forKey: child.id) == nil else {
                return
            }
            let owner = child.parentView
            if owner !== self { additions += 1 }
            if owner === self, child.childSlot != slot { return }
            if owner != nil, (slot == .foreign) != (child.childSlot == .foreign) {
                return
            }
        }
        let removed = childViews.filter { child in
            slot == child.childSlot && positions[child.id] == nil
        }
        if !removed.isEmpty { removeSubviews(removed) }
        // A fresh plain root with detached leaves has no intermediate
        // callbacks. Adopt in native order and schedule the list once.
        // Subclasses can observe each setNeedsLayout, even before layout.
        if additions > 1, additions == desired.count, childViews.isEmpty,
            slot.participates, type(of: self) == View.self, layoutAttachment == nil,
            parentView == nil, parentWindow == nil, !hasAppearanceOverrides,
            uiContext.frameRequestPending || uiContext.frameRequestHandler == nil,
            desired.allSatisfy({
                $0.parentView == nil && $0.parentWindow == nil && $0.owningViewController == nil
                    && $0.layoutAttachment == nil && $0.childSlot == .ordinary
            })
        {
            let attachment = ensureLayoutAttachment()
            attachment.store.reserveChildren(additions)
            // The verified positions already describe the complete group.
            // Keep independent array storage for later incremental edits.
            childViews.append(contentsOf: desired)
            childViewIndices = positions
            for child in desired {
                child.parentView = self
                child.childSlot = slot
                attachment.store.insert(child, parent: attachment.token)
                if child.layoutNeedsUpdate || child.subtreeLayoutNeedsUpdate {
                    scheduleLayoutChild(child.id)
                }
            }
            layoutMemberCount = additions
            markSubtreeNeedsDisplay()
            recordMutation(.structure)
            layoutMembershipChanged()
            return
        }
        if additions > 0 {
            let capacity = childViews.count + additions
            childViews.reserveCapacity(capacity)
            if capacity > Self.directChildLimit { childViewIndices.reserveCapacity(capacity) }
        }
        for child in desired where child.parentView !== self {
            appendChild(child, in: slot)
        }
        // Detach callbacks may have changed membership during the edit.
        guard childViews.count(where: { $0.childSlot == slot }) == desired.count,
            desired.allSatisfy({ $0.parentView === self && $0.childSlot == slot })
        else { return }
        var next = 0
        var firstChange: Int?
        var lastChange = 0
        for index in childViews.indices where childViews[index].childSlot == slot {
            defer { next += 1 }
            if childViews[index] === desired[next] { continue }
            childViews[index] = desired[next]
            if firstChange == nil { firstChange = index }
            lastChange = index
        }
        if let firstChange {
            reindexChildren(startingAt: firstChange, through: lastChange)
            recordMutation(.structure)
            layoutMembershipChanged(
                from: firstChange, keepingLast: childViews.count - lastChange - 1)
            markSubtreeNeedsDisplay()
        }
    }

    package func detachFromSwiftTree(
        clearOwningViewController: Bool = true
    ) {
        if uiContext.deferringLayoutChanges {
            uiContext.layoutEdits.append {
                self.detachFromSwiftTree(clearOwningViewController: clearOwningViewController)
            }
            return
        }
        if parentView != nil || parentWindow != nil {
            notifyRetainedHierarchyWillDetach()
        }
        window?.windowScene?.cancelInputSequences(capturedBy: self)
        if let parentView {
            guard let index = parentView.indexOfChild(id) else {
                preconditionFailure("attached child is absent from its parent index")
            }
            parentView.childViews.remove(at: index)
            parentView.childViewIndices[id] = nil
            parentView.reindexChildren(startingAt: index)
            if childSlot.participates { parentView.detachLayoutChild(self) }
            childSlot = .ordinary
            parentView.layoutMembershipChanged(
                from: index, keepingLast: parentView.childViews.count - index)
            parentView.recordMutation(.structure)
            parentView.markSubtreeNeedsDisplay()
        }
        parentWindow?.releaseRoot(self)
        if clearOwningViewController,
            let owningViewController,
            owningViewController.rootView === self
        {
            owningViewController.clearLoadedView()
        }
        parentView = nil
        parentWindow = nil
        if clearOwningViewController {
            owningViewController = nil
        }
    }

    package func notifyRetainedHierarchyWillDetach() {
        if let transaction = parentView?.removalTransaction, transaction.exiting === self {
            transaction.cancel()
        }
        removalTransaction?.cancel()
        attachmentGeneration = uiContext.allocateGeneration()
        if isFocused { window?.detachFirstResponder(self) }
        cancelOwnedObservations()
        if let owningViewController,
            owningViewController.rootView === self
        {
            owningViewController.cancelOwnedObservations()
        }
        retainedHierarchyWillDetach()
        for child in childViews {
            child.notifyRetainedHierarchyWillDetach()
        }
    }

    public var superview: View? { parentView }
    public var subviews: [View] { childViews }

    public var window: Window? {
        var node: View? = self
        while let current = node {
            if let window = current.parentWindow { return window }
            node = current.parentView
        }
        return nil
    }

    // While siblings arrive in identity order the first ID and native
    // count are a complete index. Bound the cost of materializing it on
    // a gap or reorder. Wide parents keep constant-time sparse updates.
    private static let directChildLimit = 8

    func indexOfChild(_ id: ViewID) -> Int? {
        if !childViewIndices.isEmpty { return childViewIndices[id] }
        guard let first = childViews.first else { return nil }
        // An ID below the range wraps above every possible child count.
        let offset = id.rawValue &- first.id.rawValue
        return offset < UInt64(childViews.count) ? Int(offset) : nil
    }

    func appendNativeChild(_ child: View) {
        let index = childViews.count
        if index == 1 { childViews.reserveCapacity(4) }
        if index > 0 {
            if childViewIndices.isEmpty {
                if index >= Self.directChildLimit
                    || child.id.rawValue != childViews[0].id.rawValue + UInt64(index)
                {
                    childViewIndices.reserveCapacity(max(4, index + 1))
                    reindexChildren(startingAt: 0)
                }
            }
            if !childViewIndices.isEmpty { childViewIndices[child.id] = index }
        }
        childViews.append(child)
    }

    func reindexChildren(startingAt start: Int, through last: Int? = nil) {
        guard start < childViews.endIndex else { return }
        // A materialized index already knows both unchanged ends.
        let build = childViewIndices.isEmpty
        let end = build ? childViews.endIndex : last.map { $0 + 1 } ?? childViews.endIndex
        childViewIndices.reserveCapacity(childViews.count)
        for index in (build ? 0 : start)..<end {
            let child = childViews[index]
            childViewIndices[child.id] = index
        }
    }

    package func isDescendant(of ancestor: View) -> Bool {
        var node = parentView
        while let current = node {
            if current === ancestor { return true }
            node = current.parentView
        }
        return false
    }

    package func defaultButton() -> Button? {
        if let button = self as? Button,
            button.isDefaultButton,
            button.isEnabled,
            !button.isHidden
        {
            return button
        }
        for child in childViews {
            if let button = child.defaultButton() { return button }
        }
        return nil
    }
}
