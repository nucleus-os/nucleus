// Static ancestors forward the containing padding box, translated to
// their local coordinate system. Positioned ancestors start a new one.
struct PlacementKey: Equatable, Sendable {
    var proposal: LayoutProposal
    var visibility: LayoutVisibility
    var inherited: LayoutFrame?
}

private struct Absolute {
    let block: LayoutFrame
    let left: Double?
    let right: Double?
    let top: Double?
    let bottom: Double?
    let margin: LayoutInsets
    let rtl: Bool
    let key: LayoutProposal

    init(_ style: LayoutStyle, block: LayoutFrame, proposal: LayoutProposal) {
        self.block = block
        let width = block.size.width
        let height = block.size.height
        margin = style.margin
        left = style.offsets.left.offset(width)
        right = style.offsets.right.offset(width)
        top = style.offsets.top.offset(height)
        bottom = style.offsets.bottom.offset(height)
        rtl = proposal.direction == .rightToLeft
        let w = max(0, coordinate(width - (left ?? 0) - (right ?? 0) - margin.horizontal))
        let h = max(0, coordinate(height - (top ?? 0) - (bottom ?? 0) - margin.vertical))
        var offer = proposal
        offer.width = LayoutAxis(
            available: style.width == .auto ? .limited(w) : .unbounded,
            definite: style.width == .auto && left != nil && right != nil ? w : nil,
            percentageBase: width)
        offer.height = LayoutAxis(
            available: style.height == .auto ? .limited(h) : .unbounded,
            definite: style.height == .auto && top != nil && bottom != nil ? h : nil,
            percentageBase: height)
        key = style.resolve(offer)
    }

    func position(_ size: LayoutSize) -> (Double, Double) {
        let fromRight = rtl ? right != nil || left == nil : right != nil && left == nil
        let x =
            fromRight
            ? block.size.width - (right ?? 0) - margin.right - size.width
            : (left ?? 0) + margin.left
        let y =
            top == nil && bottom != nil
            ? block.size.height - (bottom ?? 0) - margin.bottom - size.height
            : (top ?? 0) + margin.top
        return (coordinate(block.x + x), coordinate(block.y + y))
    }
}

private struct Placement {
    let key: PlacementKey
    let sizing: Sizing
    let count: Int
    let x: Double
    let y: Double
    let border: LayoutInsets
    let insets: LayoutInsets
    let propagation: LayoutOverflow
    var index = 0
    var flowIndex = 0
    var overflow = LayoutInsets()

    var block: LayoutFrame {
        if let inherited = key.inherited { return inherited }
        let size = sizing.metrics.size
        return LayoutFrame(
            x: border.left, y: border.top,
            size: LayoutSize(
                width: size.width - border.horizontal, height: size.height - border.vertical))
    }

    mutating func include(_ child: LayoutResult, propagation: LayoutOverflow) {
        if child.visibility == .excluded { return }
        let frame = child.frame
        let extra = propagation == .visible ? child.overflow : LayoutInsets()
        let size = sizing.metrics.size
        overflow = LayoutInsets(
            top: max(overflow.top, coordinate(extra.top - frame.y)),
            right: max(
                overflow.right, coordinate(frame.x + frame.size.width + extra.right - size.width)),
            bottom: max(
                overflow.bottom,
                coordinate(frame.y + frame.size.height + extra.bottom - size.height)),
            left: max(overflow.left, coordinate(extra.left - frame.x)))
    }

    var result: LayoutResult {
        let metrics = sizing.metrics
        return LayoutResult(
            visibility: key.visibility, frame: LayoutFrame(x: x, y: y, size: metrics.size),
            contentInsets: key.visibility == .excluded ? LayoutInsets() : insets,
            overflow: overflow, firstBaseline: metrics.firstBaseline,
            lastBaseline: metrics.lastBaseline)
    }
}

