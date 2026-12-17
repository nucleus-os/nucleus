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
    var hasTrailingOverflow = false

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
        if extra.right > 0 || extra.bottom > 0 { hasTrailingOverflow = true }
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
        var changed: [Host.Node] = []
        switch host.withLayoutState(of: root, { $0.start(rootKey) }) {
        case .clean: return []
        case .moved: return [root]
        case .solve: break
        // A single edited path may stop at a container whose contribution
        // did not change. Only follow edges that used one proposal for the
        // entire solve. A second proposal, grid track, membership edit or
        // intervening measure forces the normal dependency walk.
        case .follow(var edge):
            var parents: [Host.Node] = []
            var node = root
            while true {
                let child = host.child(at: edge.index, of: node)
                guard
                    let next = host.withLayoutState(
                        of: child,
                        {
                            $0.placement?.proposal == edge.proposal ? $0.dependency : nil
                        })
                else { break }
                parents.append(node)
                node = child
                edge = next
            }
            // Keep the child plan uniquely owned for in-place fixed-line edits.
            let prior = host.withLayoutState(of: node) {
                PriorLayout(
                    key: $0.placement, result: $0.result,
                    metrics: $0.sizing?.metrics, reuse: $0.sizing?.reuse)
            }
            if let key = prior.key, let previous = prior.result {
                let index = edge.index
                let parentStyle = parents.isEmpty ? style : host.style(of: node)
                let measured: Sizing
                let start: Int
                var end: Int?
                if prior.reuse?.allowsRefit == true, previous.overflow == LayoutInsets(),
                    let line = refitLine(
                        node, index, key.proposal, previous, parentStyle, in: &host)
                {
                    measured = line.sizing
                    end = line.end
                    start = index
                } else if case .wrapping(let metrics) = prior.reuse,
                    let sizing = host.withLayoutState(of: node, { $0.sizing }),
                    let reflow = rewrap(node, index, sizing, metrics, parentStyle, in: &host)
                {
                    measured = reflow
                    host.withLayoutState(of: node) { $0.store(reflow) }
                    start = 0
                } else {
                    measured = size(node, style: parentStyle, key: key.proposal, in: &host)
                    start = 0
                }
                if parents.isEmpty || measured.metrics == prior.metrics {
                    place(
                        node, key, measured, parentStyle,
                        x: previous.frame.x, y: previous.frame.y, startingAt: start,
                        endingBefore: end, in: &host, changed: &changed)
                    if parents.isEmpty { return changed }
                    let stable = host.withLayoutState(of: node) { $0.result == previous }
                    for parent in parents {
                        host.withLayoutState(of: parent) {
                            $0.restoreSizing(reusePlacement: stable)
                        }
                    }
                    if stable { return changed }
                }
            }
        }
        let sizing =
            style.visibility == .excluded
            ? Sizing(key: .init(), metrics: .init())
            : size(root, style: style, key: rootKey.proposal, in: &host)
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
        updated[index] = size(child, style: item, key: proposal, in: &host).metrics
        var plans = prior.children
        plans[index].key = proposal
        plans[index].visibility = item.visibility
        plans[index].overflow = item.overflow
        return Sizing.reflow(style, prior.key, plans, updated)
    }

    // A single edit to a definite, start-aligned line leaves its prefix
    // unchanged. Zero previous overflow means none of the skipped children
    // contributed to it. Include the suffix only if its positions change.
    private static func refitLine<Host: LayoutHost>(
        _ node: Host.Node, _ index: Int, _ key: LayoutProposal, _ previous: LayoutResult,
        _ style: LayoutStyle, in host: inout Host
    ) -> LineRefit? {
        let child = host.child(at: index, of: node)
        let item = host.style(of: child)
        guard style.isFixedItem(item), let old = host.withLayoutState(of: child, { $0.result })
        else { return nil }
        let proposal = item.resolve(style.flexOffer(for: item, in: key.inset(style.insets)))
        let metrics = size(child, style: item, key: proposal, in: &host).metrics
        guard old.firstBaseline == metrics.firstBaseline, old.lastBaseline == metrics.lastBaseline
        else { return nil }
        // Moving a later row can move the parent's last baseline.
        if style.flow == .column, old.frame.size.height != metrics.size.height,
            previous.firstBaseline != nil || previous.lastBaseline != nil,
            index + 1 < host.childCount(of: node)
        {
            return nil
        }
        return host.withLayoutState(of: node) {
            $0.sizing?.updateFixedLine(index, child: item, proposal: proposal, parent: style)
        }
    }

    private static func place<Host: LayoutHost>(
        _ root: Host.Node, _ rootKey: PlacementKey, _ sizing: Sizing, _ style: LayoutStyle,
        x: Double, y: Double, startingAt start: Int = 0, endingBefore end: Int? = nil,
        in host: inout Host,
        changed: inout [Host.Node]
    ) {
        #if LAYOUT_PHASES
        let priorSizing = MainActor.assumeIsolated { LayoutDiagnostics.current.sizingTime }
        let started = ContinuousClock.now
        defer {
            let elapsed = started.duration(to: .now)
            LayoutDiagnostics.record {
                $0.placementTime += elapsed - ($0.sizingTime - priorSizing)
            }
        }
        #elseif LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.record { $0.placementVisits += 1 }
        defer { LayoutDiagnostics.record { $0.placementBuffers(0) } }
        #endif
        let zero = Sizing(key: LayoutProposal(), metrics: LayoutMetrics())
        // Keep generic identities separate so mutating the cursor and
        // overflow never copies a dynamically sized stack frame.
        var nodes = [root]
        var stack = [
            Placement(
                key: rootKey, sizing: sizing, count: end ?? host.childCount(of: root),
                x: x, y: y, border: style.border, insets: style.insets, propagation: style.overflow,
                index: start, flowIndex: start)
        ]
        while !stack.isEmpty {
            #if LAYOUT_DIAGNOSTICS
            let bytes =
                stack.capacity * MemoryLayout<Placement>.stride
                + nodes.capacity * MemoryLayout<Host.Node>.stride
            LayoutDiagnostics.record { $0.placementBuffers(bytes) }
            #endif
            let top = stack.count - 1
            let index = stack[top].index
            if index == stack[top].count {
                let parent = stack.removeLast()
                let node = nodes.removeLast()
                let result = parent.result
                // The parent cursor advanced when this child was pushed.
                // The root of a partial placement keeps its old ordinal.
                let ordinal = top > 0 ? stack[top - 1].index - 1 : nil
                let updated = host.withLayoutState(of: node) {
                    let changed = $0.publish(result, key: parent.key, ordinal: ordinal)
                    $0.publishedLine = false
                    if parent.sizing.reuse.independentAxis != nil,
                        !parent.hasTrailingOverflow, top > 0 || (start == 0 && end == nil)
                    {
                        $0.publishedLine = true
                    }
                    return changed
                }
                if updated { changed.append(node) }
                if top > 0 { stack[top - 1].include(result, propagation: parent.propagation) }
                continue
            }
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.placementVisits += 1 }
            #endif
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
                    let measured = size(child, style: childStyle, key: absolute.key, in: &host)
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
            let placement = host.withLayoutState(of: child) {
                $0.place(key, ordinal: index, x: plan.x, y: plan.y)
            }
            switch placement {
            case .placed(let result, let updated):
                if updated { changed.append(child) }
                stack[top].include(result, propagation: plan.overflow)
            case .descend(let cached):
                let childStyle = style ?? host.style(of: child)
                let measured =
                    visibility == .excluded
                    ? zero : cached ?? size(child, style: childStyle, key: plan.key, in: &host)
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

private struct PendingChild {
    let index: Int
    let proposal: LayoutProposal
}

// A named result avoids initializing tuple metadata on the first edit
// through the generic host callback.
private struct PriorLayout {
    let key: PlacementKey?
    let result: LayoutResult?
    let metrics: LayoutMetrics?
    let reuse: Sizing.Reuse?
}

private enum RootAction {
    case clean, moved, solve
    case follow(PendingChild)
}

private enum ChildPlacement {
    case placed(LayoutResult, changed: Bool)
    case descend(Sizing?)
}

extension LayoutState {
    fileprivate var dependency: PendingChild? {
        guard let index = pendingChild, let sizing else { return nil }
        return PendingChild(index: index, proposal: sizing.children[index].key)
    }

    fileprivate mutating func start(_ key: PlacementKey) -> RootAction {
        guard placement == key, let previous = result else { return .solve }
        let atOrigin = previous.frame.x == 0 && previous.frame.y == 0
        if !dirty {
            if atOrigin { return .clean }
            result = previous.at(x: 0, y: 0)
            return .moved
        }
        if atOrigin, let edge = dependency { return .follow(edge) }
        return .solve
    }

    fileprivate mutating func restoreSizing(reusePlacement: Bool) {
        pendingChild = nil
        dirty = false
        if !reusePlacement { placement = nil }
    }

    // Resolve a translated child or measured leaf in one host access.
    // End the access before descending or invoking any host callback.
    fileprivate mutating func place(
        _ key: PlacementKey, ordinal: Int, x: Double, y: Double
    ) -> ChildPlacement {
        if !dirty, placement == key, let previous = result {
            self.ordinal = ordinal
            if previous.frame.x == x && previous.frame.y == y {
                return .placed(previous, changed: false)
            }
            let moved = previous.at(x: x, y: y)
            result = moved
            return .placed(moved, changed: true)
        }
        guard key.visibility != .excluded, let cached = lookup(key.proposal) else {
            return .descend(nil)
        }
        let overflow: LayoutInsets
        if case .plainLeaf = cached.reuse {
            overflow = LayoutInsets()
        } else if publishedLine, let axis = cached.reuse.independentAxis {
            // Every child is positioned relative to this line. Its local
            // frame and the cross-axis overflow survive a main-axis resize.
            guard let old = placement, let previous = result, let last = cached.children.last,
                old.visibility == key.visibility,
                old.proposal.environmentRevision == key.proposal.environmentRevision,
                old.proposal.direction == key.proposal.direction
            else { return .descend(cached) }
            let size = cached.metrics.size
            if axis == .row {
                guard old.proposal.height == key.proposal.height else { return .descend(cached) }
                let right = coordinate(last.x + last.key.width.definite! - size.width)
                overflow = LayoutInsets(
                    top: previous.overflow.top, right: right,
                    bottom: previous.overflow.bottom, left: previous.overflow.left)
            } else {
                guard old.proposal.width == key.proposal.width else { return .descend(cached) }
                let bottom = coordinate(last.y + last.key.height.definite! - size.height)
                overflow = LayoutInsets(
                    top: previous.overflow.top, right: previous.overflow.right,
                    bottom: bottom, left: previous.overflow.left)
            }
        } else {
            return .descend(cached)
        }
        let metrics = cached.metrics
        let box = LayoutResult(
            visibility: key.visibility,
            frame: LayoutFrame(x: x, y: y, size: metrics.size),
            contentInsets: LayoutInsets(), overflow: overflow,
            firstBaseline: metrics.firstBaseline, lastBaseline: metrics.lastBaseline)
        return .placed(box, changed: publish(box, key: key, ordinal: ordinal))
    }

    fileprivate mutating func publish(_ result: LayoutResult, key: PlacementKey, ordinal: Int?)
        -> Bool
    {
        if let ordinal { self.ordinal = ordinal }
        placement = key
        dirty = false
        pendingChild = nil
        guard self.result != result else { return false }
        self.result = result
        return true
    }
}
