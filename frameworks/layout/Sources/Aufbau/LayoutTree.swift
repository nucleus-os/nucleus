@_exported import AufbauCore

/// Stable identity of a node. Holding a handle keeps neither the tree nor
/// its measurement callback alive.
public final class LayoutNode: Hashable, Sendable {
    fileprivate let slot: Int
    fileprivate init(slot: Int) { self.slot = slot }

    /// Compares node identity across all trees.
    public static func == (lhs: LayoutNode, rhs: LayoutNode) -> Bool { lhs === rhs }

    /// Hashes this node's identity.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

/// Reasons an operation was rejected before modifying the tree.
public enum LayoutTreeError: Error, Equatable {
    /// The handle was removed or belongs to another tree.
    case invalidNode
    /// Attaching the node would make it its own ancestor.
    case cycle
    /// The requested position is outside the resulting child list.
    case invalidIndex
    /// Layout must start at a detached root.
    case notRoot
}

/// A collection of ordered trees using the shared synchronous layout solver.
/// Keep access on one isolation domain. Callbacks must not reenter the tree.
public final class LayoutTree {
    /// A leaf measurement at the proposed content size, including optional baselines.
    public typealias Measure = (LayoutProposal) -> LayoutMetrics

    private struct Entry {
        let handle: LayoutNode
        var style: LayoutStyle
        var measure: Measure?
        var parent: Int?
        var children: [Int] = []
        var state = LayoutState()
    }

    private struct Storage: LayoutHost {
        // Check handle identity at the public boundary. Only live slot
        // indices cross the solver boundary, where topology stays fixed.
        var entries: [Entry?] = []
        var free: [Int] = []

        func parent(of node: Int) -> Int? { entries[node]!.parent }
        func childCount(of node: Int) -> Int { entries[node]!.children.count }
        func child(at index: Int, of node: Int) -> Int { entries[node]!.children[index] }
        func style(of node: Int) -> LayoutStyle { entries[node]!.style }
        func measure(_ node: Int, proposal: LayoutProposal) -> LayoutMetrics {
            entries[node]!.measure?(proposal) ?? LayoutMetrics()
        }
        mutating func withLayoutState<Result>(
            of node: Int, _ body: (inout LayoutState) -> Result
        ) -> Result {
            body(&entries[node]!.state)
        }
    }

    private var storage = Storage()

    /// Creates an empty tree.
    public init() {}

    /// Adds a detached node. Its callback runs only while the node has no children.
    public func create(style: LayoutStyle = .init(), measure: Measure? = nil) -> LayoutNode {
        let node = LayoutNode(slot: storage.free.popLast() ?? storage.entries.count)
        let entry = Entry(handle: node, style: style, measure: measure)
        if node.slot == storage.entries.count {
            storage.entries.append(entry)
        } else {
            storage.entries[node.slot] = entry
        }
        return node
    }

    private func check(_ node: LayoutNode) throws {
        guard storage.entries.indices.contains(node.slot),
            storage.entries[node.slot]?.handle === node
        else { throw LayoutTreeError.invalidNode }
    }

    private func checkRoot(_ node: LayoutNode) throws {
        try check(node)
        guard storage.parent(of: node.slot) == nil else { throw LayoutTreeError.notRoot }
    }

    /// Returns the current child order as a snapshot.
    public func children(of node: LayoutNode) throws -> [LayoutNode] {
        try check(node)
        return storage.entries[node.slot]!.children.map { storage.entries[$0]!.handle }
    }

    /// Attaches or moves a node. The index is its position after removal
    /// from its previous parent. Omitting it appends the node.
    public func insert(_ node: LayoutNode, into parent: LayoutNode, at index: Int? = nil) throws {
        try check(node)
        try check(parent)
        let child = node.slot
        let destination = parent.slot
        guard child != destination else { throw LayoutTreeError.cycle }
        if storage.childCount(of: child) > 0 {
            var ancestor = storage.parent(of: destination)
            while let current = ancestor {
                guard current != child else { throw LayoutTreeError.cycle }
                ancestor = storage.parent(of: current)
            }
        }
        let last =
            storage.childCount(of: destination)
            - (storage.parent(of: child) == destination ? 1 : 0)
        let position = index ?? last
        guard (0...last).contains(position) else { throw LayoutTreeError.invalidIndex }
        if storage.parent(of: child) == destination,
            storage.entries[destination]!.children[position] == child
        {
            return
        }
        unlink(child)
        storage.entries[child]!.parent = destination
        storage.entries[destination]!.children.insert(child, at: position)
        LayoutSolver.invalidate(destination, .children, in: &storage)
    }

    /// Makes the node a root, preserving its descendants and their cached results.
    public func detach(_ node: LayoutNode) throws {
        try check(node)
        unlink(node.slot)
    }

    private func unlink(_ node: Int) {
        guard let parent = storage.parent(of: node) else { return }
        let index = storage.entries[parent]!.children.firstIndex(of: node)!
        storage.entries[parent]!.children.remove(at: index)
        storage.entries[node]!.parent = nil
        LayoutSolver.invalidate(parent, .children, in: &storage)
    }

    /// Removes a subtree and invalidates all of its handles.
    public func remove(_ node: LayoutNode) throws {
        try detach(node)
        var pending = [node.slot]
        while let current = pending.popLast() {
            pending.append(contentsOf: storage.entries[current]!.children)
            storage.entries[current] = nil
            storage.free.append(current)
        }
        if storage.free.count == storage.entries.count { storage = Storage() }
    }

    /// Updates a node's box and child placement rules.
    public func setStyle(_ style: LayoutStyle, for node: LayoutNode) throws {
        try check(node)
        guard storage.style(of: node.slot) != style else { return }
        storage.entries[node.slot]!.style = style
        LayoutSolver.invalidate(node.slot, .style, in: &storage)
    }

    /// Replaces the leaf callback and invalidates the previous measurement.
    public func setMeasure(_ measure: Measure?, for node: LayoutNode) throws {
        try check(node)
        storage.entries[node.slot]!.measure = measure
        LayoutSolver.invalidate(node.slot, .intrinsic, in: &storage)
    }

    /// Reports a change to external content read by a measurement callback.
    public func invalidateMeasurement(of node: LayoutNode) throws {
        try check(node)
        LayoutSolver.invalidate(node.slot, .intrinsic, in: &storage)
    }

    /// Discards reusable sizing and placement data, retaining published geometry.
    public func evictCaches() {
        for slot in storage.entries.indices { storage.entries[slot]?.state.evict() }
    }

    /// Queries a root without publishing new results.
    public func measure(_ root: LayoutNode, proposal: LayoutProposal = .init()) throws
        -> LayoutMetrics
    {
        try checkRoot(root)
        return LayoutSolver.measure(root.slot, proposal: proposal, in: &storage)
    }

    /// Arranges a root and returns the identities whose published results changed.
    @discardableResult
    public func layout(_ root: LayoutNode, proposal: LayoutProposal = .init()) throws
        -> [LayoutNode]
    {
        try checkRoot(root)
        let changed = LayoutSolver.layout(root.slot, proposal: proposal, in: &storage)
        return changed.map { storage.entries[$0]!.handle }
    }

    /// Returns the last placement, or nil before the first layout.
    public func result(of node: LayoutNode) throws -> LayoutResult? {
        try check(node)
        return storage.entries[node.slot]!.state.result
    }
}
