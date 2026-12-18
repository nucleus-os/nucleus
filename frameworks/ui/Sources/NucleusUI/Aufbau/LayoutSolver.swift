// Only a running placement pass can own a range of child assignments.
struct Prepared {
    let sizing: Sizing
    var children: Range<Int>?
    var metrics: LayoutMetrics { sizing.metrics }

    // A nonempty distributed line with an explicit empty plan range
    // has already assigned its leaves. A missing range still needs sizing.
    var assignedLeaves: Bool {
        guard children?.isEmpty == true else { return false }
        switch sizing.reuse {
        case .balancedLine, .percentageLine, .flexibleLine: return true
        default: return false
        }
    }
}

struct Sizing: Sendable {
    enum Reuse: Sendable {
        case none
        // Empty flow alone cannot rule out absolute children.
        case plainLeaf
        case paddedLeaf

        case singleAtOrigin
        case fixedLine
        case independentRow(Double)
        case independentColumn(Double)
        case measuredLine
        case equalShares(Double)
        case percentageLine([FlexRule])
        case balancedLine([FlexRule])
        case flexibleLine([FlexRule])
        case wrapping(WrapLayout)
        case stretchBreaks(StretchBreaks)
        case grid(GridProgram)

        var isLeaf: Bool {
            switch self {
            case .plainLeaf, .paddedLeaf: true
            default: false
            }
        }

        var independentAxis: LayoutFlow? {
            switch self {
            case .independentRow: .row
            case .independentColumn: .column
            default: nil
            }
        }

        var trailing: Double? {
            switch self {
            case .independentRow(let edge), .independentColumn(let edge): edge
            default: nil
            }
        }

        var canRepairMembership: Bool {
            if case .measuredLine = self { return true }
            if case .wrapping = self { return true }
            return independentAxis != nil
        }

        var keepsMembershipInputs: Bool {
            if case .grid = self { return true }
            return canRepairMembership
        }

        var allowsRefit: Bool {
            if case .fixedLine = self { return true }
            if case .percentageLine = self { return true }
            if case .flexibleLine = self { return true }
            return independentAxis != nil
        }
    }

    let key: LayoutProposal
    let metrics: LayoutMetrics
    var reuse: Reuse = .none

    // Only for lines whose children keep every baseline contribution.
    func resized(to proposal: LayoutProposal) -> Sizing {
        let value = LayoutMetrics(
            size: proposal.constrain(LayoutSize()), firstBaseline: metrics.firstBaseline,
            lastBaseline: metrics.lastBaseline)
        return Sizing(key: proposal, metrics: value, reuse: reuse)
    }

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
        return Sizing(
            key: proposal, metrics: style.outer(measured, key: proposal), reuse: .paddedLeaf)
    }
}

