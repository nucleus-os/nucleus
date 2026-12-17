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

    init(_ style: LayoutRules, block: LayoutFrame, proposal: LayoutProposal) {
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

struct Placement {
    let key: PlacementKey
    let sizing: Sizing
    let children: Range<Int>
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

/// Keep the identity alive through delivery without borrowing a store buffer.
@MainActor
struct LayoutDelivery {
    let view: View
    private let token: LayoutToken

    init(_ view: View) {
        self.view = view
        token = view.layoutAttachment!.token
    }

    var result: LayoutResult? {
        guard let current = view.layoutAttachment, current.token == token else { return nil }
        return current.store.withState(token) { $0.result }
    }
}

extension LayoutSolver {
    /// Publishes parent-local results and returns each changed identity once.
    /// First placement reports the entire tree. A clean pass skips all children.
    @discardableResult
    static func layout(
        _ root: View, proposal: LayoutProposal = .init()
    ) -> [LayoutDelivery] {
        let attachment = root.ensureLayoutAttachment()
        let store = attachment.store
        let cold = !store.hasQueries
        store.hasQueries = true
        store.flushEdits()
        if let last = store.lastRootInput, last.0 == attachment.token, last.1 == proposal,
            root.withLayoutState({ !$0.dirty && $0.placement != nil })
        {
            return []
        }
        store.lastRootInput = nil
        defer { store.lastRootInput = (attachment.token, proposal) }
        var pass = LayoutPass()
        swap(&pass, &store.planScratch)
        if cold && store.count > 1 && store.root === root {
            pass.reserve(store.count - 1)
        }
        defer {
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.assignmentBuffers(0) }
            #endif
            pass.plans.removeAll()
            if pass.bytes <= store.sizingLimit { swap(&pass, &store.planScratch) }
        }
        let style = root.layoutRules
        let rootKey = PlacementKey(proposal: style.resolve(proposal), visibility: style.visibility)
        var changed: [LayoutDelivery] = []
        switch root.withLayoutState({ $0.start(rootKey) }) {
        case .clean: return []
        case .moved: return [LayoutDelivery(root)]
        case .solve: break
        // Follow a shared path only while there is exactly one affected
        // branch and it used a single offer. At a fork solve that container.
        case .follow(var index):
            var parents = UniqueArray<View>()
            swap(&parents, &store.pendingPath)
            defer {
                parents.removeAll()
                if parents.capacity <= store.pathLimit { swap(&parents, &store.pendingPath) }
            }
            var node = root
            var isolated = true
            while true {
                let child = node.layoutChild(at: index)
                let next = child.withLayoutState { state in
                    isolated = state.nextAffected < 0 && state.singleProposal
                    return state.affectedChild
                }
                guard isolated, let next else { break }
                parents.append(node)
                node = child
                index = next
            }
            let prior = node.withLayoutState {
                PriorLayout(
                    key: $0.placement, result: $0.result,
                    metrics: $0.sizing?.metrics, reuse: $0.sizing?.reuse)
            }
            if let key = prior.key, let previous = prior.result {
                let parentStyle = parents.isEmpty ? style : node.layoutRules
                let measured: Prepared
                let start: Int
                var refit: LineRefit?
                if isolated, prior.reuse?.allowsRefit == true, previous.overflow == LayoutInsets(),
                    let line = refitLine(
                        node, index, key.proposal, previous, parentStyle, pass: &pass)
                {
                    measured = line.sizing
                    refit = line
                    start = index
                } else if isolated, case .wrapping(let metrics) = prior.reuse,
                    let sizing = node.withLayoutState({ $0.sizing }),
                    let reflow = rewrap(node, index, sizing, metrics, parentStyle, pass: &pass)
                {
                    measured = reflow
                    node.withLayoutState { $0.store(reflow.sizing, intent: .assignment) }
                    start = 0
                } else {
                    measured = size(node, style: parentStyle, key: key.proposal, pass: &pass)
                    start = 0
                }
                if parents.isEmpty || measured.metrics == prior.metrics {
                    place(
                        node, key, measured, parentStyle,
                        x: previous.frame.x, y: previous.frame.y, startingAt: start,
                        refit: refit, pass: &pass, changed: &changed)
                    if parents.isEmpty { return changed }
                    let stable = node.withLayoutState { $0.result == previous }
                    for parent in parents {
                        parent.withLayoutState {
                            $0.restoreSizing(reusePlacement: stable)
                        }
                    }
                    if stable { return changed }
                }
            }
        }
        let sizing =
            style.visibility == .excluded
            ? Prepared(sizing: Sizing(key: .init(), metrics: .init()))
            : size(root, style: style, key: rootKey.proposal, pass: &pass)
        place(root, rootKey, sizing, style, x: 0, y: 0, pass: &pass, changed: &changed)
        return changed
    }

    private static func rewrap(
        _ node: View, _ index: Int, _ prior: Sizing, _ metrics: [LayoutMetrics],
        _ style: LayoutRules, pass: inout LayoutPass
    ) -> Prepared? {
        let child = node.layoutChild(at: index)
        let item = child.layoutRules
        guard style.isIndependentItem(item) else { return nil }
        let proposal = item.resolve(style.flexOffer(for: item, in: prior.key.inset(style.insets)))
        var updated = metrics
        let childSize = size(child, style: item, key: proposal, pass: &pass)
        updated[index] = childSize.metrics
        let edit = ChildPlan(
            index: index, key: proposal, descendants: childSize.children, singleProposal: true,
            visibility: item.visibility, position: item.position, overflow: item.overflow)
        return reflow(style, prior.key, updated, edit: edit, pass: &pass)
    }

    // A single edit to a definite, start-aligned line leaves its prefix
    // unchanged. Zero previous overflow means none of the skipped children
    // contributed to it. Include the suffix only if its positions change.
    private static func refitLine(
        _ node: View, _ index: Int, _ key: LayoutProposal, _ previous: LayoutResult,
        _ style: LayoutRules, pass: inout LayoutPass
    ) -> LineRefit? {
        let child = node.layoutChild(at: index)
        let item = child.layoutRules
        guard style.isFixedItem(item), let old = child.withLayoutState({ $0.result })
        else { return nil }
        let proposal = item.resolve(style.flexOffer(for: item, in: key.inset(style.insets)))
        let childSize = size(child, style: item, key: proposal, pass: &pass)
        let metrics = childSize.metrics
        guard old.firstBaseline == metrics.firstBaseline, old.lastBaseline == metrics.lastBaseline
        else { return nil }
        // Moving a later row can move the parent's last baseline.
        if style.flow == .column, old.frame.size.height != metrics.size.height,
            previous.firstBaseline != nil || previous.lastBaseline != nil,
            index + 1 < node.layoutChildCount
        {
            return nil
        }
        let row = style.flow == .row
        let stable =
            row
            ? old.frame.size.width == metrics.size.width
            : old.frame.size.height == metrics.size.height
        let end = stable ? index + 1 : node.layoutChildCount
        let start = pass.plans.count
        pass.plans.append(
            ChildPlan(
                index: index, key: proposal, descendants: childSize.children, singleProposal: true,
                visibility: item.visibility, position: item.position, overflow: item.overflow,
                x: old.frame.x, y: old.frame.y))
        let edge = row ? old.frame.x + metrics.size.width : old.frame.y + metrics.size.height
        let sizing = node.withLayoutState { state in
            var value = state.sizing!
            if item.dependsOnMainSize(style.flow) {
                value.reuse = .fixedLine
            }
            state.store(value, intent: .assignment)
            return value
        }
        return LineRefit(
            sizing: Prepared(sizing: sizing, children: start..<pass.plans.count), end: end,
            edge: stable ? nil : coordinate(edge), horizontal: row,
            gap: row ? style.horizontalGap : style.verticalGap)
    }

    private static func place(
        _ root: View, _ rootKey: PlacementKey, _ prepared: Prepared, _ style: LayoutRules,
        x: Double, y: Double, startingAt start: Int = 0, refit: LineRefit? = nil,
        pass: inout LayoutPass, changed: inout [LayoutDelivery]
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
        // Keep view references separate from the mutable placement cursors.
        let store = root.layoutAttachment!.store
        var work = PlacementScratch()
        swap(&work, &store.placementScratch)
        defer {
            assert(work.frames.isEmpty && work.nodes.isEmpty)
            if work.bufferBytes <= store.placementLimit { swap(&work, &store.placementScratch) }
        }
        var suffix = refit
        work.nodes.append(root)
        work.frames.append(
            Placement(
                key: rootKey, sizing: prepared.sizing, children: prepared.children ?? 0..<0,
                count: refit?.end ?? root.layoutChildCount,
                x: x, y: y, border: style.border, insets: style.insets, propagation: style.overflow,
                index: start))
        while !work.frames.isEmpty {
            #if LAYOUT_DIAGNOSTICS
            let bytes = work.bufferBytes, assignments = pass.bytes
            LayoutDiagnostics.record {
                $0.assignmentBuffers(assignments)
                $0.placementBuffers(bytes)
            }
            #endif
            let top = work.frames.count - 1
            let index = work.frames[top].index
            if index == work.frames[top].count {
                let parent = work.frames.removeLast()
                let node = work.nodes.removeLast()
                let result = parent.result
                let updated = node.withLayoutState {
                    let changed = $0.publish(result, key: parent.key)
                    if top == 0, let edge = suffix?.edge,
                        let axis = parent.sizing.reuse.independentAxis
                    {
                        $0.sizing?.reuse =
                            axis == .row ? .independentRow(edge) : .independentColumn(edge)
                    }
                    $0.publishedLine = false
                    if parent.sizing.reuse.independentAxis != nil,
                        !parent.hasTrailingOverflow, top > 0 || (start == 0 && refit == nil)
                    {
                        $0.publishedLine = true
                    }
                    return changed
                }
                if updated { changed.append(LayoutDelivery(node)) }
                if top > 0 { work.frames[top - 1].include(result, propagation: parent.propagation) }
                continue
            }
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.placementVisits += 1 }
            #endif
            let child = work.nodes[top].layoutChild(at: index)
            let range = work.frames[top].children
            let flowIndex = range.lowerBound + work.frames[top].flowIndex
            let parentVisibility = work.frames[top].key.visibility
            work.frames[top].index += 1
            var plan: ChildPlan
            var style: LayoutRules?
            if flowIndex < range.upperBound, pass.plans[flowIndex].index == index {
                plan = pass.plans[flowIndex]
                work.frames[top].flowIndex += 1
            } else if top == 0, let line = suffix {
                // The edited child is the only new assignment. Fold the
                // remaining fixed extents into placement in sibling order.
                plan = ChildPlan(index: index, key: zero.key, translate: true)
                if line.horizontal { plan.x = line.origin } else { plan.y = line.origin }
            } else {
                let childStyle = child.layoutRules
                style = childStyle
                plan = ChildPlan(
                    index: index, key: zero.key, visibility: .excluded,
                    position: childStyle.position, overflow: childStyle.overflow)
                if parentVisibility != .excluded, childStyle.visibility != .excluded {
                    let absolute = Absolute(
                        childStyle, block: work.frames[top].block,
                        proposal: work.frames[top].key.proposal)
                    let measured = size(child, style: childStyle, key: absolute.key, pass: &pass)
                    plan.descendants = measured.children
                    (plan.x, plan.y) = absolute.position(measured.metrics.size)
                    plan.key = absolute.key
                    plan.visibility = childStyle.visibility
                }
            }
            // Translated siblings keep their sizes. Reuse a child's committed
            // assignment unless it was evicted or inherited visibility changed.
            if plan.translate {
                if let moved = child.withLayoutState({ $0.translate(plan, parentVisibility) }) {
                    if top == 0 { suffix?.advance(moved.result.frame.size) }
                    if moved.changed { changed.append(LayoutDelivery(child)) }
                    work.frames[top].include(moved.result, propagation: moved.overflow)
                    continue
                }
                let x = plan.x, y = plan.y
                let parent = work.nodes[top]
                plan = previousPlan(
                    parent, index, parent.layoutRules, work.frames[top].key.proposal)
                plan.x = x
                plan.y = y
                if top == 0, let line = suffix {
                    let extent =
                        line.horizontal ? plan.key.width.definite! : plan.key.height.definite!
                    suffix?.edge = coordinate(line.origin + extent)
                }
            }
            var visibility = plan.visibility
            if parentVisibility == .hidden && visibility == .visible { visibility = .hidden }
            var key = PlacementKey(proposal: plan.key, visibility: visibility)
            if plan.position == .static && visibility != .excluded {
                let block = work.frames[top].block
                key.inherited = LayoutFrame(
                    x: coordinate(block.x - plan.x), y: coordinate(block.y - plan.y),
                    size: block.size)
            }
            let placement = child.withLayoutState {
                $0.assignedVisibility = plan.visibility
                $0.assignedOverflow = plan.overflow
                return $0.place(
                    key, ordinal: index, singleProposal: plan.singleProposal, x: plan.x, y: plan.y)
            }
            switch placement {
            case .placed(let result, let updated):
                if updated { changed.append(LayoutDelivery(child)) }
                work.frames[top].include(result, propagation: plan.overflow)
            case .descend(let cached):
                let childStyle = style ?? child.layoutRules
                let measured: Prepared
                if visibility == .excluded {
                    measured = Prepared(sizing: zero)
                } else if let cached, plan.descendants != nil || cached.reuse.isLeaf {
                    measured = Prepared(sizing: cached, children: plan.descendants)
                } else if let cached, case .singleAtOrigin = cached.reuse {
                    let rules = child.layoutChild(at: 0).layoutRules
                    let offer = childStyle.flexOffer(for: rules, in: plan.key)
                    let start = pass.plans.count
                    pass.plans.append(
                        ChildPlan(
                            index: 0, key: rules.resolve(offer), singleProposal: true,
                            visibility: rules.visibility, position: rules.position,
                            overflow: rules.overflow))
                    #if LAYOUT_DIAGNOSTICS
                    LayoutDiagnostics.record { $0.plansBuilt += 1 }
                    #endif
                    measured = Prepared(sizing: cached, children: start..<(start + 1))
                } else {
                    measured = size(child, style: childStyle, key: plan.key, pass: &pass)
                }
                work.nodes.append(child)
                work.frames.append(
                    Placement(
                        key: key, sizing: measured.sizing, children: measured.children ?? 0..<0,
                        count: child.layoutChildCount,
                        x: plan.x, y: plan.y, border: childStyle.border, insets: childStyle.insets,
                        propagation: plan.overflow))
            }
        }
    }
}

