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
        guard owns(child) else { return }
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
        guard owns(child), child.childSlot == slot else { return }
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
            attachment.store.reserve(additions)
            // The verified positions already describe the complete group.
            // Keep independent array storage for later incremental edits.
            editChildren { $0 = Array(desired) }
            for (index, child) in desired.enumerated() {
                child.siblingIndex = Int32(index)
                child.parentView = self
                if child.hasPropertyWork { markSubtreeNeedsProperties() }
                child.childSlot = slot
                attachment.store.insert(child, parent: attachment.slot)
                if child.layoutNeedsUpdate || child.subtreeLayoutNeedsUpdate {
                    scheduleLayoutChild(child)
                }
            }
            layoutMemberCount = additions
            markSubtreeNeedsDisplay()
            recordMutation(.structure)
            layoutMembershipChanged()
            return
        }
        if additions > 0 {
            editChildren { $0.reserveCapacity($0.count + additions) }
        }
        for child in desired where !owns(child) {
            appendChild(child, in: slot)
        }
        // Detach callbacks may have changed membership during the edit.
        guard childViews.count(where: { $0.childSlot == slot }) == desired.count,
            desired.allSatisfy({ owns($0) && $0.childSlot == slot })
        else { return }
        var next = 0
        var firstChange: Int?
        var lastChange = 0
        editChildren { children in
            for index in children.indices where children[index].childSlot == slot {
                defer { next += 1 }
                if children[index] === desired[next] { continue }
                children[index] = desired[next]
                if firstChange == nil { firstChange = index }
                lastChange = index
            }
        }
        if let firstChange {
            reindexChildren(startingAt: firstChange, through: lastChange)
            recordMutation(.structure)
            layoutMembershipChanged()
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
            guard let index = parentView.indexOfChild(self) else {
                preconditionFailure("attached child is absent from its parent index")
            }
            parentView.editChildren { $0.remove(at: index) }
            self.parentView = nil
            parentView.reindexChildren(startingAt: index)
            if childSlot.participates { parentView.detachLayoutChild(self) }
            childSlot = .ordinary
            parentView.layoutMembershipChanged()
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
        resetPropertyObservation()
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

    func isChild(of parent: ObjectIdentifier) -> Bool {
        parentLink.borrow { ObjectIdentifier($0) == parent } == true
    }

    /// The receiver already keeps the candidate parent alive. Checking a
    /// back reference for identity needs no second retain of that parent.
    func owns(_ child: View) -> Bool {
        child.isChild(of: ObjectIdentifier(self))
    }

    func indexOfChild(_ child: View) -> Int? {
        owns(child) ? Int(child.siblingIndex) : nil
    }

    func appendNativeChild(_ child: View) {
        let index = childViews.count
        child.siblingIndex = Int32(index)
        editChildren {
            if index == 1 { $0.reserveCapacity(4) }
            $0.append(child)
        }
    }

    /// Renumber the children that an edit moved. Work recorded against the
    /// old positions is found again by looking at every child.
    func reindexChildren(startingAt start: Int, through last: Int? = nil) {
        pendingLayout.childrenMoved()
        pendingDisplay.childrenMoved()
        discardDirtyChildren()
        let end = last.map { $0 + 1 } ?? childViews.endIndex
        guard start < end else { return }
        for index in start..<end { childViews[index].siblingIndex = Int32(index) }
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