extension LayoutSolver {
    /// Publishes parent-local results and returns each changed identity once.
    /// First placement reports the entire tree. A clean pass skips all children.
    @discardableResult
    public static func layout<Host: LayoutHost>(
        _ root: Host.Node, proposal: LayoutProposal = .init(), in host: inout Host
    ) -> [Host.Node] {
        let style = host.style(of: root)
        let rootKey = PlacementKey(proposal: style.resolve(proposal), visibility: style.visibility)
        let state = host[layout: root]
        if !state.dirty, state.placement == rootKey, let previous = state.result {
            if previous.frame.x == 0 && previous.frame.y == 0 { return [] }
            host[layout: root].result = previous.at(x: 0, y: 0)
            return [root]
        }

        var changed: [Host.Node] = []
        // A single edited path may stop at a container whose contribution
        // did not change. Only follow edges that used one proposal for the
        // entire solve. A second proposal, grid track, membership edit or
        // intervening measure forces the normal dependency walk.
        if state.pendingChild != nil, state.placement == rootKey,
            state.result?.frame.x == 0, state.result?.frame.y == 0
        {
            var parents: [Host.Node] = []
            var node = root
            var current = state
            while let index = current.pendingChild {
                let child = host.child(at: index, of: node)
                let next = host[layout: child]
                guard next.pendingChild != nil,
                    next.placement?.proposal == current.sizing?.children[index].key
                else { break }
                parents.append(node)
                node = child
                current = next
            }
            if let key = current.placement, let previous = current.result,
                let index = current.pendingChild
            {
                let parentStyle = parents.isEmpty ? style : host.style(of: node)
                let previousMetrics = current.sizing?.metrics
                let measured: Sizing
                let start: Int
                if case .fixedLine = current.sizing?.reuse, previous.overflow == LayoutInsets(),
                    let line = refitLine(
                        node, index, key.proposal, previous, parentStyle, in: &host)
                {
                    measured = line
                    start = index
                } else if let prior = current.sizing, case .wrapping(let metrics) = prior.reuse,
                    let reflow = rewrap(node, index, prior, metrics, parentStyle, in: &host)
                {
                    measured = reflow
                    host[layout: node].store(reflow)
                    start = 0
                } else {
                    measured = size(node, key: key.proposal, in: &host)
                    start = 0
                }
                if parents.isEmpty || measured.metrics == previousMetrics {
                    place(
                        node, key, measured, parentStyle,
                        x: previous.frame.x, y: previous.frame.y, startingAt: start,
                        in: &host, changed: &changed)
                    if parents.isEmpty { return changed }
                    let stable = host[layout: node].result == previous
                    for parent in parents {
                        var ancestor = host[layout: parent]
                        ancestor.restoreSizing(reusePlacement: stable)
                        host[layout: parent] = ancestor
                    }
                    if stable { return changed }
                }
            }
        }
        let sizing =
            style.visibility == .excluded
            ? Sizing(key: .init(), metrics: .init()) : size(root, key: rootKey.proposal, in: &host)
        place(root, rootKey, sizing, style, x: 0, y: 0, in: &host, changed: &changed)
        return changed
    }

    private static func rewrap<Host: LayoutHost>(
        _ node: Host.Node, _ index: Int, _ prior: Sizing, _ metrics: [LayoutMetrics],
        _ style: LayoutStyle, in host: inout Host
    ) -> Sizing? {
        let child = host.child(at: index, of: node)
        let item = host.style(of: child)
        guard style.isIndependentItem(item) else { return nil }
        let proposal = item.resolve(style.flexOffer(for: item, in: prior.key.inset(style.insets)))
        var updated = metrics
        updated[index] = size(child, key: proposal, in: &host).metrics
        var plans = prior.children
        plans[index].key = proposal
        plans[index].visibility = item.visibility
        plans[index].overflow = item.overflow
        return Sizing.reflow(style, prior.key, plans, updated)
    }

    // A single edit to a definite, start-aligned line leaves its prefix
    // unchanged. Zero previous overflow means none of the skipped children
    // contributed to it. Recompute overflow from the affected suffix.
    private static func refitLine<Host: LayoutHost>(
        _ node: Host.Node, _ index: Int, _ key: LayoutProposal, _ previous: LayoutResult,
        _ style: LayoutStyle, in host: inout Host
    ) -> Sizing? {
        let child = host.child(at: index, of: node)
        let item = host.style(of: child)
        guard style.isFixedItem(item), let old = host[layout: child].result else { return nil }
        let proposal = item.resolve(style.flexOffer(for: item, in: key.inset(style.insets)))
        let metrics = size(child, key: proposal, in: &host).metrics
        guard old.firstBaseline == metrics.firstBaseline, old.lastBaseline == metrics.lastBaseline
        else { return nil }
        // Moving a later row can move the parent's last baseline.
        if style.flow == .column, old.frame.size.height != metrics.size.height,
            previous.firstBaseline != nil || previous.lastBaseline != nil,
            index + 1 < host.childCount(of: node)
        {
            return nil
        }
        return host[layout: node].sizing?.updateFixedLine(
            index, child: item, proposal: proposal, parent: style)
    }

