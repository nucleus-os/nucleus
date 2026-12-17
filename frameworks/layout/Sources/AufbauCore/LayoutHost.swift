/// Synchronous access to an ordered tree. Nodes stay valid and topology stays
/// fixed throughout a solve. The host owns isolation and all persistent state.
/// Solve from detached roots and report edits before the next query.
public protocol LayoutHost {
    /// Stable identity within the host.
    associatedtype Node

    /// Returns the current parent, or nil for a root.
    func parent(of node: Node) -> Node?
    /// Returns the number of immediate children.
    func childCount(of node: Node) -> Int
    /// Borrows one child identity in layout order.
    func child(at index: Int, of node: Node) -> Node
    /// Supplies this node's box and flow.
    func style(of node: Node) -> LayoutStyle
    /// Measures a leaf's content without publishing geometry. Honor the
    /// content proposal and report baselines at the constrained size.
    mutating func measure(_ node: Node, proposal: LayoutProposal) -> LayoutMetrics
    /// Stores one independent solver state per live node.
    subscript(layout node: Node) -> LayoutState { get set }
}

/// Changes that invalidate a node's contributions to its ancestors.
public enum LayoutChange: Sendable {
    /// Box dimensions or placement rules changed.
    case style
    /// Measured content or its baselines changed.
    case intrinsic
    /// Children were inserted, removed or reordered. Report both parents of a move.
    case children
}

/// Host-owned cache and published geometry for a single identity.
public struct LayoutState: Sendable {
    /// The most recent placement, preserved across invalidation and sizing queries.
    public internal(set) var result: LayoutResult?
    var sizing: Sizing?
    var contribution: Sizing?
    var placement: PlacementKey?
    var dirty = true
    // Only ordinals survive a pass. A membership edit always clears the
    // parent's plan, so an ordinal cannot name a different attachment.
    var ordinal: Int?
    var pendingChild: Int?

    mutating func invalidate(child: inout Int?) -> Bool {
        if dirty {
            if pendingChild != nil { evict() }
            return false
        }
        dirty = true
        if let child, let sizing, let placement, placement.proposal == sizing.key,
            placement.visibility != .excluded, sizing.children.indices.contains(child),
            sizing.children[child].index == child, sizing.children[child].singleProposal
        {
            pendingChild = child
            contribution = nil
        } else {
            evict()
        }
        child = ordinal
        return true
    }

    func lookup(_ key: LayoutProposal) -> Sizing? {
        if dirty { return nil }
        if sizing?.key == key { return sizing }
        if contribution?.key == key { return contribution }
        return nil
    }

    mutating func store(_ entry: Sizing) {
        if pendingChild != nil { evict() }
        // Retain an intrinsic contribution across final line/track
        // assignments, but only the most recent bounded resize proposal.
        let key = entry.key
        if key.width.limit == nil && key.height.limit == nil {
            contribution = entry
        } else {
            sizing = entry
        }
        dirty = false
    }

    /// Creates state for a new node.
    public init() {}

    /// Drops reusable work while preserving the last result for comparison.
    public mutating func evict() {
        pendingChild = nil
        sizing = nil
        contribution = nil
        placement = nil
    }
}