private struct PriorLayout {
    let key: PlacementKey?
    let result: LayoutResult?
    let metrics: LayoutMetrics?
    let reuse: Sizing.Reuse?
}

private enum RootAction {
    case clean, moved, solve
    case follow(Int)
}

private enum ChildPlacement {
    case placed(LayoutResult, changed: Bool)
    case descend(Sizing?)
}

extension LayoutState {
    fileprivate mutating func start(_ key: PlacementKey) -> RootAction {
        guard placement == key, let previous = result else { return .solve }
        let atOrigin = previous.frame.x == 0 && previous.frame.y == 0
        if !dirty {
            if atOrigin { return .clean }
            result = previous.at(x: 0, y: 0)
            return .moved
        }
        if atOrigin, let edge = affectedChild { return .follow(edge) }
        return .solve
    }

    fileprivate mutating func restoreSizing(reusePlacement: Bool) {
        finishAssignment()
        if !reusePlacement { placement = nil }
    }

    fileprivate mutating func translate(_ plan: ChildPlan, _ parent: LayoutVisibility)
        -> (result: LayoutResult, changed: Bool, overflow: LayoutOverflow)?
    {
        let visibility = parent == .hidden ? .hidden : assignedVisibility
        guard !dirty, placement?.visibility == visibility, let old = result else { return nil }
        if old.frame.x == plan.x && old.frame.y == plan.y { return (old, false, assignedOverflow) }
        let moved = old.at(x: plan.x, y: plan.y)
        result = moved
        return (moved, true, assignedOverflow)
    }

