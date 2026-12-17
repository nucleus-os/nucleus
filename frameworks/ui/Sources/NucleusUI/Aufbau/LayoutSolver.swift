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

    @MainActor
    static func measureLeaf(
        _ node: View, _ style: LayoutRules, _ proposal: LayoutProposal
    ) -> Sizing {
        let insets = style.insets
        if insets == LayoutInsets() {
            return .leaf(node.measureLeaf(proposal: proposal), key: proposal)
        }
        let measured = node.measureLeaf(proposal: proposal.inset(insets))
        return Sizing(key: proposal, metrics: style.outer(measured, key: proposal))
    }
}

extension SizingScratch {
    // Do not hold a frame or range borrow over measurement. A callback may
    // query another branch of the same root using independent scratch.
    @MainActor
    mutating func push(
        _ node: View, _ count: Int, _ style: LayoutRules, _ key: LayoutProposal,
        _ resume: consuming LayoutState.Resume?
    ) {
        let inner = key.inset(style.insets)
        frames.append(
            SizingFrame(
                node: node, style: style, key: key, inner: inner,
                parentItems: items.push(), parentLines: lines.push()))
        if case .line(var line) = resume {
            line.assign(style, key)
            frame.resized = line
            return
        }
        let forward =
            style.forward && key.direction == .leftToRight
            && inner.width.definite != nil && inner.height.definite != nil
        frame.fixedLine = forward && style.wrap == .noWrap
        frame.canResize = frame.fixedLine && key.permitsReflow(style.flow)
        frame.wrapping =
            forward && style.wrap == .wrap && style.alignContent == .start
            && key.permitsReflow(style.flow)
        items.reserveCapacity(count)
        for index in 0..<count {
            let identity = node.layoutChild(at: index)
            var child = identity.layoutRules
            if child.visibility == .excluded || child.position == .absolute {
                frame.fixedLine = false
                frame.wrapping = false
                frame.canResize = false
                continue
            }
            if frame.fixedLine {
                if !style.isFixedItem(child) {
                    frame.fixedLine = false
                } else if child.dependsOnMainSize(style.flow) {
                    frame.independent = false
                }
            }
            if frame.wrapping && !style.isIndependentItem(child) { frame.wrapping = false }
            // An intrinsic basis replaces the preferred main dimension
            // during both the initial query and any cross-axis stretch.
            if !style.isGrid, child.basis.intrinsic != nil {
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
                !style.isGrid && (child.grow > 0 || child.shrink > 0)
                && preferred.length(base) != nil
            let probe = !style.isGrid && !deferSize
            let proposal = probe ? child.resolve(style.flexOffer(for: child, in: inner)) : inner
            var cached =
                probe ? identity.withLayoutState { $0.lookup(proposal)?.metrics } : nil
            // Resolve initial leaf misses while the identity and style are
            // in hand. Only unfinished containers need a second visit.
            if probe, cached == nil, !child.isGrid, identity.layoutChildCount == 0 {
                #if LAYOUT_DIAGNOSTICS
                LayoutDiagnostics.record { $0.sizingVisits += 1 }
                #endif
                let leaf = Sizing.measureLeaf(identity, child, proposal)
                identity.withLayoutState { $0.store(leaf) }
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

    mutating func next() -> ChildPlan? {
        #if LAYOUT_DIAGNOSTICS
        defer {
            let bytes = bufferBytes
            LayoutDiagnostics.record { $0.sizingBuffers(stack: bytes) }
        }
        #endif
        if let resized = frame.resized {
            return frame.cursor < resized.plans.count ? resized.plans[frame.cursor] : nil
        }
        while true {
            while frame.cursor < items.count {
                if items[frame.cursor].needsSize { return items[frame.cursor].plan }
                frame.cursor += 1
            }
            if frame.phase == 2 { return nil }
            if !style.isGrid {
                if frame.phase == 0 { formLines() } else { sizeLines() }
            } else {
                if frame.phase == 0 { sizeColumns() } else { sizeRows() }
            }
            frame.phase += 1
            frame.cursor = 0
        }
    }

    mutating func accept(_ metrics: LayoutMetrics) {
        let cursor = frame.cursor
        if frame.resized != nil {
            frame.resized?.accept(metrics, at: cursor)
        } else {
            items[cursor].metrics = metrics
            items[cursor].needsSize = false
        }
        frame.cursor += 1
    }

    // In the initial flex scan, next() only returns children whose exact
    // proposal already missed on the view. Subsequent offers need a lookup.
    var probeMiss: Bool { frame.phase == 0 && frame.resized == nil && !style.isGrid }
    var needsStyle: Bool { frame.resized != nil }
    var requestedStyle: LayoutRules { items[frame.cursor].style }

    mutating func finish() -> Sizing {
        defer {
            let completed = frames.removeLast()
            items.pop(completed.parentItems)
            lines.pop(completed.parentLines)
            if completed.style.isGrid { popGrid() }
        }
        let key = frame.key
        if let resized = frame.resized {
            let metrics = LayoutMetrics(
                size: key.constrain(LayoutSize()), firstBaseline: resized.first,
                lastBaseline: resized.last)
            return Sizing(
                key: key, metrics: metrics, children: resized.plans,
                reuse: .flexibleLine(resized.rules))
        }
        #if LAYOUT_DIAGNOSTICS
        let count = items.count
        LayoutDiagnostics.record {
            $0.plansBuilt += count
        }
        #endif
        let size = !style.isGrid ? placeLines() : placeGrid()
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
            if plan.position == .relative, items[i].style.hasOffsets {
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

/// Traversal uses an explicit stack proportional to depth.
@MainActor
enum LayoutSolver {
    /// Invalidates the changed contribution and its ancestor path. Report a
    /// membership change at both parents after moving a child.
    static func invalidate(
        _ node: View, _ change: LayoutChange
    ) {
        guard node.layoutAttachment != nil else { return }
        // Every kind of edit can affect both intrinsic contributions and
        // final placement. Coalesce overlapping paths until measured again.
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        defer {
            let elapsed = start.duration(to: .now)
            LayoutDiagnostics.record { $0.invalidationTime += elapsed }
        }
        #endif
        var current: View? = node
        var child: Int?
        while let next = current {
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.invalidationVisits += 1 }
            #endif
            let propagate = next.withLayoutState { $0.invalidate(child: &child) }
            if !propagate { break }
            current = next.layoutParent
        }
    }

    /// Queries the outer size and baselines without changing published results.
    static func measure(
        _ root: View, proposal: LayoutProposal = .init()
    ) -> LayoutMetrics {
        root.ensureLayoutAttachment().store.hasQueries = true
        let style = root.layoutRules
        if style.visibility == .excluded { return LayoutMetrics() }
        return size(root, style: style, key: style.resolve(proposal)).metrics
    }

    static func size(
        _ root: View, style rootStyle: LayoutRules, key: LayoutProposal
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
        let store = root.layoutAttachment!.store
        var work = SizingScratch()
        swap(&work, &store.sizingScratch)
        defer {
            assert(work.frames.isEmpty)
            if work.bufferBytes <= store.sizingLimit { swap(&work, &store.sizingScratch) }
        }
        var node = root
        var proposal = key
        while true {
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.sizingVisits += 1 }
            #endif
            // A parent only consumes metrics. Return the complete sizing
            // to the root caller and leave child plans in view storage.
            var metrics: LayoutMetrics
            let request: LayoutState.Request
            if !work.frames.isEmpty {
                request =
                    work.probeMiss
                    ? .solve : node.withLayoutState { $0.request(proposal) }
            } else {
                if let cached = node.withLayoutState({ $0.resolved(proposal) }) {
                    return cached
                }
                request = .solve
            }
            switch request {
            case .hit(let cached):
                metrics = cached
            case .leaf:
                let result = Sizing.leaf(node.measureLeaf(proposal: proposal), key: proposal)
                node.withLayoutState { $0.store(result) }
                metrics = result.metrics
            case .solve:
                let result: Sizing
                let style =
                    work.frames.isEmpty
                    ? rootStyle : work.needsStyle ? node.layoutRules : work.requestedStyle
                let count = node.layoutChildCount
                if count == 0 && !style.isGrid {
                    result = .measureLeaf(node, style, proposal)
                } else {
                    let resume = node.withLayoutState {
                        $0.resume(to: proposal, style: style)
                    }
                    if case .complete(let reflow) = resume {
                        result = reflow
                    } else {
                        work.push(node, count, style, proposal, consume resume)
                        if let plan = work.next() {
                            node = node.layoutChild(at: plan.index)
                            proposal = plan.key
                            continue
                        }
                        result = work.finish()
                    }
                }
                node.withLayoutState { $0.store(result) }
                if work.frames.isEmpty { return result }
                metrics = result.metrics
            }
            while !work.frames.isEmpty {
                work.accept(metrics)
                let identity = work.frame.node
                if let plan = work.next() {
                    node = identity.layoutChild(at: plan.index)
                    proposal = plan.key
                    break
                }
                let result = work.finish()
                identity.withLayoutState { $0.store(result) }
                if work.frames.isEmpty { return result }
                metrics = result.metrics
            }
        }
    }
}
