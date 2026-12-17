/// Synchronous access to an ordered tree. Nodes stay valid and topology stays
/// fixed throughout a solve. The host owns isolation and all persistent state.
/// Solve from detached roots and report edits before the next query.
public protocol LayoutHost {
    /// Stable identity within the host.
    associatedtype Node: Hashable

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

    func lookup(_ key: LayoutProposal) -> Sizing? {
        if sizing?.key == key { return sizing }
        if contribution?.key == key { return contribution }
        return nil
    }

    mutating func store(_ entry: Sizing) {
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
        sizing = nil
        contribution = nil
        placement = nil
    }
}
