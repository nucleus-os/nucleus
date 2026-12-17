struct Sizing: Sendable {
    enum Reuse: Sendable {
        case none
        // Empty flow alone cannot rule out absolute children.
        case plainLeaf
        case fixedLine
        case independentRow
        case independentColumn
        case flexibleLine([FlexRule])
        case wrapping([LayoutMetrics])

        var independentAxis: LayoutFlow? {
            switch self {
            case .independentRow: .row
            case .independentColumn: .column
            default: nil
            }
        }

        var allowsRefit: Bool {
            if case .fixedLine = self { return true }
            return independentAxis != nil
        }
    }

    let key: LayoutProposal
    let metrics: LayoutMetrics
    var children: [ChildPlan] = []
    var reuse: Reuse = .none

    // A resolved proposal has already consumed the percentage bases.
    // For an unpadded leaf the content and outer proposals are identical.
    static func leaf(_ measured: LayoutMetrics, key: LayoutProposal) -> Sizing {
        let metrics = LayoutMetrics(
            size: key.constrain(measured.size), firstBaseline: measured.firstBaseline,
            lastBaseline: measured.lastBaseline)
        return Sizing(key: key, metrics: metrics, reuse: .plainLeaf)
    }

    static func measureLeaf<Host: LayoutHost>(
        _ node: Host.Node, _ style: LayoutStyle, _ proposal: LayoutProposal, in host: inout Host
    ) -> Sizing {
        let insets = style.insets
        if insets == LayoutInsets() {
            return .leaf(host.measure(node, proposal: proposal), key: proposal)
        }
        let measured = host.measure(node, proposal: proposal.inset(insets))
        return Sizing(key: proposal, metrics: style.outer(measured, key: proposal))
    }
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
    var wrapping: Bool
    var independent = true
    var canResize = false
    private var resized: ResizedLine?
    var columns = Tracks()
    var rows = Tracks()
    var rowBaselines: [Baselines] = []
    private var phase = 0
    private var cursor = 0
    #if LAYOUT_DIAGNOSTICS
    private(set) var recordedBytes = 0
    #endif

    init(_ line: consuming ResizedLine, style: LayoutStyle, key: LayoutProposal) {
        self.style = style
        self.key = key
        inner = key
        fixedLine = false
        wrapping = false
        line.assign(style, key)
        resized = line
    }

    init<Host: LayoutHost>(
        _ node: Host.Node, _ count: Int, _ style: LayoutStyle, _ key: LayoutProposal,
        _ host: inout Host
    ) {
        self.style = style
        self.key = key
        inner = key.inset(style.insets)
        let forward =
            style.grid == nil && !style.reverse
            && style.flexSizing == .flexible && style.justifyContent == .start
            && key.direction == .leftToRight && style.insets == LayoutInsets()
            && inner.width.definite != nil && inner.height.definite != nil
        fixedLine = forward && style.wrap == .noWrap
        canResize = fixedLine && key.permitsReflow(style.flow)
        wrapping =
            forward && style.wrap == .wrap && style.alignContent == .start
            && key.permitsReflow(style.flow)
        items.reserveCapacity(count)
        for index in 0..<count {
            let identity = host.child(at: index, of: node)
            var child = host.style(of: identity)
            if child.visibility == .excluded || child.position == .absolute {
                fixedLine = false
                wrapping = false
                canResize = false
                continue
            }
            if fixedLine {
                if !style.isFixedItem(child) {
                    fixedLine = false
                } else if child.dependsOnMainSize(style.flow) {
                    independent = false
                }
            }
            if wrapping && !style.isIndependentItem(child) { wrapping = false }
            // An intrinsic basis replaces the preferred main dimension
            // during both the initial query and any cross-axis stretch.
            if style.grid == nil, child.basis.intrinsic != nil {
                if style.flow == .row {
                    child.width = child.basis
                } else {
                    child.height = child.basis
                }
            }
            // A definite flex basis can form a line without probing the
            // subtree at a width that distribution will immediately replace.
            let base = style.flow == .row ? inner.width.definite : inner.height.definite
            let dimension = style.flow == .row ? child.width : child.height
            let preferred = child.basis == .auto ? dimension : child.basis
            let deferSize =
                style.grid == nil && (child.grow > 0 || child.shrink > 0)
                && preferred.length(base) != nil
            let probe = style.grid == nil && !deferSize
            let proposal = probe ? child.resolve(style.flexOffer(for: child, in: inner)) : inner
            var cached =
                probe ? host.withLayoutState(of: identity) { $0.lookup(proposal)?.metrics } : nil
            // Resolve initial leaf misses while the identity and style are
            // in hand. Only unfinished containers need a second visit.
            if probe, cached == nil, child.grid == nil, host.childCount(of: identity) == 0 {
                #if LAYOUT_DIAGNOSTICS
                LayoutDiagnostics.record { $0.sizingVisits += 1 }
                #endif
                let leaf = Sizing.measureLeaf(identity, child, proposal, in: &host)
                host.withLayoutState(of: identity) { $0.store(leaf) }
                cached = leaf.metrics
            }
            items.append(
                Item(
                    plan: ChildPlan(
                        index: index, key: proposal,
                        singleProposal: probe,
                        visibility: child.visibility, position: child.position,
                        overflow: child.overflow), style: child,
                    metrics: cached ?? LayoutMetrics(),
                    needsSize: !deferSize && cached == nil, deferred: deferSize))
        }
        if let grid = style.grid { prepareGrid(grid) }
    }

    func next() -> ChildPlan? {
        if let resized {
            return cursor < resized.plans.count ? resized.plans[cursor] : nil
        }
        #if LAYOUT_DIAGNOSTICS
        defer {
            let bytes = bufferBytes
            let delta = bytes - recordedBytes
            LayoutDiagnostics.record { $0.sizingBuffers(delta: delta) }
            recordedBytes = bytes
        }
        #endif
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
        if resized != nil {
            resized?.accept(metrics, at: cursor)
        } else {
            items[cursor].metrics = metrics
            items[cursor].needsSize = false
        }
        cursor += 1
    }

    // In the initial flex scan, next() only returns children whose exact
    // proposal already missed in the host. Subsequent offers need a lookup.
    var probeMiss: Bool { phase == 0 && resized == nil && style.grid == nil }
    var needsStyle: Bool { resized != nil }
    var requestedStyle: LayoutStyle { items[cursor].style }

    func finish() -> Sizing {
        if let resized {
            let metrics = LayoutMetrics(
                size: key.constrain(LayoutSize()), firstBaseline: resized.first,
                lastBaseline: resized.last)
            return Sizing(
                key: key, metrics: metrics, children: resized.plans,
                reuse: .flexibleLine(resized.rules))
        }
        #if LAYOUT_DIAGNOSTICS
        let bytes = recordedBytes
        let count = items.count
        LayoutDiagnostics.record {
            $0.sizingBuffers(delta: -bytes)
            $0.plansBuilt += count
        }
        #endif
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
        let reuse = lineReuse()
        return Sizing(
            key: key, metrics: style.outer(metrics, key: key), children: plans, reuse: reuse)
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
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        defer {
            let elapsed = start.duration(to: .now)
            LayoutDiagnostics.record { $0.invalidationTime += elapsed }
        }
        #endif
        var current: Host.Node? = node
        var child: Int?
        while let next = current {
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.invalidationVisits += 1 }
            #endif
            let propagate = host.withLayoutState(of: next) { $0.invalidate(child: &child) }
            if !propagate { break }
            current = host.parent(of: next)
        }
    }

    /// Queries the outer size and baselines without changing published results.
    public static func measure<Host: LayoutHost>(
        _ root: Host.Node, proposal: LayoutProposal = .init(), in host: inout Host
    ) -> LayoutMetrics {
        let style = host.style(of: root)
        if style.visibility == .excluded { return LayoutMetrics() }
        return size(root, style: style, key: style.resolve(proposal), in: &host).metrics
    }

    static func size<Host: LayoutHost>(
        _ root: Host.Node, style rootStyle: LayoutStyle, key: LayoutProposal, in host: inout Host
    ) -> Sizing {
        // Keep identities out of the sizing frames. A leaf uses the style
        // collected by its parent and never pushes a frame of its own.
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        defer {
            let elapsed = start.duration(to: .now)
            LayoutDiagnostics.record { $0.sizingTime += elapsed }
        }
        #elseif LAYOUT_DIAGNOSTICS
        defer { LayoutDiagnostics.record { $0.sizingBuffers(stack: 0) } }
        #endif
        var stack: [Container] = []
        var parents: [Host.Node] = []
        var node = root
        var proposal = key
        while true {
            #if LAYOUT_DIAGNOSTICS
            let bytes =
                stack.capacity * MemoryLayout<Container>.stride
                + parents.capacity * MemoryLayout<Host.Node>.stride
            LayoutDiagnostics.record {
                $0.sizingVisits += 1
                $0.sizingBuffers(stack: bytes)
            }
            #endif
            // A parent only consumes metrics. Return the complete sizing
            // to the root caller and leave child plans in host storage.
            var metrics: LayoutMetrics
            let request: LayoutState.Request
            if let parent = stack.last {
                request =
                    parent.probeMiss
                    ? .solve : host.withLayoutState(of: node) { $0.request(proposal) }
            } else {
                if let cached = host.withLayoutState(of: node, { $0.resolved(proposal) }) {
                    return cached
                }
                request = .solve
            }
            switch request {
            case .hit(let cached):
                metrics = cached
            case .leaf:
                let result = Sizing.leaf(host.measure(node, proposal: proposal), key: proposal)
                host.withLayoutState(of: node) { $0.store(result) }
                metrics = result.metrics
            case .solve:
                let result: Sizing
                let style =
                    stack.last?.needsStyle == true
                    ? host.style(of: node) : stack.last?.requestedStyle ?? rootStyle
                let count = host.childCount(of: node)
                if count == 0 && style.grid == nil {
                    result = .measureLeaf(node, style, proposal, in: &host)
                } else {
                    let resume = host.withLayoutState(of: node) {
                        $0.resume(to: proposal, style: style)
                    }
                    if case .complete(let reflow) = resume {
                        result = reflow
                    } else {
                        let work: Container
                        if case .line(let line) = resume {
                            work = Container(line, style: style, key: proposal)
                        } else {
                            work = Container(node, count, style, proposal, &host)
                        }
                        if let plan = work.next() {
                            stack.append(work)
                            parents.append(node)
                            node = host.child(at: plan.index, of: node)
                            proposal = plan.key
                            continue
                        }
                        result = work.finish()
                    }
                }
                host.withLayoutState(of: node) { $0.store(result) }
                if stack.isEmpty { return result }
                metrics = result.metrics
            }
            while let parent = stack.last {
                parent.accept(metrics)
                if let plan = parent.next() {
                    node = host.child(at: plan.index, of: parents[parents.count - 1])
                    proposal = plan.key
                    break
                }
                let result = parent.finish()
                let identity = parents.removeLast()
                host.withLayoutState(of: identity) { $0.store(result) }
                stack.removeLast()
                if stack.isEmpty { return result }
                metrics = result.metrics
            }
        }
    }
}
