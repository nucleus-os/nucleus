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
    /// Calls `body` exactly once with exclusive access to this node's
    /// persistent state. The solver ends the access before calling any
    /// other host operation. Store one independent state per live node.
    mutating func withLayoutState<Result>(
        of node: Node, _ body: (inout LayoutState) -> Result
    ) -> Result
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

// Allocate the extra entry only for nodes queried with different definite
// axes. A copied host may safely share this immutable measurement.
private final class AlternateSizing: Sendable {
    let value: Sizing
    init(_ value: Sizing) { self.value = value }
}

/// Host-owned cache and published geometry for a single identity.
public struct LayoutState: Sendable {
    /// The most recent placement, preserved across invalidation and sizing queries.
    public internal(set) var result: LayoutResult?
    var sizing: Sizing?
    var contribution: Sizing?
    private var alternate: AlternateSizing?
    var placement: PlacementKey?
    var dirty = true
    // Only ordinals survive a pass. A membership edit always clears the
    // parent's plan, so an ordinal cannot name a different attachment.
    var ordinal: Int?
    var pendingChild: Int?
    // A complete placement established that the last in-flow child
    // determines the trailing edge. A size query alone cannot establish it.
    var publishedLine = false

    #if LAYOUT_DIAGNOSTICS
    // The box payload and its child buffers, excluding allocator headers.
    package var alternateBytes: Int {
        guard let value = alternate?.value else { return 0 }
        var bytes =
            MemoryLayout<Sizing>.stride + value.children.capacity * MemoryLayout<ChildPlan>.stride
        if case .wrapping(let metrics) = value.reuse {
            bytes += metrics.capacity * MemoryLayout<LayoutMetrics>.stride
        }
        if case .flexibleLine(let rules) = value.reuse {
            bytes += rules.capacity * MemoryLayout<FlexRule>.stride
        }
        return bytes
    }

    private func countInvalidated(includePrimary: Bool) {
        let count = entryCount - (!includePrimary && sizing != nil ? 1 : 0)
        LayoutDiagnostics.record { $0.invalidatedEntries += count }
    }

    private var entryCount: Int {
        (sizing == nil ? 0 : 1) + (contribution == nil ? 0 : 1) + (alternate == nil ? 0 : 1)
    }
    #endif

    mutating func invalidate(child: inout Int?) -> Bool {
        if dirty {
            if pendingChild != nil { evict() }
            return false
        }
        dirty = true
        publishedLine = false
        if let child, let sizing, let placement, placement.proposal == sizing.key,
            placement.visibility != .excluded, sizing.children.indices.contains(child),
            sizing.children[child].index == child, sizing.children[child].singleProposal
        {
            pendingChild = child
            #if LAYOUT_DIAGNOSTICS
            countInvalidated(includePrimary: false)
            #endif
            contribution = nil
            alternate = nil
        } else {
            evict()
        }
        child = ordinal
        return true
    }

    enum Request {
        case hit(LayoutMetrics)
        case leaf
        case solve
    }

    mutating func request(_ key: LayoutProposal) -> Request {
        if let cached = resolved(key) { return .hit(cached.metrics) }
        // The dimensions changed, but a clean leaf still has no children,
        // grid or insets. Its host can measure the resolved proposal directly.
        if !dirty, case .plainLeaf = sizing?.reuse { return .leaf }
        return .solve
    }

    mutating func resolved(_ key: LayoutProposal) -> Sizing? {
        if let cached = lookup(key) { return cached }
        // The fixed line already contains the complete assignment. Update
        // its outer size in this access without reading any more host data.
        // A column's clamped baselines need the original contributions.
        if let axis = sizing?.reuse.independentAxis, canResize(to: key, along: axis),
            let prior = sizing,
            axis == .row
                || (prior.metrics.firstBaseline == nil && prior.metrics.lastBaseline == nil)
        {
            let metrics = LayoutMetrics(
                size: key.constrain(LayoutSize()), firstBaseline: prior.metrics.firstBaseline,
                lastBaseline: prior.metrics.lastBaseline)
            let entry = Sizing(
                key: key, metrics: metrics, children: prior.children, reuse: prior.reuse)
            store(entry)
            return entry
        }
        return nil
    }

    func lookup(_ key: LayoutProposal) -> Sizing? {
        #if LAYOUT_DIAGNOSTICS
        let isDirty = dirty
        LayoutDiagnostics.record {
            $0.lookups += 1
            if isDirty { $0.misses += 1 }
        }
        #endif
        if dirty { return nil }
        if sizing?.key == key { return sizing }
        if contribution?.key == key { return contribution }
        if alternate?.value.key == key { return alternate?.value }
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.record { $0.misses += 1 }
        #endif
        return nil
    }

    mutating func store(_ entry: Sizing) {
        if pendingChild != nil { evict() }
        let key = entry.key
        #if LAYOUT_DIAGNOSTICS
        let before = entryCount
        defer {
            let after = entryCount
            LayoutDiagnostics.record {
                $0.stores += 1
                $0.displacements += before + 1 - after
            }
        }
        #endif
        if key.width.limit == nil && key.height.limit == nil {
            contribution = entry
        } else {
            // A stretched item can alternate between a bounded probe
            // and a definite assignment at every level of a tree. Keep
            // both, without saving ordinary resize history.
            if let previous = sizing,
                (previous.key.width.definite == nil) != (key.width.definite == nil)
                    || (previous.key.height.definite == nil) != (key.height.definite == nil)
            {
                alternate = AlternateSizing(previous)
            }
            sizing = entry
        }
        dirty = false
    }

    /// Creates state for a new node.
    public init() {}

    /// Drops reusable work while preserving the last result for comparison.
    public mutating func evict() {
        #if LAYOUT_DIAGNOSTICS
        countInvalidated(includePrimary: true)
        #endif
        pendingChild = nil
        sizing = nil
        contribution = nil
        alternate = nil
        placement = nil
        publishedLine = false
    }
}
