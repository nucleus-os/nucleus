struct Sizing: Sendable {
    let key: LayoutProposal
    let metrics: LayoutMetrics
    var children: [ChildPlan] = []
    var fixedLine = false
}

// One frame per unfinished container. Each phase issues child proposals
// before advancing to the next phase, never recursively entering the solver.
final class Container {
    let style: LayoutStyle
    let key: LayoutProposal
    let inner: LayoutProposal
    var items: [Item] = []
    var lines: [FlexLine] = []
    var mainSize = 0.0
    var crossSize = 0.0
    var fixedLine: Bool
    var columns = Tracks()
    var rows = Tracks()
    var rowBaselines: [Baselines] = []
    private var phase = 0
    private var cursor = 0

    init<Host: LayoutHost>(
        _ node: Host.Node, _ count: Int, _ style: LayoutStyle, _ key: LayoutProposal, _ host: Host
    ) {
        self.style = style
        self.key = key
        inner = key.inset(style.insets)
        fixedLine =
            style.grid == nil && style.wrap == .noWrap && !style.reverse
            && style.flexSizing == .flexible && style.justifyContent == .start
            && key.direction == .leftToRight && style.insets == LayoutInsets()
            && inner.width.definite != nil && inner.height.definite != nil
        items.reserveCapacity(count)
        for index in 0..<count {
            let identity = host.child(at: index, of: node)
            var child = host.style(of: identity)
            if child.visibility == .excluded || child.position == .absolute {
                fixedLine = false
                continue
            }
            if fixedLine && !style.isFixedItem(child) { fixedLine = false }
            // An intrinsic basis replaces the preferred main dimension
            // during both the initial query and any cross-axis stretch.
            if style.grid == nil, child.basis.intrinsic != nil {
                if style.flow == .row {
                    child.width = child.basis
                } else {
                    child.height = child.basis
                }
            }
            let proposal =
                style.grid == nil ? child.resolve(style.flexOffer(for: child, in: inner)) : inner
            // A definite flex basis can form a line without probing the
            // subtree at a width that distribution will immediately replace.
            let base = style.flow == .row ? inner.width.definite : inner.height.definite
            let dimension = style.flow == .row ? child.width : child.height
            let preferred = child.basis == .auto ? dimension : child.basis
            let deferSize =
                style.grid == nil && (child.grow > 0 || child.shrink > 0)
                && preferred.length(base) != nil
            let cached =
                style.grid == nil && !deferSize
                ? host[layout: identity].lookup(proposal)?.metrics : nil
            items.append(
                Item(
                    plan: ChildPlan(
                        index: index, key: proposal,
                        singleProposal: style.grid == nil && !deferSize,
                        visibility: child.visibility, position: child.position,
                        overflow: child.overflow), style: child,
                    metrics: cached ?? LayoutMetrics(),
                    needsSize: !deferSize && cached == nil, deferred: deferSize))
        }
        if let grid = style.grid { prepareGrid(grid) }
    }

    func next() -> ChildPlan? {
        while true {
            while cursor < items.count {
                if items[cursor].needsSize { return items[cursor].plan }
                cursor += 1
            }
            if phase == 2 { return nil }
            if style.grid == nil {
                if phase == 0 { formLines() } else { sizeLines() }
            } else {
                if phase == 0 { sizeColumns() } else { sizeRows() }
            }
            phase += 1
            cursor = 0
        }
    }

    func accept(_ metrics: LayoutMetrics) {
        items[cursor].metrics = metrics
        items[cursor].needsSize = false
        cursor += 1
    }

    func finish() -> Sizing {
        let size = style.grid == nil ? placeLines() : placeGrid()
        var first: Double?
        var last: Double?
        let edges = style.insets
        var plans: [ChildPlan] = []
        plans.reserveCapacity(items.count)
        for i in items.indices {
            var plan = items[i].plan
            if first == nil, let baseline = items[i].metrics.firstBaseline {
                first = coordinate(plan.y + baseline)
            }
            if let baseline = items[i].metrics.lastBaseline { last = coordinate(plan.y + baseline) }
            plan.x = coordinate(plan.x + edges.left)
            plan.y = coordinate(plan.y + edges.top)
            if plan.position == .relative {
                let offsets = items[i].style.offsets
                let left = offsets.left.offset(size.width)
                let right = offsets.right.offset(size.width)
                let dx =
                    inner.direction == .rightToLeft
                    ? -(right ?? -(left ?? 0)) : left ?? -(right ?? 0)
                let dy =
                    offsets.top.offset(size.height) ?? -(offsets.bottom.offset(size.height) ?? 0)
                plan.x = coordinate(plan.x + dx)
                plan.y = coordinate(plan.y + dy)
            }
            plans.append(plan)
        }
        let metrics = LayoutMetrics(size: size, firstBaseline: first, lastBaseline: last)
        return Sizing(
            key: key, metrics: style.outer(metrics, key: key), children: plans,
            fixedLine: fixedLine)
    }
}

/// A synchronous solver that borrows a host for one operation at a time.
/// Traversal uses an explicit stack proportional to depth.
public enum LayoutSolver {
    /// Invalidates the changed contribution and its ancestor path. Report a
    /// membership change at both parents after moving a child.
    public static func invalidate<Host: LayoutHost>(
        _ node: Host.Node, _ change: LayoutChange, in host: inout Host
    ) {
        // Every kind of edit can affect both intrinsic contributions and
        // final placement. Coalesce overlapping paths until measured again.
        var current: Host.Node? = node
        var child: Int?
        while let next = current, host[layout: next].invalidate(child: &child) {
            current = host.parent(of: next)
        }
    }

    /// Queries the outer size and baselines without changing published results.
    public static func measure<Host: LayoutHost>(
        _ root: Host.Node, proposal: LayoutProposal = .init(), in host: inout Host
    ) -> LayoutMetrics {
        let style = host.style(of: root)
        if style.visibility == .excluded { return LayoutMetrics() }
        return size(root, key: style.resolve(proposal), in: &host).metrics
    }

    static func size<Host: LayoutHost>(
        _ root: Host.Node, key: LayoutProposal, in host: inout Host
    ) -> Sizing {
        var stack: [(node: Host.Node, work: Container)] = []
        var node = root
        var proposal = key
        while true {
            var result: Sizing
            if let hit = host[layout: node].lookup(proposal) {
                result = hit
            } else {
                let style = host.style(of: node)
                let count = host.childCount(of: node)
                if count == 0 && style.grid == nil {
                    let measured = host.measure(node, proposal: proposal.inset(style.insets))
                    result = Sizing(key: proposal, metrics: style.outer(measured, key: proposal))
                } else {
                    let work = Container(node, count, style, proposal, host)
                    if let plan = work.next() {
                        stack.append((node, work))
                        node = host.child(at: plan.index, of: node)
                        proposal = plan.key
                        continue
                    }
                    result = work.finish()
                }
                host[layout: node].store(result)
            }
            while true {
                guard let parent = stack.last else { return result }
                parent.work.accept(result.metrics)
                if let plan = parent.work.next() {
                    node = host.child(at: plan.index, of: parent.node)
                    proposal = plan.key
                    break
                }
                result = parent.work.finish()
                host[layout: parent.node].store(result)
                stack.removeLast()
            }
        }
    }
}
