/// The current address of a view in its root's tree. Compaction can move it
/// and removal can recycle it. Work that outlives a pass must use the view
/// and its attachmentGeneration, never a saved slot.
@MainActor
struct LayoutAttachment {
    let store: LayoutStore
    let slot: Int32
}

// A detached leaf needs only its last published result. No identity or
// offer survives the change of parent.
final class DetachedLayout {
    let result: LayoutResult
    init(_ result: LayoutResult) { self.result = result }
}

/// The boundary between one connected root's views and its layout. The
/// native hierarchy owns the views. This holds only derived data.
@MainActor @safe
final class LayoutStore {
    /// The tree lives at one address. A traversal takes it by `inout` for a
    /// whole pass and lends it back around every callback, which is the only
    /// time other code can run. `lent` is then derived from that `inout`, so
    /// a query from view code finds the tree without overlapping the pass.
    private let owned: UnsafeMutablePointer<LayoutTree>
    private var lent: UnsafeMutablePointer<LayoutTree>
    private var rootLink: ViewLink
    private(set) var retiring = false
    /// Whether layout has read the tree. Until then there is nothing to
    /// invalidate, which keeps detached construction cheap.
    var hasQueries: Bool { unsafe lent.pointee.isCompiled }
    private var passes = 0

    var root: View? {
        get { rootLink.view }
        set { rootLink = ViewLink(newValue) }
    }
    var count: Int { unsafe lent.pointee.count }
    var capacityBytes: Int { unsafe lent.pointee.bytes }
    var scratchBytes: Int { unsafe lent.pointee.scratchBytes }

    init(root: View) {
        rootLink = ViewLink(root)
        unsafe owned = .allocate(capacity: 1)
        unsafe owned.initialize(to: LayoutTree())
        unsafe lent = owned
    }

    isolated deinit {
        unsafe owned.deinitialize(count: 1)
        unsafe owned.deallocate()
    }

    // MARK: Passes

    /// Publish a new arrangement and return what changed.
    func layout(_ slot: Int32, _ proposal: LayoutProposal) -> LayoutChanges {
        var changes = LayoutChanges(self)
        withTree(proposal) { tree in
            tree.revisions.removeAll()
            tree.replacedDetails.removeAll()
            tree.layout(slot, proposal.offer, base: proposal.base, self)
            swap(&changes.entries, &tree.revisions)
        }
        return changes
    }

    func measure(_ slot: Int32, _ proposal: LayoutProposal) -> Metrics {
        var metrics = Metrics()
        withTree(proposal) { tree in
            metrics = tree.measure(slot, proposal.offer, base: proposal.base, self)
        }
        return metrics
    }

    /// The traversal holds the tree for the whole pass and lends it back
    /// around every callback, so a query from view code finds it here.
    private func withTree(_ proposal: LayoutProposal, _ body: (inout LayoutTree) -> Void) {
        passes += 1
        defer { passes -= 1 }
        unsafe Self.run(&lent.pointee, proposal, body)
    }

    private static func run(
        _ tree: inout LayoutTree, _ proposal: LayoutProposal, _ body: (inout LayoutTree) -> Void
    ) {
        tree.compile()
        tree.setEnvironment(proposal.direction, proposal.environmentRevision)
        let deep = tree.deep
        tree.deep = DeepRequest()
        body(&tree)
        tree.deep = deep
    }

    /// Run view code that may ask this store another question. The caller's
    /// exclusive access is what makes the lent pointer the only way in.
    @inline(always)
    func outside<Result>(
        _ tree: UnsafeMutablePointer<LayoutTree>, _ body: () -> Result
    ) -> Result {
        let outer = unsafe lent
        unsafe lent = tree
        defer { unsafe lent = outer }
        return body()
    }

    /// The frame a node published, with its parent and place there.
    @inline(always)
    func delivery(_ node: Int32) -> LayoutDelivery {
        let link = unsafe lent.pointee.links[Int(node)]
        return LayoutDelivery(
            parent: link.parent, native: link.native, frame: unsafe lent.pointee.frames[Int(node)])
    }

    func view(_ node: Int32) -> NodeView { unsafe lent.pointee.views[Int(node)] }

    /// The custom callback borrows the current tree and depth budget.
    func measureChild(_ node: Int32, _ offer: Offer, base: Extent, pass: LayoutPass)
        -> (Offer, Metrics)
    {
        let resolved = resolveChild(node, offer, base: base)
        return (resolved, unsafe lent.pointee.ask(node, resolved, pass, final: false))
    }

    /// Finish resolving the constraints before descending into another
    /// custom container. Inlining keeps the resolution temporaries on
    /// every recursive frame, exhausting the stack under AddressSanitizer.
    @inline(never)
    private func resolveChild(_ node: Int32, _ offer: Offer, base: Extent) -> Offer {
        unsafe lent.pointee.resolve(node, offer, base: base)
    }

    /// Keep the buffer of a finished delivery for the next pass.
    func recycle(_ entries: consuming UniqueArray<LayoutRevision>) {
        let limit = min(64 * 1024, max(4096, count * 64))
        guard entries.capacity * MemoryLayout<LayoutRevision>.stride <= limit else { return }
        entries.removeAll()
        unsafe lent.pointee.revisions = entries
    }

    // MARK: Nodes