    private static func place<Host: LayoutHost>(
        _ root: Host.Node, _ rootKey: PlacementKey, _ sizing: Sizing, _ style: LayoutStyle,
        x: Double, y: Double, startingAt start: Int = 0, in host: inout Host,
        changed: inout [Host.Node]
    ) {
        let zero = Sizing(key: LayoutProposal(), metrics: LayoutMetrics())
        // Keep generic identities separate so mutating the cursor and
        // overflow never copies a dynamically sized stack frame.
        var nodes = [root]
        var stack = [
            Placement(
                key: rootKey, sizing: sizing, count: host.childCount(of: root),
                x: x, y: y, border: style.border, insets: style.insets, propagation: style.overflow,
                index: start, flowIndex: start)
        ]
        while !stack.isEmpty {
            let top = stack.count - 1
            let index = stack[top].index
            if index == stack[top].count {
                let parent = stack.removeLast()
                let node = nodes.removeLast()
                let result = parent.result
                var state = host[layout: node]
                // The parent cursor advanced when this child was pushed.
                // The root of a partial placement keeps its old ordinal.
                if top > 0 { state.ordinal = stack[top - 1].index - 1 }
                if state.publish(result, key: parent.key) { changed.append(node) }
                host[layout: node] = state
                if top > 0 { stack[top - 1].include(result, propagation: parent.propagation) }
                continue
            }
            let child = host.child(at: index, of: nodes[top])
            let flowIndex = stack[top].flowIndex
            let parentVisibility = stack[top].key.visibility
            stack[top].index += 1
            var plan: ChildPlan
            var style: LayoutStyle?
            if flowIndex < stack[top].sizing.children.count,
                stack[top].sizing.children[flowIndex].index == index
            {
                plan = stack[top].sizing.children[flowIndex]
                stack[top].flowIndex += 1
            } else {
                let childStyle = host.style(of: child)
                style = childStyle
                plan = ChildPlan(
                    index: index, key: zero.key, visibility: .excluded,
                    position: childStyle.position, overflow: childStyle.overflow)
                if parentVisibility != .excluded, childStyle.visibility != .excluded {
                    let absolute = Absolute(
                        childStyle, block: stack[top].block, proposal: stack[top].key.proposal)
                    let measured = size(child, key: absolute.key, in: &host)
                    (plan.x, plan.y) = absolute.position(measured.metrics.size)
                    plan.key = absolute.key
                    plan.visibility = childStyle.visibility
                }
            }
            var visibility = plan.visibility
            if parentVisibility == .hidden && visibility == .visible { visibility = .hidden }
            var key = PlacementKey(proposal: plan.key, visibility: visibility)
            if plan.position == .static && visibility != .excluded {
                let block = stack[top].block
                key.inherited = LayoutFrame(
                    x: coordinate(block.x - plan.x), y: coordinate(block.y - plan.y),
                    size: block.size)
            }
            var state = host[layout: child]
            let reordered = state.ordinal != index
            state.ordinal = index
            if !state.dirty, state.placement == key, let previous = state.result {
                var result = previous
                let moved = previous.frame.x != plan.x || previous.frame.y != plan.y
                if moved {
                    result = previous.at(x: plan.x, y: plan.y)
                    state.result = result
                    changed.append(child)
                }
                if reordered || moved { host[layout: child] = state }
                stack[top].include(result, propagation: plan.overflow)
            } else {
                let cached = visibility == .excluded ? zero : state.lookup(plan.key)
                if let cached, case .plainLeaf = cached.reuse {
                    let metrics = cached.metrics
                    let result = LayoutResult(
                        visibility: visibility,
                        frame: LayoutFrame(x: plan.x, y: plan.y, size: metrics.size),
                        contentInsets: LayoutInsets(), overflow: LayoutInsets(),
                        firstBaseline: metrics.firstBaseline, lastBaseline: metrics.lastBaseline)
                    if state.publish(result, key: key) { changed.append(child) }
                    host[layout: child] = state
                    stack[top].include(result, propagation: plan.overflow)
                    continue
                }
                let childStyle = style ?? host.style(of: child)
                let measured = cached ?? size(child, key: plan.key, in: &host)
                nodes.append(child)
                stack.append(
                    Placement(
                        key: key, sizing: measured, count: host.childCount(of: child),
                        x: plan.x, y: plan.y, border: childStyle.border, insets: childStyle.insets,
                        propagation: plan.overflow))
            }
        }
    }
}

extension LayoutState {
    fileprivate mutating func restoreSizing(reusePlacement: Bool) {
        pendingChild = nil
        dirty = false
        if !reusePlacement { placement = nil }
    }

    fileprivate mutating func publish(_ result: LayoutResult, key: PlacementKey) -> Bool {
        placement = key
        dirty = false
        pendingChild = nil
        guard self.result != result else { return false }
        self.result = result
        return true
    }
}
