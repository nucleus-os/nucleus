@_exported import AufbauCore

/// Stable identity of a node. Holding a handle keeps neither the tree nor
/// its measurement callback alive.
public final class LayoutNode: Hashable, Sendable {
    fileprivate init() {}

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
        var style: LayoutStyle
        var measure: Measure?
        var parent: LayoutNode?
        var children: [LayoutNode] = []
        var state = LayoutState()
    }

    private struct Storage: LayoutHost {
        var entries: [LayoutNode: Entry] = [:]

        func parent(of node: LayoutNode) -> LayoutNode? { entries[node]!.parent }
        func childCount(of node: LayoutNode) -> Int { entries[node]!.children.count }
        func child(at index: Int, of node: LayoutNode) -> LayoutNode {
            entries[node]!.children[index]
        }
        func style(of node: LayoutNode) -> LayoutStyle { entries[node]!.style }
        func measure(_ node: LayoutNode, proposal: LayoutProposal) -> LayoutMetrics {
            entries[node]!.measure?(proposal) ?? LayoutMetrics()
        }
        subscript(layout node: LayoutNode) -> LayoutState {
            get { entries[node]!.state }
            set { entries[node]!.state = newValue }
        }
    }

    private var storage = Storage()

    /// Creates an empty tree.
    public init() {}

    /// Adds a detached node. Its callback runs only while the node has no children.
    public func create(style: LayoutStyle = .init(), measure: Measure? = nil) -> LayoutNode {
        let node = LayoutNode()
        storage.entries[node] = Entry(style: style, measure: measure)
        return node
    }

    private func check(_ node: LayoutNode) throws {
        guard storage.entries[node] != nil else { throw LayoutTreeError.invalidNode }
    }

    private func checkRoot(_ node: LayoutNode) throws {
        try check(node)
        guard storage.parent(of: node) == nil else { throw LayoutTreeError.notRoot }
    }

    /// Returns the current child order as a snapshot.
    public func children(of node: LayoutNode) throws -> [LayoutNode] {
        try check(node)
        return storage.entries[node]!.children
    }

    /// Attaches or moves a node. The index is its position after removal
    /// from its previous parent. Omitting it appends the node.
    public func insert(_ node: LayoutNode, into parent: LayoutNode, at index: Int? = nil) throws {
        try check(node)
        try check(parent)
        guard node != parent else { throw LayoutTreeError.cycle }
        if storage.childCount(of: node) > 0 {
            var ancestor = storage.parent(of: parent)
            while let current = ancestor {
                guard current != node else { throw LayoutTreeError.cycle }
                ancestor = storage.parent(of: current)
            }
        }
        let last = storage.childCount(of: parent) - (storage.parent(of: node) == parent ? 1 : 0)
        let position = index ?? last
        guard (0...last).contains(position) else { throw LayoutTreeError.invalidIndex }
        try detach(node)
        storage.entries[node]!.parent = parent
        storage.entries[parent]!.children.insert(node, at: position)
        LayoutSolver.invalidate(parent, .children, in: &storage)
    }

    /// Makes the node a root, preserving its descendants and their cached results.
    public func detach(_ node: LayoutNode) throws {
        try check(node)
        guard let parent = storage.parent(of: node) else { return }
        let index = storage.entries[parent]!.children.firstIndex(of: node)!
        storage.entries[parent]!.children.remove(at: index)
        storage.entries[node]!.parent = nil
        LayoutSolver.invalidate(parent, .children, in: &storage)
    }

    /// Removes a subtree and invalidates all of its handles.
    public func remove(_ node: LayoutNode) throws {
        try detach(node)
        var pending = [node]
        while let current = pending.popLast() {
            pending.append(contentsOf: storage.entries.removeValue(forKey: current)!.children)
        }
    }

    /// Updates a node's box and child placement rules.
    public func setStyle(_ style: LayoutStyle, for node: LayoutNode) throws {
        try check(node)
        guard storage.style(of: node) != style else { return }
        storage.entries[node]!.style = style
        LayoutSolver.invalidate(node, .style, in: &storage)
    }

    /// Replaces the leaf callback and invalidates the previous measurement.
    public func setMeasure(_ measure: Measure?, for node: LayoutNode) throws {
        try check(node)
        storage.entries[node]!.measure = measure
        LayoutSolver.invalidate(node, .intrinsic, in: &storage)
    }

    /// Reports a change to external content read by a measurement callback.
    public func invalidateMeasurement(of node: LayoutNode) throws {
        try check(node)
        LayoutSolver.invalidate(node, .intrinsic, in: &storage)
    }

    /// Discards reusable sizing and placement data, retaining published geometry.
    public func evictCaches() {
        for node in storage.entries.keys { storage[layout: node].evict() }
    }

    /// Queries a root without publishing new results.
    public func measure(_ root: LayoutNode, proposal: LayoutProposal = .init()) throws
        -> LayoutMetrics
    {
        try checkRoot(root)
        return LayoutSolver.measure(root, proposal: proposal, in: &storage)
    }

    /// Arranges a root and returns the identities whose published results changed.
    @discardableResult
    public func layout(_ root: LayoutNode, proposal: LayoutProposal = .init()) throws
        -> [LayoutNode]
    {
        try checkRoot(root)
        return LayoutSolver.layout(root, proposal: proposal, in: &storage)
    }

    /// Returns the last placement, or nil before the first layout.
    public func result(of node: LayoutNode) throws -> LayoutResult? {
        try check(node)
        return storage[layout: node].result
    }
}