    // Resolve a translated child or measured leaf in one state access.
    // End the access before descending or invoking any view callback.
    fileprivate mutating func place(
        _ key: PlacementKey, ordinal: Int, singleProposal: Bool, x: Double, y: Double
    ) -> ChildPlacement {
        self.ordinal = ordinal
        self.singleProposal = singleProposal
        if !dirty, placement == key, let previous = result {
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
        if cached.reuse.isLeaf { sizing = cached }
        if case .singleAtOrigin = cached.reuse { sizing = cached }
        let overflow: LayoutInsets
        if case .plainLeaf = cached.reuse {
            overflow = LayoutInsets()
        } else if publishedLine, let axis = cached.reuse.independentAxis {
            // Every child is positioned relative to this line. Its local
            // frame and the cross-axis overflow survive a main-axis resize.
            guard let old = placement, let previous = result, let edge = cached.reuse.trailing,
                old.visibility == key.visibility,
                old.proposal.environmentRevision == key.proposal.environmentRevision,
                old.proposal.direction == key.proposal.direction
            else { return .descend(cached) }
            sizing = cached
            let size = cached.metrics.size
            if axis == .row {
                guard old.proposal.height == key.proposal.height else { return .descend(cached) }
                let right = coordinate(edge - size.width)
                overflow = LayoutInsets(
                    top: previous.overflow.top, right: right,
                    bottom: previous.overflow.bottom, left: previous.overflow.left)
            } else {
                guard old.proposal.width == key.proposal.width else { return .descend(cached) }
                let bottom = coordinate(edge - size.height)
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
        return .placed(box, changed: publish(box, key: key))
    }

    fileprivate mutating func publish(_ result: LayoutResult, key: PlacementKey)
        -> Bool
    {
        placement = key
        finishAssignment()
        guard self.result != result else { return false }
        self.result = result
        return true
    }
}