    func published(_ slot: Int32) -> LayoutResult? {
        unsafe lent.pointee.published(slot)
    }

    func reserve(_ additional: Int) { unsafe lent.pointee.reserve(additional) }

    func insert(_ view: View, parent: Int32 = -1, published: LayoutResult? = nil) {
        let node = unsafe lent.pointee.insert(
            view, parent: parent,
            published: published ?? view.detachedLayout?.result)
        if view.detachedLayout != nil { view.detachedLayout = nil }
        view.layoutAttachment = LayoutAttachment(store: self, slot: node)
    }

    fileprivate func attachRoot(_ child: Int32, to parent: Int32) {
        unsafe lent.pointee.attach(child, to: parent)
    }

    func remove(_ slot: Int32) {
        if !retiring {
            if root != nil {
                unsafe lent.pointee.remove(slot)
                return
            }
            retiring = true
            root = nil
            unsafe lent.pointee.retire()
        }
        unsafe lent.pointee.releaseRetiredMember()
    }

    /// Return memory after a removal leaves most slots vacant. A subtree
    /// must have left completely, since its nodes name each other.
    func compact() {
        guard !retiring, unsafe lent.pointee.isSparse, passes == 0 else { return }
        unsafe lent.pointee.compact { view, slot in
            view.layoutAttachment = LayoutAttachment(store: self, slot: slot)
        }
    }

    /// Every node left for another store.
    fileprivate func abandon() {
        retiring = true
        root = nil
        unsafe lent.pointee = LayoutTree()
    }

    // MARK: Edits

    func membersChanged(_ view: View) {
        guard !retiring else { return }
        unsafe lent.pointee.membersChanged(view.layoutAttachment!.slot, view)
    }

    func restyle(_ view: View) {
        guard !retiring else { return }
        unsafe lent.pointee.restyle(view.layoutAttachment!.slot, view)
    }

    func invalidate(_ slot: Int32) {
        guard hasQueries, !retiring else { return }
        unsafe lent.pointee.invalidate(slot)
    }
}

extension View {
    /// A manual view needs no solver storage until it acquires members
    /// or is explicitly queried by the solver.
    @inline(never)
    func ensureLayoutAttachment() -> LayoutAttachment {
        if let layoutAttachment {
            if !layoutAttachment.store.retiring { return layoutAttachment }
            _ = layoutRoot
            return self.layoutAttachment!
        }
        LayoutStore(root: self).insert(self)
        return layoutAttachment!
    }

    func attachLayoutChild(_ child: View) {
        // Wrapping a subtree in a new parent must remain constant work
        // even when a deep hierarchy is built from the leaf up.
        if layoutAttachment == nil, let existing = child.layoutAttachment,
            !existing.store.hasQueries, existing.store.root === child
        {
            existing.store.root = self
            existing.store.insert(self)
            existing.store.attachRoot(existing.slot, to: layoutAttachment!.slot)
            // Hiding a view collapses it only once it has a parent.
            if child.collapsesLayout { existing.store.restyle(child) }
        } else {
            let attachment = ensureLayoutAttachment()
            if child.layoutAttachment == nil && child.layoutMemberCount == 0 {
                attachment.store.insert(child, parent: attachment.slot)
            } else {
                child.moveLayout(to: attachment.store, parent: attachment.slot)
            }
        }
        layoutMemberCount += 1
        layoutMembershipChanged()
    }

    func detachLayoutChild(_ child: View) {
        layoutMemberCount -= 1
        child.childSlot = .ordinary
        if !child.usesLayoutSolver, let old = child.layoutAttachment {
            child.detachedLayout = child.layoutResult.map(DetachedLayout.init)
            old.store.remove(old.slot)
            old.store.compact()
            child.layoutAttachment = nil
            return
        }
        child.moveLayout(to: LayoutStore(root: child))
        if child.usesLayoutSolver { child.layoutNeedsUpdate = true }
    }

    /// Preserve the last published geometry for comparison. All other
    /// data depends on the old root.
    private func moveLayout(to destination: LayoutStore, parent: Int32 = -1) {
        let source = layoutAttachment?.store
        let whole = source?.root === self ? source : nil
        // Exact reservation must at least double the destination. Let
        // append grow geometrically across a stream of smaller branches.
        if let whole, whole.count >= destination.count { destination.reserve(whole.count) }
        var stack = [self]
        transferLayout(to: destination, parent: parent, leaving: whole)
        while let parent = stack.popLast() {
            for child in parent.childViews where child.childSlot.participates {
                child.transferLayout(
                    to: destination, parent: parent.layoutAttachment!.slot, leaving: whole)
                if child.layoutMemberCount > 0 { stack.append(child) }
            }
        }
        if let whole { whole.abandon() } else { source?.compact() }
    }

    private func transferLayout(
        to destination: LayoutStore, parent: Int32, leaving whole: LayoutStore?
    ) {
        let published = layoutResult
        if let old = layoutAttachment, old.store !== whole { old.store.remove(old.slot) }
        destination.insert(self, parent: parent, published: published)
    }

    /// A surviving child of a destroyed root has no owning parent. Its
    /// first independent operation gives it a fresh connected store.
    func restoreOrphanedLayout() {
        if let attachment = layoutAttachment, attachment.store.root == nil {
            moveLayout(to: LayoutStore(root: self))
        }
    }
}