extension SizingScratch {
    // Do not hold a frame or range borrow over measurement. A callback may
    // query another branch of the same root using independent scratch.
    @MainActor
    mutating func push(
        _ node: View, _ count: Int, _ style: LayoutRules, _ key: LayoutProposal,
        _ resume: Sizing.Reuse?, intent: SizingIntent, pass: inout LayoutPass
    ) {
        #if LAYOUT_DIAGNOSTICS
        if node.layoutAttachment?.store.root === node {
            LayoutDiagnostics.record { $0.rootDistributions += 1 }
        }
        #endif
        let inner = key.inset(style.insets)
        frames.append(
            SizingFrame(
                node: node, intent: intent, style: style, key: key, inner: inner,
                parentItems: items.push(), parentLines: lines.push()))
        if let resume {
            frame.assigned = AssignedLine.resume(resume, count, style, key, pass: &pass)
            return
        }
        let forward =
            style.forward && key.direction == .leftToRight
            && inner.width.definite != nil && inner.height.definite != nil
        frame.fixedLine = forward && style.wrap == .noWrap
        frame.canResize = frame.fixedLine && key.permitsReflow(style.flow)
        if intent == .assignment, frame.canResize,
            key.permitsReflow(style.flow == .row ? .column : .row),
            let line = AssignedLine.compile(node, count, style, key, pass: &pass)
        {
            frame.assigned = line
            frame.cursor = line.cursor
            return
        }
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.record {
            if style.isGrid {
                $0.grids += 1
            } else if style.wrap == .noWrap {
                $0.generalLines += 1
            } else {
                $0.wrapped += 1
            }
        }
        #endif
        frame.wrapping =
            forward && style.wrap == .wrap && style.alignContent == .start
            && key.permitsReflow(style.flow)
        let prior: GridInputs? =
            style.isGrid && intent == .assignment && inner.width.definite != nil
            ? node.withLayoutState { state in
                // Only committed cells match the children's published ordinals.
                guard !state.dirty || state.staleSizing,
                    let old = state.sizing, old.key.direction == key.direction,
                    old.key.environmentRevision == key.environmentRevision,
                    case .grid(let program) = old.reuse
                else { return nil }
                // Row contributions read the column area. Definite row
                // heights affect stretch after the contribution pass.
                let sameRowOffers =
                    !state.dirty && old.key.width == key.width
                    && old.key.height.definite != nil && key.height.definite != nil
                return GridInputs(
                    program: program, sameRowOffers: sameRowOffers, dirty: state.dirty,
                    sameOrder: !state.changes.contains(.children),
                    firstAffected: state.affectedChild)
            } : nil
        items.reserveCapacity(count)
        if let prior, prior.sameOrder, prior.cells.count == count,
            prior.program.accepts(node, dirty: prior.dirty, first: prior.firstAffected)
        {
            let topology = prior.program.topology
            for index in topology.rules.indices {
                let child = topology.rules[index]
                items.append(
                    Item(
                        plan: ChildPlan(
                            index: index, key: inner, singleProposal: false,
                            visibility: child.visibility, position: child.position,
                            overflow: child.overflow), style: child))
            }
            prepareGrid(style.grid!, node: node, prior: prior, topology: topology)
            return
        }
        for index in 0..<count {
            let identity = node.layoutChild(at: index)
            var child = identity.layoutRules
            if child.visibility == .excluded || child.position == .absolute {
                frame.dense = false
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
                let provisional =
                    intent == .assignment
                    && !style.finalFlexOffer(child, in: inner, distributed: false)
                identity.withLayoutState {
                    $0.store(leaf, intent: provisional ? .provisional : intent)
                }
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
        if let grid = style.grid {
            prepareGrid(grid, node: node, prior: prior, topology: nil)
        }
    }

    @MainActor
    mutating func next(_ pass: borrowing LayoutPass) -> ChildPlan? {
        #if LAYOUT_DIAGNOSTICS
        defer {
            let bytes = bufferBytes
            LayoutDiagnostics.record { $0.sizingBuffers(stack: bytes) }
        }
        #endif
        if let line = frame.assigned {
            while frame.cursor < line.count {
                let index = line.start + frame.cursor
                if pass.plans[index].measurement == .pending { return pass.plans[index] }
                frame.cursor += 1
            }
            return nil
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

    // A preliminary offer may not generate descendants or replace the
    // committed assignment. If it becomes final, placement can promote
    // its leaf measurements or materialize just that container.
    var childIntent: SizingIntent {
        guard frame.intent == .assignment else { return frame.intent }
        if frame.assigned != nil || frame.phase == 2 { return .assignment }
        let child = items[frame.cursor].style
        let final: Bool
        if style.isGrid {
            final =
                frame.phase == 1 && !child.dependsOnHeight
                && !((child.alignSelf ?? style.alignItems) == .stretch && child.height == .auto)
        } else {
            final = style.finalFlexOffer(child, in: inner, distributed: frame.phase == 1)
        }
        return final ? .assignment : .provisional
    }

    mutating func accept(_ metrics: LayoutMetrics, descendants: Range<Int>?, pass: inout LayoutPass)
    {
        let cursor = frame.cursor
        if let start = frame.assigned?.start {
            let index = start + cursor
            frame.assigned?.accept(metrics, index: pass.plans[index].index, y: pass.plans[index].y)
            pass.plans[index].descendants = descendants
        } else {
            items[cursor].metrics = metrics
            items[cursor].plan.descendants = descendants
            items[cursor].needsSize = false
        }
        frame.cursor += 1
    }

    // In the initial flex scan, next() only returns children whose exact
    // proposal already missed on the view. Subsequent offers need a lookup.
    var probeMiss: Bool {
        if let line = frame.assigned { return line.reuse.independentAxis != nil }
        return frame.phase == 0 && !style.isGrid
    }
    var needsStyle: Bool { frame.assigned != nil }
    var requestedStyle: LayoutRules { items[frame.cursor].style }

    mutating func finish(_ pass: inout LayoutPass) -> Prepared {
        defer {
            let completed = frames.removeLast()
            items.pop(completed.parentItems)
            lines.pop(completed.parentLines)
            if completed.style.isGrid { popGrid() }
        }
        let key = frame.key
        if let line = frame.assigned {
            let metrics = LayoutMetrics(
                size: key.constrain(LayoutSize()), firstBaseline: line.first,
                lastBaseline: line.last)
            #if LAYOUT_DIAGNOSTICS
            let bytes = pass.bytes
            LayoutDiagnostics.record {
                $0.plansBuilt += line.count
                $0.assignmentBuffers(bytes)
            }
            #endif
            return Prepared(
                sizing: Sizing(key: key, metrics: metrics, reuse: line.reuse),
                children: line.start..<(line.start + line.count))
        }
        let assigning = frame.intent == .assignment
        let size = style.isGrid ? placeGrid(assigning: assigning) : placeLines(assigning: assigning)
        var first: Double?
        var last: Double?
        let edges = style.insets
        let start = pass.plans.count
        if assigning {
            pass.reserve(items.count)
            #if LAYOUT_DIAGNOSTICS
            let count = items.count
            LayoutDiagnostics.record { $0.plansBuilt += count }
            #endif
        }
        for i in items.indices {
            var plan = items[i].plan
            if first == nil, let baseline = items[i].metrics.firstBaseline {
                first = coordinate(plan.y + baseline)
            }
            if let baseline = items[i].metrics.lastBaseline { last = coordinate(plan.y + baseline) }
            if !assigning { continue }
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
            pass.plans.append(plan)
        }
        let metrics = LayoutMetrics(size: size, firstBaseline: first, lastBaseline: last)
        #if LAYOUT_DIAGNOSTICS
        let bytes = pass.bytes
        LayoutDiagnostics.record { $0.assignmentBuffers(bytes) }
        #endif
        let reuse: Sizing.Reuse
        if style.isGrid, let program = grids[grids.count - 1].unchanged {
            reuse = .grid(program)
        } else if style.isGrid, let cells = grids[grids.count - 1].cells,
            let topology = grids[grids.count - 1].topology
        {
            reuse = .grid(
                GridProgram(cells: cells, topology: topology, bases: grids[grids.count - 1].bases))
        } else {
            reuse = assigning ? lineReuse() : contributionReuse()
        }
        let sizing = Sizing(key: key, metrics: style.outer(metrics, key: key), reuse: reuse)
        return Prepared(sizing: sizing, children: assigning ? start..<pass.plans.count : nil)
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
        guard let attachment = node.layoutAttachment else { return }
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        defer {
            let elapsed = start.duration(to: .now)
            LayoutDiagnostics.record { $0.invalidationTime += elapsed }
        }
        #endif
        attachment.store.enqueue(attachment.token, change)
    }

    /// Queries the outer size and baselines without changing published results.
    static func measure(
        _ root: View, proposal: LayoutProposal = .init()
    ) -> LayoutMetrics {
        let store = root.ensureLayoutAttachment().store
        store.hasQueries = true
        store.flushEdits()
        let style = root.layoutRules
        if style.visibility == .excluded { return LayoutMetrics() }
        var pass = LayoutPass()
        return size(root, style: style, key: style.resolve(proposal), pass: &pass, intent: .query)
            .metrics
    }

    static func size(
        _ root: View, style rootStyle: LayoutRules, key: LayoutProposal,
        pass: inout LayoutPass, intent rootIntent: SizingIntent = .assignment
    ) -> Prepared {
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
        var intent = rootIntent
        while true {
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.sizingVisits += 1 }
            #endif
            // Return metrics and, for final offers, indices into this pass.
            var metrics: LayoutMetrics
            var descendants: Range<Int>?
            let request: LayoutState.Request
            if !work.frames.isEmpty {
                request =
                    work.probeMiss
                    ? .solve
                    : node.withLayoutState { $0.request(proposal, intent: intent) }
            } else {
                if let cached = node.withLayoutState({
                    $0.resolved(proposal, intent: intent)
                }),
                    intent != .assignment || cached.reuse.isLeaf
                {
                    if intent == .assignment { node.withLayoutState { $0.sizing = cached } }
                    return Prepared(sizing: cached)
                }
                request = .solve
            }
            switch request {
            case .hit(let cached):
                metrics = cached
            case .leaf:
                let result = Sizing.leaf(node.measureLeaf(proposal: proposal), key: proposal)
                node.withLayoutState { $0.store(result, intent: intent) }
                metrics = result.metrics
            case .solve:
                let result: Prepared
                let style =
                    work.frames.isEmpty
                    ? rootStyle : work.needsStyle ? node.layoutRules : work.requestedStyle
                let count = node.layoutChildCount
                if count == 0 && !style.isGrid {
                    result = Prepared(sizing: .measureLeaf(node, style, proposal))
                } else {
                    var resume =
                        intent == .assignment
                        ? node.withLayoutState { $0.resume(to: proposal, style: style) } : nil
                    if case .patch(let first, let reuse) = resume {
                        resume = AssignedLine.patch(node, first, reuse, style, proposal)
                    }
                    if case .line(let reuse) = resume,
                        let line = AssignedLine.assignLeaves(
                            node, reuse, style, proposal, store: store)
                    {
                        result = Prepared(sizing: line, children: 0..<0)
                    } else if case .wrap(let prior, let stationary) = resume {
                        result = reflow(
                            style, proposal, prior, metrics: prior.metrics,
                            prefix: prior.metrics.count, tail: 0, stationary: stationary,
                            pass: &pass)
                    } else if case .membership(let start, let tail, let reuse) = resume,
                        let repaired = repairMembership(
                            node, count, style, proposal, start: start, tail: tail,
                            reuse: reuse, pass: &pass)
                    {
                        result = repaired
                    } else {
                        let line: Sizing.Reuse?
                        if case .line(let value) = resume { line = value } else { line = nil }
                        work.push(
                            node, count, style, proposal, line, intent: intent, pass: &pass)
                        if let plan = work.next(pass) {
                            intent = work.childIntent
                            node = node.layoutChild(at: plan.index)
                            proposal = plan.key
                            continue
                        }
                        result = work.finish(&pass)
                    }
                }
                node.withLayoutState { $0.store(result.sizing, intent: intent) }
                if work.frames.isEmpty { return result }
                metrics = result.metrics
                descendants = result.children
            }
            while !work.frames.isEmpty {
                work.accept(metrics, descendants: descendants, pass: &pass)
                let identity = work.frame.node
                if let plan = work.next(pass) {
                    intent = work.childIntent
                    node = identity.layoutChild(at: plan.index)
                    proposal = plan.key
                    break
                }
                intent = work.frame.intent
                let result = work.finish(&pass)
                identity.withLayoutState {
                    $0.store(result.sizing, intent: intent)
                }
                if work.frames.isEmpty { return result }
                metrics = result.metrics
                descendants = result.children
            }
        }
    }
}
