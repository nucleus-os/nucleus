#if canImport(Tracy)
internal import Tracy
#endif

// Static ancestors forward the containing padding box, translated to
// their local coordinate system. Positioned ancestors start a new one.
struct PlacementKey: Equatable, Sendable {
    var proposal: LayoutProposal
    var visibility: LayoutVisibility
    var inherited: LayoutFrame?

    func matches(_ other: Self) -> Bool {
        visibility == other.visibility && inherited == other.inherited
            && proposal.hasSameInputs(as: other.proposal)
    }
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
    var count: Int
    let x: Double
    let y: Double
    let border: LayoutInsets
    let insets: LayoutInsets
    let propagation: LayoutOverflow
    var index = 0
    var flowIndex = 0
    var overflow = LayoutInsets()
    var hasTrailingOverflow = false
    var deliveryIndex: Int32 = -1

    // Independent lines have one in-flow plan per ordinal unless the
    // solver proved both omitted ends unchanged. A trailing removal can
    // leave an empty range and still needs to publish the parent.
    mutating func restrictToRepair(_ pass: borrowing LayoutPass) {
        guard children.count < count, sizing.reuse.canRepairMembership else { return }
        // A new inherited hiding policy must reach even clean ends.
        if key.visibility == .hidden, !children.isEmpty,
            pass.plans[children.lowerBound].omittedEnds
        {
            return
        }
        index = children.isEmpty ? 0 : pass.plans[children.lowerBound].index
        count = index + children.count
        // Omitted descendants fit today but their overflow could extend
        // past the last item on a later resize. Require a fresh proof.
        hasTrailingOverflow = true
    }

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
    static func layout(
        _ root: View, proposal: LayoutProposal = .init()
    ) -> LayoutChanges {
        let attachment = root.ensureLayoutAttachment()
        let store = attachment.store
        let cold = !store.hasQueries
        store.hasQueries = true
        let path = store.flushEdits()
        let sameRoot = store.lastRootInput?.0 == attachment.token
        // Only descendants changed under the identical raw root offer.
        // The committed placement already contains its resolved form.
        let resume: RootResume?
        if sameRoot, store.lastRootInput?.1 == proposal {
            resume = root.withLayoutState { state in
                guard let key = state.placement else { return nil }
                let first = state.affectedChild
                guard !state.dirty || first != nil else { return nil }
                return RootResume(key: key, first: first)
            }
            if let resume, resume.first == nil { return LayoutChanges() }
        } else {
            resume = nil
        }
        store.lastRootInput = nil
        defer { store.lastRootInput = (attachment.token, proposal) }
        let style = root.layoutRules
        let rootKey =
            resume?.key
            ?? PlacementKey(proposal: style.resolve(proposal), visibility: style.visibility)
        var changed = LayoutChanges()
        swap(&changed, &store.deliveryScratch)
        let action: RootAction
        if let first = resume?.first {
            action = .follow(first)
        } else {
            action = root.withLayoutState { state in
                if !sameRoot { state.region = .unknown }
                return state.start(rootKey, flow: style.flow)
            }
        }
        switch action {
        case .clean: return changed
        case .moved:
            changed.append(root)
            return changed
        case .solve, .follow: break
        case .repair(let ends, let prior):
            if sameRoot,
                repairLine(
                    root, rootKey, style, prior, membership: ends, changed: &changed)
            {
                return changed
            }
        case .line(let reuse, let prior):
            #if LAYOUT_PHASES
            let started = ContinuousClock.now
            #endif
            // The root owns the final origin. Finish every measurement
            // before committing the line, even when a leaf queries a peer.
            var remaining = 256
            let region =
                prior == .unknown
                ? AssignedLine.region(root, reuse, style.flow, remaining: &remaining) : prior
            let line: Sizing?
            switch region {
            case .unknown: line = nil
            case .leaves:
                if case .equalShares = reuse {
                    line = AssignedLine.assignRegion(root, reuse, style, rootKey.proposal)
                } else {
                    line = AssignedLine.assignLeaves(
                        root, reuse, style, rootKey.proposal, store: store, proven: true)
                }
            case .nested:
                line = AssignedLine.assignRegion(root, reuse, style, rootKey.proposal)
            case .fixed:
                line = root.withLayoutState { $0.sizing!.resized(to: rootKey.proposal) }
            }
            if let line {
                #if LAYOUT_PHASES
                let measured = ContinuousClock.now
                LayoutDiagnostics.current.sizingTime += started.duration(to: measured)
                defer { LayoutDiagnostics.current.placementTime += measured.duration(to: .now) }
                #elseif LAYOUT_DIAGNOSTICS
                LayoutDiagnostics.current.sizingVisits += 1
                LayoutDiagnostics.current.placementVisits += 1
                #endif
                let updated: Bool
                if region != .leaves {
                    #if canImport(Tracy)
                    let commit = Trace.enabled ? Trace.beginZone("nucleus.layout.commit") : nil
                    defer { commit?.end() }
                    #endif
                    updated =
                        publishRegion(
                            root, rootKey, line, style, x: 0, y: 0, changed: &changed,
                            fixed: region == .fixed, root: true
                        ).1
                } else {
                    updated =
                        publishLeaves(
                            root, rootKey, line, style, x: 0, y: 0, changed: &changed, assign: true
                        ).1
                }
                if updated { changed.append(root) }
                return changed
            }
        }
        // Direct lines and membership repairs commit without a plan.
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
        if case .follow(let index) = action {
            resolveBranches(root, index, style, store, path, pass: &pass, changed: &changed)
            return changed
        }
        let sizing =
            style.visibility == .excluded
            ? Prepared(sizing: Sizing(key: .init(), metrics: .init()))
            : size(root, style: style, key: rootKey.proposal, pass: &pass)
        place(root, rootKey, sizing, style, x: 0, y: 0, pass: &pass, changed: &changed)
        return changed
    }

    // A start-aligned independent line reads only the preceding main
    // edge for position. Cross extents affect overflow, and baselines
    // can escape the line. Require an empty old fold and no baselines
    // before omitting any siblings. Use a bounded mask in native order
    // so a reorder never follows the previous membership's dirty links.
    private static func repairLine(
        _ node: View, _ key: PlacementKey, _ style: LayoutRules, _ prior: Sizing,
        membership: LayoutState.Membership?, firstAffected: Int? = nil,
        changed: inout LayoutChanges
    ) -> Bool {
        let count = node.layoutChildCount
        let start = membership?.start ?? 0
        guard node.layoutUsesNativePrefix, count > start, count - start <= UInt64.bitWidth,
            prior.reuse.canRepairMembership, !prior.metrics.hasBaseline,
            style.wrap == .noWrap
        else { return false }
        let store = node.layoutAttachment!.store
        var dirty: UInt64 = 0
        if var i = firstAffected {
            while i >= 0 {
                guard i < count, dirty & (1 << i) == 0 else { return false }
                dirty |= 1 << i
                guard dirty.nonzeroBitCount * 2 <= count else { return false }
                let child = node.childViews[i]
                guard child.layoutChildCount == 0 else { return false }
                let next = child.withLayoutState { state -> Int? in
                    guard state.ordinal == i, state.committedFrame != nil else { return nil }
                    return state.nextAffected
                }
                guard let next else { return false }
                i = next
            }
        } else if membership?.onlyMovesAndRemovals != true {
            guard count - start > 1 else { return false }
            store.visitNativeStates(of: node, in: start..<count) { i, state in
                if state.dirty { dirty |= 1 << (i - start) }
                return true
            }
        }
        // Dense edits already need every offer. Let normal distribution
        // handle those, and all changes involving a new container.
        guard dirty.nonzeroBitCount * 2 <= count - start,
            membership != nil || dirty != 0
        else { return false }
        var fixed = prior.reuse.independentAxis != nil
        var pending = dirty
        while pending != 0 {
            let child = node.childViews[start + pending.trailingZeroBitCount]
            pending &= pending - 1
            let item = child.layoutRules
            guard firstAffected != nil || child.layoutChildCount == 0,
                !item.isGrid, item.insets == LayoutInsets()
            else { return false }
            if !style.isFixedItem(item) || item.dependsOnMainSize(style.flow) {
                guard style.isIndependentItem(item) else { return false }
                fixed = false
            }
            let offer = item.resolve(style.flexOffer(for: item, in: key.proposal))
            let leaf: Sizing
            if let hit = child.withLayoutState({ $0.lookup(offer) }) {
                leaf = hit
            } else {
                #if LAYOUT_DIAGNOSTICS
                LayoutDiagnostics.current.sizingVisits += 1
                #endif
                leaf = Sizing.measureLeaf(child, item, offer)
            }
            child.withLayoutState {
                $0.store(leaf, intent: .assignment)
                $0.assignedVisibility = item.visibility
                $0.assignedOverflow = item.overflow
            }
            guard !leaf.metrics.hasBaseline else { return false }
        }

        // All callbacks are finished. A stable main edge terminates
        // translation, but another dirty operand can restart it later.
        let row = style.flow == .row
        let gap = row ? style.horizontalGap : style.verticalGap
        var frame = Placement(
            key: key, sizing: prior, children: 0..<0, count: count, x: 0, y: 0,
            border: style.border, insets: style.insets, propagation: style.overflow)
        var edge = 0.0
        if start > 0 {
            guard let previous = node.childViews[start - 1].layoutResult?.frame else {
                return false
            }
            edge = row ? previous.x + previous.size.width : previous.y + previous.size.height
        }
        let tail = count - (membership?.tail ?? count)
        var moving = membership != nil
        var cursor = moving ? start : dirty.trailingZeroBitCount
        var visited = 0
        while cursor < count {
            store.visitNativeStates(of: node, in: cursor..<count) { i, state in
                let old = state.committedFrame
                let sameOrdinal = state.ordinal == i
                let origin: Double
                if moving {
                    origin = i == 0 ? 0 : coordinate(edge + gap)
                } else {
                    origin = row ? old!.x : old!.y
                }
                let x = row ? origin : 0
                let y = row ? 0 : origin
                let result: LayoutResult
                let updated: Bool
                if state.dirty {
                    dirty &= ~(1 << (i - start))
                    let leaf = state.sizing!
                    let visibility = key.visibility == .hidden ? .hidden : state.assignedVisibility
                    result = LayoutResult(
                        visibility: visibility,
                        frame: LayoutFrame(x: x, y: y, size: leaf.metrics.size),
                        contentInsets: LayoutInsets(), overflow: LayoutInsets(),
                        firstBaseline: nil, lastBaseline: nil)
                    state.ordinal = Int32(i)
                    state.singleProposal = true
                    updated = state.publish(
                        result, key: PlacementKey(proposal: leaf.key, visibility: visibility))
                } else {
                    let previous = state.result!
                    state.ordinal = Int32(i)
                    result = previous.at(x: x, y: y)
                    updated = previous.frame != result.frame
                    if updated { state.translateFrame(to: result.frame) }
                }
                if updated { changed.appendNative(node, at: i, run: &frame.deliveryIndex) }
                frame.include(result, propagation: state.assignedOverflow)
                visited += 1
                edge = coordinate(
                    origin + (row ? result.frame.size.width : result.frame.size.height))
                cursor = i + 1
                if i >= tail, sameOrdinal, let old,
                    edge == coordinate(row ? old.x + old.size.width : old.y + old.size.height)
                {
                    moving = false
                    cursor = dirty == 0 ? count : start + dirty.trailingZeroBitCount
                    if cursor == count { edge = prior.reuse.trailing ?? edge }
                    return false
                }
                moving = true
                return true
            }
        }
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.record {
            $0.placementVisits += visited + 1
            $0.skippedMembers += count - visited
            if membership != nil { $0.membershipRepairs += 1 } else { $0.refitItems += visited }
        }
        #endif
        let updated = node.withLayoutState { state in
            state.keepContribution()
            if !fixed { state.sizing?.reuse = .measuredLine }
            return state.finish(frame, edge: fixed ? edge : nil, full: false)
        }
        if updated { changed.append(node) }
        return true
    }

    // Descend only through unedited items whose committed assignment
    // supplied every input to the parent. Direct edits (including margins,
    // factors and track spans), multiple offers and membership changes
    // require the parent's ordinary distribution. Check every edge at a
    // fork before starting work below it.
    private static func expand(
        _ index: Int, in branches: inout UniqueArray<LayoutBranch>
    ) -> Bool {
        let node = branches[index].node
        let start = branches.count
        var ordinal = branches[index].first
        var ordered = true
        var previous = -1
        while ordinal >= 0 {
            let child = node.layoutChild(at: ordinal)
            let (single, first, next) = child.withLayoutState {
                ($0.singleProposal, $0.affectedChild, $0.nextAffected)
            }
            guard single, let first else {
                branches.removeLast(branches.count - start)
                branches[index].redistribute = true
                return ordinal == branches[index].first && single && next < 0
            }
            if ordinal < previous { ordered = false }
            #if LAYOUT_PHASES
            let growth = branches.count == branches.capacity ? ContinuousClock.now : nil
            #endif
            branches.append(
                LayoutBranch(node: child, parent: index, ordinal: ordinal, first: first))
            #if LAYOUT_PHASES
            LayoutDiagnostics.growth(
                growth, live: branches.count - 1, stride: MemoryLayout<LayoutBranch>.stride)
            #endif
            previous = ordinal
            ordinal = next
        }
        let range = start..<branches.count
        if !ordered {
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.reorderedBranches += range.count }
            #endif
            // The queue reflects edit order. Visit and publish in native
            // order without scanning the untouched siblings.
            var siblings = range.map { branches[$0] }
            siblings.sort { $0.ordinal < $1.ordinal }
            for i in range { branches[i] = siblings[i - start] }
        }
        branches[index].children = range
        return false
    }

    // A single path needs only ancestor identities when the edited
    // line keeps its contribution. Stop before any fork or ambiguous
    // offer. The iterative walker handles those and arbitrary depth.
    private static func refitPath(
        _ root: View, _ first: Int, _ rootStyle: LayoutRules,
        _ path: borrowing RefitPath,
        pass: inout LayoutPass, changed: inout LayoutChanges, attempted: inout Bool
    ) -> Bool {
        #if LAYOUT_PHASES
        let started = ContinuousClock.now
        #endif
        var ancestors: InlineArray<8, View?> = .init(repeating: nil)
        #if LAYOUT_DIAGNOSTICS
        let bytes = MemoryLayout.size(ofValue: ancestors)
        LayoutDiagnostics.record { $0.branchBuffer(bytes) }
        defer { LayoutDiagnostics.record { $0.branchBuffer(0) } }
        #endif
        var depth = 0
        var node = root
        var index = first
        let verified = path.root == root.layoutAttachment!.token
        while true {
            if verified, depth + 1 == path.count { break }
            let child = node.layoutChild(at: index)
            if verified {
                index = Int(path.ordinals[path.count - depth - 2])
            } else {
                let (single, next, nested) = child.withLayoutState {
                    ($0.singleProposal, $0.nextAffected, $0.affectedChild)
                }
                guard single, next < 0 else { return false }
                guard let nested else { break }
                index = nested
            }
            guard depth < ancestors.count else { return false }
            ancestors[depth] = node
            depth += 1
            node = child
        }
        let (key, previous, reuse) = node.withLayoutState {
            ($0.placement!, $0.result!, $0.sizing!.reuse)
        }
        guard reuse.allowsRefit, previous.overflow == LayoutInsets() else { return false }
        #if LAYOUT_PHASES
        LayoutDiagnostics.current.descentTime += started.duration(to: .now)
        #endif
        attempted = true
        let style = depth == 0 ? rootStyle : node.layoutRules
        guard
            let line = refitLine(
                node, index, key.proposal, previous, style, reuse, pass: &pass)
        else { return false }
        place(
            node, key, Prepared(sizing: line.sizing), style,
            x: previous.frame.x, y: previous.frame.y, startingAt: index,
            refit: line.refit, direct: line.plan, pass: &pass, changed: &changed)
        var escaped =
            depth > 0 && style.overflow == .visible
            && node.withLayoutState { $0.result?.overflow != previous.overflow }
        while depth > 0 {
            depth -= 1
            let parent = ancestors[depth]!
            if escaped {
                escaped = refreshOverflow(parent, changed: &changed)
            } else {
                parent.withLayoutState { $0.finishAssignment() }
            }
        }
        return true
    }

    // A single-offer leaf contributes only size and baselines. Its
    // overflow is empty. Collect dirty ordinals before any callbacks,
    // then probe in native order. Larger sets use ordinary distribution.
    private static func contributionsHold(_ node: View, first: Int) -> Bool {
        var indices: UInt64 = 0
        var i = first
        while i >= 0 {
            guard i < UInt64.bitWidth else { return false }
            let child = node.layoutChild(at: i)
            guard
                let next = child.withLayoutState({ state -> Int? in
                    guard state.changes == .intrinsic, state.singleProposal,
                        state.placement != nil, state.result != nil
                    else { return nil }
                    return state.nextAffected
                })
            else { return false }
            indices |= 1 << i
            i = next
        }
        var remaining = indices
        while remaining != 0 {
            let child = node.layoutChild(at: remaining.trailingZeroBitCount)
            remaining &= remaining - 1
            let (offer, previous, hit) = child.withLayoutState {
                let key = $0.placement!.proposal
                return (key, $0.result!, $0.lookup(key))
            }
            let sizing: Sizing
            if let hit {
                sizing = hit
            } else {
                #if LAYOUT_DIAGNOSTICS
                LayoutDiagnostics.current.sizingVisits += 1
                #endif
                sizing = Sizing.measureLeaf(child, child.layoutRules, offer)
            }
            child.withLayoutState { $0.store(sizing, intent: .assignment) }
            guard sizing.metrics.size == previous.frame.size,
                sizing.metrics.firstBaseline == previous.firstBaseline,
                sizing.metrics.lastBaseline == previous.lastBaseline
            else { return false }
        }
        // Leave the dirty list intact on a miss. The fallback can still
        // use every exact measurement made above.
        while indices != 0 {
            node.layoutChild(at: indices.trailingZeroBitCount).withLayoutState {
                $0.finishAssignment()
            }
            indices &= indices - 1
        }
        return true
    }

    private static func resolveBranches(
        _ root: View, _ first: Int, _ rootStyle: LayoutRules, _ store: LayoutStore,
        _ path: borrowing RefitPath,
        pass: inout LayoutPass, changed: inout LayoutChanges
    ) {
        // A rejected refit may already have measured the edited child.
        // Resume ordinary distribution without probing that line twice.
        var attempted = false
        if refitPath(
            root, first, rootStyle, path, pass: &pass, changed: &changed, attempted: &attempted)
        {
            return
        }
        #if LAYOUT_PHASES
        // Only the uninterrupted prefix before the first redistribution.
        // Later siblings may have already sized or published a subtree.
        var descent: ContinuousClock.Instant? = .now
        #endif
        var branches = UniqueArray<LayoutBranch>()
        swap(&branches, &store.pendingPath)
        defer {
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.branchBuffer(0) }
            #endif
            branches.removeAll()
            if branches.capacity <= store.pathLimit { swap(&branches, &store.pendingPath) }
        }
        #if LAYOUT_PHASES
        let growth = branches.capacity == 0 ? ContinuousClock.now : nil
        #endif
        branches.append(LayoutBranch(node: root, parent: -1, ordinal: -1, first: first))
        #if LAYOUT_PHASES
        LayoutDiagnostics.growth(growth, live: 0, stride: MemoryLayout<LayoutBranch>.stride)
        #endif
        // Prepare bottom up. No frames are published until all siblings
        // have contributed and the highest changed offers are known.
        var index = 0
        var entering = true
        var forked = false
        while true {
            let isolated = entering && expand(index, in: &branches)
            #if LAYOUT_DIAGNOSTICS
            let bytes = branches.capacity * MemoryLayout<LayoutBranch>.stride
            LayoutDiagnostics.record { $0.branchBuffer(bytes) }
            #endif
            if entering, let first = branches[index].children.first {
                if branches[index].children.count > 1 { forked = true }
                index = first
                continue
            }
            let parent = branches[index].parent
            let node = branches[index].node
            if branches[index].redistribute {
                #if LAYOUT_PHASES
                if let started = descent {
                    let duration = started.duration(to: .now)
                    LayoutDiagnostics.current.descentTime += duration
                    descent = nil
                }
                #endif
                let style = index == 0 ? rootStyle : node.layoutRules
                let (key, previous, prior) = node.withLayoutState {
                    ($0.placement!, $0.result!, $0.sizing!)
                }
                let measured: Prepared
                let child = branches[index].first
                if parent < 0, !isolated, branches[index].children.isEmpty,
                    prior.reuse.canRepairMembership, style.wrap == .noWrap,
                    previous.overflow == LayoutInsets(),
                    repairLine(
                        node, key, style, prior, membership: nil, firstAffected: child,
                        changed: &changed)
                {
                    return
                }
                if case .none = prior.reuse, branches[index].children.isEmpty,
                    contributionsHold(node, first: child)
                {
                    node.withLayoutState { $0.keepContribution() }
                    branches[index].redistribute = false
                    if parent < 0 {
                        node.withLayoutState { $0.finishAssignment() }
                        return
                    }
                    entering = index + 1 < branches[parent].children.upperBound
                    index = entering ? index + 1 : parent
                    continue
                }
                if isolated, !attempted, prior.reuse.allowsRefit,
                    previous.overflow == LayoutInsets(),
                    let line = refitLine(
                        node, child, key.proposal, previous, style, prior.reuse, pass: &pass)
                {
                    let start = pass.plans.count
                    #if LAYOUT_PHASES
                    let growth = start == pass.plans.capacity ? ContinuousClock.now : nil
                    #endif
                    pass.plans.append(line.plan)
                    #if LAYOUT_PHASES
                    LayoutDiagnostics.growth(
                        growth, live: start, stride: MemoryLayout<ChildPlan>.stride)
                    #endif
                    measured = Prepared(sizing: line.sizing, children: start..<pass.plans.count)
                    branches[index].refit = line.refit
                } else if isolated, case .wrapping(let metrics) = prior.reuse,
                    let reflow = rewrap(
                        node, child, prior, metrics, style,
                        canSkip: previous.overflow == LayoutInsets(), pass: &pass)
                {
                    measured = reflow
                    node.withLayoutState { $0.store(reflow.sizing, intent: .assignment) }
                } else {
                    measured = size(node, style: style, key: key.proposal, pass: &pass)
                }
                if !branches[index].children.isEmpty, let plans = measured.children {
                    reusePlans(plans, from: branches[index].children, in: branches, pass: &pass)
                }
                // With no outstanding sibling the highest assignment is
                // known as soon as the contribution holds. Apply it while
                // the prior inputs and resolved rules are still in hand.
                if parent < 0 || (!forked && measured.metrics == prior.metrics) {
                    let escaped = assign(
                        branches[index], key, previous, measured, style,
                        pass: &pass, changed: &changed)
                    if parent < 0 { return }
                    branches[parent].overflowChanged = escaped
                    index = parent
                    entering = false
                    break
                }
                branches[index].plans = measured.children
                if measured.metrics != prior.metrics {
                    branches[parent].redistribute = true
                }
            } else {
                node.withLayoutState { $0.keepContribution() }
            }
            if parent < 0 {
                entering = true
                break
            }
            entering = index + 1 < branches[parent].children.upperBound
            index = entering ? index + 1 : parent
        }

        // Walk only the highest assignments. A changed offer subsumes the
        // whole lower walk. Normal placement checks the final key, including
        // direction, environment and the inherited containing block.
        while true {
            if entering, !branches[index].redistribute, let first = branches[index].children.first {
                index = first
                continue
            }
            let node = branches[index].node
            let parent = branches[index].parent
            let escaped: Bool
            if branches[index].redistribute {
                let (key, previous, sizing) = node.withLayoutState {
                    ($0.placement!, $0.result!, $0.sizing!)
                }
                let style = index == 0 ? rootStyle : node.layoutRules
                let prepared = Prepared(sizing: sizing, children: branches[index].plans)
                escaped = assign(
                    branches[index], key, previous, prepared, style, pass: &pass, changed: &changed)
            } else if branches[index].overflowChanged {
                escaped = refreshOverflow(node, changed: &changed)
            } else {
                node.withLayoutState { $0.finishAssignment() }
                escaped = false
            }
            if parent < 0 { break }
            if escaped { branches[parent].overflowChanged = true }
            entering = index + 1 < branches[parent].children.upperBound
            index = entering ? index + 1 : parent
        }
    }

    // A sibling can force a shared parent to redistribute. A complete
    // child plan is still valid at its old offer. Partial line refits
    // need a fresh walk, as do assignments that changed the offer.
    private static func reusePlans(
        _ range: Range<Int>, from children: Range<Int>,
        in branches: borrowing UniqueArray<LayoutBranch>, pass: inout LayoutPass
    ) {
        for i in children {
            guard let plans = branches[i].plans, branches[i].refit == nil else { continue }
            let ordinal = branches[i].ordinal
            let target = range.lowerBound + ordinal
            // Out-of-flow children leave gaps. Rebuild on an ambiguous index.
            guard target < range.upperBound, pass.plans[target].index == ordinal,
                pass.plans[target].descendants == nil, !pass.plans[target].translate
            else { continue }
            let offer = pass.plans[target].key
            if branches[i].node.withLayoutState({ $0.placement?.proposal == offer }) {
                pass.plans[target].descendants = plans
            }
        }
    }

    private static func assign(
        _ branch: borrowing LayoutBranch, _ key: PlacementKey, _ previous: LayoutResult,
        _ prepared: Prepared, _ style: LayoutRules, pass: inout LayoutPass,
        changed: inout LayoutChanges
    ) -> Bool {
        let node = branch.node
        place(
            node, key, prepared, style, x: previous.frame.x, y: previous.frame.y,
            startingAt: branch.refit == nil ? 0 : branch.first, refit: branch.refit,
            pass: &pass, changed: &changed)
        return branch.parent >= 0 && style.overflow == .visible
            && node.withLayoutState { $0.result?.overflow != previous.overflow }
    }

    // The child frames, baselines and parent size held, but visible
    // overflow may have grown or receded. Fold the committed children
    // once, without remeasuring them or redistributing the line.
    private static func refreshOverflow(
        _ node: View, changed: inout LayoutChanges
    ) -> Bool {
        let (key, previous, sizing, propagation) = node.withLayoutState {
            ($0.placement!, $0.result!, $0.sizing!, $0.assignedOverflow)
        }
        var frame = Placement(
            key: key, sizing: sizing, children: 0..<0, count: node.layoutChildCount,
            x: previous.frame.x, y: previous.frame.y, border: LayoutInsets(),
            insets: previous.contentInsets, propagation: propagation)
        for i in 0..<frame.count {
            let child = node.layoutChild(at: i)
            child.withLayoutState { frame.include($0.result!, propagation: $0.assignedOverflow) }
        }
        if node.withLayoutState({ $0.publish(frame.result, key: key) }) {
            changed.append(node)
            return propagation == .visible
        }
        return false
    }

    private static func rewrap(
        _ node: View, _ index: Int, _ prior: Sizing, _ wrap: WrapLayout,
        _ style: LayoutRules, canSkip: Bool, pass: inout LayoutPass
    ) -> Prepared? {
        let child = node.layoutChild(at: index)
        let item = child.layoutRules
        guard style.isIndependentItem(item) else { return nil }
        let proposal = item.resolve(style.flexOffer(for: item, in: prior.key.inset(style.insets)))
        let childSize = size(child, style: item, key: proposal, pass: &pass)
        var edit = ChildPlan(
            index: index, key: proposal, descendants: childSize.children, singleProposal: true,
            visibility: item.visibility, position: item.position, overflow: item.overflow)
        if canSkip, wrap.metrics[index] == childSize.metrics, let old = child.layoutResult {
            edit.x = old.frame.x
            edit.y = old.frame.y
            let start = pass.plans.count
            pass.plans.append(edit)
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record {
                $0.plansBuilt += 1
                $0.skippedMembers += wrap.metrics.count - 1
                $0.reusedBreaks += wrap.lines.count
            }
            #endif
            return Prepared(sizing: prior, children: start..<pass.plans.count)
        }
        var updated = wrap.metrics
        updated[index] = childSize.metrics
        return reflow(
            style, prior.key, wrap, metrics: updated,
            prefix: index, tail: updated.count - index - 1,
            partial: canSkip && !prior.metrics.hasBaseline && !childSize.metrics.hasBaseline,
            edit: edit, pass: &pass)
    }

    private struct RefitResult {
        let sizing: Sizing
        let plan: ChildPlan
        let refit: LineRefit
    }

    // A definite cross axis resolves start and stretch locally. Preserve
    // the prefix only when no grow or shrink couples it to this edit.
    // Zero prior overflow lets us omit the skipped children from the fold.
    private static func refitLine(
        _ node: View, _ index: Int, _ key: LayoutProposal, _ previous: LayoutResult,
        _ style: LayoutRules, _ reuse: Sizing.Reuse, pass: inout LayoutPass
    ) -> RefitResult? {
        #if LAYOUT_PHASES
        let started = ContinuousClock.now
        let prior = LayoutDiagnostics.current.sizingTime
        defer {
            let duration = started.duration(to: .now)
            LayoutDiagnostics.record { $0.refitTime += duration - ($0.sizingTime - prior) }
        }
        #endif
        if case .flexibleLine(let rules) = reuse, rules[index].grow > 0 { return nil }
        let child = node.layoutChild(at: index)
        let item = child.layoutRules
        var replacement: Sizing.Reuse?
        let proposal: LayoutProposal
        switch reuse {
        case .flexibleLine(var rules), .percentageLine(var rules):
            guard item.visibility != .excluded, item.shrink > 0, item.basis == .auto else {
                return nil
            }
            let row = style.flow == .row
            let main = (row ? key.width : key.height).definite!
            var offer = style.flexOffer(for: item, in: key)
            guard let rule = FlexRule(item, parent: style, key: item.resolve(offer)),
                FlexRule.permitsRefit(
                    rules, replacing: index, with: rule, main: main,
                    gap: row ? style.horizontalGap : style.verticalGap)
            else { return nil }
            let axis = LayoutAxis(definite: rule.naturalSize(main), percentageBase: main)
            if row { offer.width = axis } else { offer.height = axis }
            proposal = item.resolve(offer)
            rules[index] = rule
            replacement = FlexRule.compile(rules)
        default:
            guard style.isFixedItem(item) else { return nil }
            proposal = item.resolve(style.flexOffer(for: item, in: key.inset(style.insets)))
            if item.dependsOnMainSize(style.flow) { replacement = .fixedLine }
        }
        let leafItem = !item.isGrid && child.layoutChildCount == 0
        var hit: Sizing?
        guard
            let old = child.withLayoutState({ state in
                if leafItem { hit = state.lookup(proposal) }
                return state.result
            })
        else { return nil }
        let childSize: Prepared
        if leafItem {
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.current.sizingVisits += 1
            #endif
            if let cached = hit {
                childSize = Prepared(sizing: cached)
            } else {
                let leaf = Sizing.measureLeaf(child, item, proposal)
                child.withLayoutState { $0.store(leaf, intent: .assignment) }
                childSize = Prepared(sizing: leaf)
            }
        } else {
            childSize = size(child, style: item, key: proposal, pass: &pass)
        }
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
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.record { $0.refitItems += end - index }
        #endif
        let plan = ChildPlan(
            index: index, key: proposal, descendants: childSize.children, singleProposal: true,
            visibility: item.visibility, position: item.position, overflow: item.overflow,
            x: old.frame.x, y: old.frame.y)
        let edge = row ? old.frame.x + metrics.size.width : old.frame.y + metrics.size.height
        let sizing = node.withLayoutState { state in
            // Only the child's assignment changed. Preserve the parent's
            // metrics and replace its distribution rules only if needed.
            state.keepContribution()
            if let replacement { state.sizing?.reuse = replacement }
            return state.sizing!
        }
        return RefitResult(
            sizing: sizing, plan: plan,
            refit: LineRefit(
                end: end, edge: stable ? nil : coordinate(edge), horizontal: row,
                gap: row ? style.horizontalGap : style.verticalGap)
        )
    }

    // Fixed suffixes synthesize origins. Wrap and membership repairs
    // already have them in the plan. End the page borrow at the first
    // other child or failed translation, before restoring any offer.
    private static func translateRun(
        _ parent: View, _ store: LayoutStore, _ frame: inout Placement,
        _ line: inout LineRefit?, pass: borrowing LayoutPass, changed: inout LayoutChanges
    ) {
        store.visitNativeStates(of: parent, in: frame.index..<frame.count) { index, state in
            let x: Double
            let y: Double
            if let line {
                x = line.horizontal ? line.origin : 0
                y = line.horizontal ? 0 : line.origin
            } else {
                let i = frame.children.lowerBound + frame.flowIndex
                guard i < frame.children.upperBound, pass.plans[i].index == index,
                    pass.plans[i].translate
                else { return false }
                x = pass.plans[i].x
                y = pass.plans[i].y
            }
            guard
                let moved = state.translate(index, x: x, y: y, parent: frame.key.visibility)
            else { return false }
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.current.placementVisits += 1
            #endif
            if line == nil {
                frame.flowIndex += 1
            } else {
                line?.advance(moved.result.frame.size)
            }
            if moved.changed {
                changed.appendNative(parent, at: index, run: &frame.deliveryIndex)
            }
            frame.include(moved.result, propagation: moved.overflow)
            frame.index += 1
            return true
        }
    }

    // Pass the running fold explicitly. Capturing it in a local function
    // boxes the placement frame once per line in release builds.
    @discardableResult
    private static func commitMember(
        _ node: View, _ index: Int, _ proposal: LayoutProposal?, _ x: Double, _ y: Double,
        frame: inout Placement, changed: inout LayoutChanges
    ) -> LayoutSize {
        let child = node.childViews[index]
        var overflow = LayoutOverflow.visible
        var offer = frame.key
        let placement = child.withLayoutState { state -> ChildPlacement in
            if let proposal {
                state.store(state.sizing!.resized(to: proposal), intent: .assignment)
            }
            let entry = state.sizing!
            overflow = state.assignedOverflow
            let visible = frame.key.visibility == .hidden ? .hidden : state.assignedVisibility
            offer = PlacementKey(proposal: entry.key, visibility: visible)
            if case .plainLeaf = entry.reuse {
                return state.placeAssignedLeaf(
                    entry.metrics, offer, ordinal: index, singleProposal: true, x: x, y: y)
            }
            if entry.reuse.independentAxis != nil || entry.reuse.isLeaf
                || state.placement?.matches(offer) == true
            {
                return state.place(offer, ordinal: index, singleProposal: true, x: x, y: y)
            }
            return .descend(entry)
        }
        let result: LayoutResult
        let updated: Bool
        switch placement {
        case .placed(let box, let moved): (result, updated) = (box, moved)
        case .descend(let entry):
            (result, updated) = publishRegion(
                child, offer, entry!, child.layoutRules, x: x, y: y, changed: &changed,
                fixed: proposal != nil)
        }
        if updated { changed.appendNative(node, at: index, run: &frame.deliveryIndex) }
        frame.include(result, propagation: overflow)
        return result.frame.size
    }

    // Measured lines already hold their final assignments in the slots. Fold
    // overflow and deliver in the same postorder as iterative placement.
    private static func publishRegion(
        _ node: View, _ key: PlacementKey, _ sizing: Sizing, _ style: LayoutRules,
        x: Double, y: Double, changed: inout LayoutChanges, fixed: Bool, root: Bool = false
    ) -> (LayoutResult, Bool) {
        let count = node.layoutChildCount
        let row = style.flow == .row
        let gap = row ? style.horizontalGap : style.verticalGap
        var cursor = 0.0
        var frame = Placement(
            key: key, sizing: sizing, children: 0..<0, count: count, x: x, y: y,
            border: style.border, insets: style.insets, propagation: style.overflow)
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.current.placementVisits += count
        #endif
        if fixed {
            // Horizontal lines ending in independent subtrees have no
            // measurement callbacks or changing baseline offsets.
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.current.regionLines += 1
            #endif
            AssignedLine.distributeRegion(sizing.reuse, count, style, key.proposal) {
                commitMember(node, $0, $1, $2, $3, frame: &frame, changed: &changed)
            }
        } else {
            for index in 0..<count {
                let size = commitMember(
                    node, index, nil, row ? cursor : 0, row ? 0 : cursor,
                    frame: &frame, changed: &changed)
                cursor = coordinate(cursor + (row ? size.width : size.height) + gap)
            }
        }
        let result = frame.result
        let updated = node.withLayoutState {
            if root {
                $0.store(sizing, intent: .assignment)
                $0.region = fixed ? .fixed : .nested
            }
            return $0.publish(result, key: key)
        }
        return (result, updated)
    }

    // All measurements completed in source order. Walk the same native
    // slots once, using only the running origin and parent overflow fold.
    private static func publishLeaves(
        _ node: View, _ key: PlacementKey, _ sizing: Sizing, _ style: LayoutRules,
        x: Double, y: Double, changed: inout LayoutChanges, assign: Bool = false
    ) -> (LayoutResult, Bool) {
        #if canImport(Tracy)
        let commit = assign && Trace.enabled ? Trace.beginZone("nucleus.layout.commit") : nil
        defer { commit?.end() }
        #endif
        let count = node.layoutChildCount
        let row = style.flow == .row
        let gap = row ? style.horizontalGap : style.verticalGap
        var cursor = 0.0
        var frame = Placement(
            key: key, sizing: sizing, children: 0..<0, count: count, x: x, y: y,
            border: style.border, insets: style.insets, propagation: style.overflow)
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.current.placementVisits += count
        #endif
        node.layoutAttachment!.store.visitNativeStates(of: node, in: 0..<count) { i, state in
            let leaf = state.sizing!
            let visibility = key.visibility == .hidden ? .hidden : state.assignedVisibility
            let offer = PlacementKey(proposal: leaf.key, visibility: visibility)
            let size = leaf.metrics.size
            let result = LayoutResult(
                visibility: visibility,
                frame: LayoutFrame(x: row ? cursor : 0, y: row ? 0 : cursor, size: size),
                contentInsets: LayoutInsets(), overflow: LayoutInsets(),
                firstBaseline: leaf.metrics.firstBaseline, lastBaseline: leaf.metrics.lastBaseline)
            if state.publish(result, key: offer) {
                changed.appendNative(node, at: i, run: &frame.deliveryIndex)
            }
            frame.include(result, propagation: state.assignedOverflow)
            cursor = coordinate(cursor + (row ? size.width : size.height) + gap)
            return true
        }
        let result = frame.result
        let updated = node.withLayoutState {
            if assign { $0.store(sizing, intent: .assignment) }
            $0.region = .leaves
            return $0.publish(result, key: key)
        }
        return (result, updated)
    }

    private static func place(
        _ root: View, _ rootKey: PlacementKey, _ prepared: Prepared, _ style: LayoutRules,
        x: Double, y: Double, startingAt start: Int = 0, refit: LineRefit? = nil,
        direct: ChildPlan? = nil, pass: inout LayoutPass, changed: inout LayoutChanges
    ) {
        #if canImport(Tracy)
        let commit = Trace.enabled ? Trace.beginZone("nucleus.layout.commit") : nil
        defer { commit?.end() }
        #endif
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
        if prepared.assignedLeaves {
            let (_, updated) = publishLeaves(
                root, rootKey, prepared.sizing, style, x: x, y: y, changed: &changed)
            if updated {
                changed.append(root)
            }
            return
        }
        let store = root.layoutAttachment!.store
        var suffix = refit?.edge == nil ? nil : refit
        var initial = Placement(
            key: rootKey, sizing: prepared.sizing, children: prepared.children ?? 0..<0,
            count: refit?.end ?? root.layoutChildCount,
            x: x, y: y, border: style.border, insets: style.insets, propagation: style.overflow,
            index: start)
        // A refit has one new assignment. Publish a plain leaf and its
        // translated suffix locally. Resume at the first unproven child.
        if let direct, root.layoutUsesNativePrefix,
            initial.count - start <= AssignedLine.directLimit
        {
            let child = root.childViews[start]
            let visibility = rootKey.visibility == .hidden ? .hidden : direct.visibility
            let key = PlacementKey(proposal: direct.key, visibility: visibility)
            let placement = child.withLayoutState { state -> ChildPlacement in
                state.assignedVisibility = direct.visibility
                state.assignedOverflow = direct.overflow
                return state.place(
                    key, ordinal: start, singleProposal: true, x: direct.x, y: direct.y)
            }
            if case .placed(let result, let updated) = placement {
                #if LAYOUT_DIAGNOSTICS
                LayoutDiagnostics.current.placementVisits += 1
                #endif
                if updated { changed.appendNative(root, at: start, run: &initial.deliveryIndex) }
                initial.include(result, propagation: direct.overflow)
                initial.index += 1
                if initial.index < initial.count {
                    translateRun(root, store, &initial, &suffix, pass: pass, changed: &changed)
                }
                if initial.index == initial.count {
                    let updated = root.withLayoutState {
                        $0.finish(initial, edge: suffix?.edge, full: false)
                    }
                    if updated {
                        changed.append(root)
                    }
                    return
                }
            }
        }
        if refit == nil, prepared.children != nil { initial.restrictToRepair(pass) }
        placeTree(
            root, store, initial, start: start, full: start == 0 && refit == nil,
            suffix: &suffix, direct: direct, pass: &pass, changed: &changed)
    }

    // Keep the traversal's stack frame off the direct paths. The first
    // cursor can already include translations and a partial overflow fold.
    private static func placeTree(
        _ root: View, _ store: LayoutStore, _ initial: consuming Placement,
        start: Int, full: Bool, suffix: inout LineRefit?, direct: ChildPlan?,
        pass: inout LayoutPass, changed: inout LayoutChanges
    ) {
        let zero = Sizing(key: LayoutProposal(), metrics: LayoutMetrics())
        var work = PlacementScratch()
        swap(&work, &store.placementScratch)
        defer {
            assert(work.frames.isEmpty && work.nodes.isEmpty)
            if work.bufferBytes <= store.placementLimit { swap(&work, &store.placementScratch) }
        }
        work.nodes.append(root)
        work.frames.append(initial)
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
                    $0.finish(
                        parent, edge: top == 0 ? suffix?.edge : nil,
                        full: top > 0 || full)
                }
                if updated {
                    if top > 0 {
                        changed.appendChild(node, in: &work)
                    } else {
                        changed.append(node)
                    }
                }
                if top > 0 { work.frames[top - 1].include(result, propagation: parent.propagation) }
                continue
            }
            let range = work.frames[top].children
            let flowIndex = range.lowerBound + work.frames[top].flowIndex
            if top == 0, root.layoutUsesNativePrefix,
                (index > start && suffix != nil)
                    || (flowIndex < range.upperBound && pass.plans[flowIndex].translate)
            {
                translateRun(root, store, &work.frames[0], &suffix, pass: pass, changed: &changed)
                if work.frames[0].index != index { continue }
            }
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.placementVisits += 1 }
            #endif
            let child = work.nodes[top].layoutChild(at: index)
            let parentVisibility = work.frames[top].key.visibility
            work.frames[top].index += 1
            var plan: ChildPlan
            var style: LayoutRules?
            if top == 0, index == start, let direct {
                plan = direct
            } else if flowIndex < range.upperBound, pass.plans[flowIndex].index == index {
                plan = pass.plans[flowIndex]
                work.frames[top].flowIndex += 1
            } else if parentVisibility == .hidden, !range.isEmpty,
                pass.plans[range.lowerBound].omittedEnds
            {
                let parent = work.nodes[top]
                plan = previousPlan(
                    parent, index, parent.layoutRules, work.frames[top].key.proposal)
                let old = child.layoutResult!.frame
                plan.x = old.x
                plan.y = old.y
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
                if let moved = child.withLayoutState({
                    $0.translate(plan.index, x: plan.x, y: plan.y, parent: parentVisibility)
                }) {
                    if top == 0 { suffix?.advance(moved.result.frame.size) }
                    if moved.changed { changed.appendChild(child, in: &work) }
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
                if plan.measurement == .fixedLeaf {
                    let metrics = LayoutMetrics(size: plan.key.constrain(LayoutSize()))
                    $0.store(
                        Sizing(key: plan.key, metrics: metrics, reuse: .plainLeaf),
                        intent: .assignment)
                    return $0.placeAssignedLeaf(
                        metrics, key, ordinal: index, singleProposal: plan.singleProposal,
                        x: plan.x, y: plan.y)
                }
                return $0.place(
                    key, ordinal: index, singleProposal: plan.singleProposal, x: plan.x, y: plan.y)
            }
            switch placement {
            case .placed(let result, let updated):
                if updated { changed.appendChild(child, in: &work) }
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
                if measured.assignedLeaves {
                    let (result, updated) = publishLeaves(
                        child, key, measured.sizing, childStyle, x: plan.x, y: plan.y,
                        changed: &changed)
                    if updated { changed.appendChild(child, in: &work) }
                    work.frames[top].include(result, propagation: plan.overflow)
                    continue
                }
                work.nodes.append(child)
                work.frames.append(
                    Placement(
                        key: key, sizing: measured.sizing, children: measured.children ?? 0..<0,
                        count: child.layoutChildCount,
                        x: plan.x, y: plan.y, border: childStyle.border, insets: childStyle.insets,
                        propagation: plan.overflow))
                if measured.children != nil {
                    work.frames[work.frames.count - 1].restrictToRepair(pass)
                }
            }
        }
    }
}

private struct RootResume {
    let key: PlacementKey
    let first: Int?
}

private enum RootAction {
    case clean, moved, solve
    case repair(LayoutState.Membership, Sizing)
    case follow(Int)
    case line(Sizing.Reuse, LayoutState.Region)
}

private enum ChildPlacement {
    case placed(LayoutResult, changed: Bool)
    case descend(Sizing?)
}

extension LayoutState {
    fileprivate mutating func finish(
        _ frame: borrowing Placement, edge: Double?, full: Bool
    ) -> Bool {
        let updated = publish(frame.result, key: frame.key)
        if let edge, let axis = frame.sizing.reuse.independentAxis {
            sizing?.reuse = axis == .row ? .independentRow(edge) : .independentColumn(edge)
        }
        if case .stretchBreaks = frame.sizing.reuse {
            publishedLine = !frame.hasTrailingOverflow
        } else {
            publishedLine =
                frame.sizing.reuse.independentAxis != nil && !frame.hasTrailingOverflow && full
        }
        return updated
    }

    fileprivate mutating func start(_ key: PlacementKey, flow: LayoutFlow) -> RootAction {
        if !dirty, let sizing, placement?.visibility == key.visibility,
            placement?.matches(key) == false, canResize(to: key.proposal, along: flow)
        {
            switch sizing.reuse {
            case .percentageLine, .balancedLine, .flexibleLine, .equalShares:
                return .line(sizing.reuse, region)
            default: break
            }
        }
        if publishedLine, case .stretchBreaks(let range) = sizing?.reuse,
            let width = key.proposal.width.definite, range.lower <= width, width < range.upper,
            canResize(to: key.proposal, along: .row), placement?.visibility == key.visibility,
            let old = result, old.overflow.right == 0, let prior = sizing
        {
            let size = key.proposal.constrain(LayoutSize())
            let metrics = LayoutMetrics(
                size: size, firstBaseline: prior.metrics.firstBaseline,
                lastBaseline: prior.metrics.lastBaseline)
            let entry = Sizing(key: key.proposal, metrics: metrics, reuse: prior.reuse)
            store(entry, intent: .assignment)
            let next = LayoutResult(
                visibility: key.visibility, frame: LayoutFrame(x: 0, y: 0, size: size),
                contentInsets: old.contentInsets, overflow: old.overflow,
                firstBaseline: metrics.firstBaseline, lastBaseline: metrics.lastBaseline)
            return publish(next, key: key) ? .moved : .clean
        }
        // The root has no parent placement loop to consume an independent
        // resize. Use the same proof and overflow update as a nested line.
        if publishedLine, !dirty, placement != key, placement?.inherited == nil,
            let axis = sizing?.reuse.independentAxis, canResize(to: key.proposal, along: axis),
            resolved(key.proposal, intent: .assignment)?.reuse.independentAxis == axis,
            case .placed(_, let changed) = place(
                key, ordinal: Int(ordinal), singleProposal: singleProposal, x: 0, y: 0)
        {
            return changed ? .moved : .clean
        }
        if let ends = unchangedEnds, let sizing, sizing.key == key.proposal,
            placement == key, result?.overflow == LayoutInsets(),
            result?.frame.x == 0, result?.frame.y == 0
        {
            return .repair(ends, sizing)
        }
        guard placement?.matches(key) == true, let previous = result else { return .solve }
        let atOrigin = previous.frame.x == 0 && previous.frame.y == 0
        if !dirty {
            if atOrigin { return .clean }
            translateFrame(to: previous.at(x: 0, y: 0).frame)
            return .moved
        }
        if atOrigin, let edge = affectedChild { return .follow(edge) }
        return .solve
    }

    fileprivate mutating func translate(
        _ index: Int, x: Double, y: Double, parent: LayoutVisibility
    ) -> (result: LayoutResult, changed: Bool, overflow: LayoutOverflow)? {
        let visibility = parent == .hidden ? .hidden : assignedVisibility
        guard !dirty, placement?.visibility == visibility, let old = result else { return nil }
        ordinal = Int32(index)
        if old.frame.x == x && old.frame.y == y { return (old, false, assignedOverflow) }
        let moved = old.at(x: x, y: y)
        translateFrame(to: moved.frame)
        return (moved, true, assignedOverflow)
    }

    // The retained region or grid cell already proved the final assignment.
    // Commit it in this slot without matching its own offer a second time.
    fileprivate mutating func placeAssignedLeaf(
        _ metrics: LayoutMetrics, _ key: PlacementKey, ordinal: Int,
        singleProposal: Bool, x: Double, y: Double
    ) -> ChildPlacement {
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.record { $0.assignedLeaves += 1 }
        #endif
        self.ordinal = Int32(ordinal)
        self.singleProposal = singleProposal
        let box = LayoutResult(
            visibility: key.visibility, frame: LayoutFrame(x: x, y: y, size: metrics.size),
            contentInsets: LayoutInsets(), overflow: LayoutInsets(),
            firstBaseline: metrics.firstBaseline, lastBaseline: metrics.lastBaseline)
        return .placed(box, changed: publish(box, key: key))
    }

    // Resolve a translated child or measured leaf in one state access.
    // End the access before descending or invoking any view callback.
    fileprivate mutating func place(
        _ key: PlacementKey, ordinal: Int, singleProposal: Bool, x: Double, y: Double
    ) -> ChildPlacement {
        self.ordinal = Int32(ordinal)
        self.singleProposal = singleProposal
        if !dirty, placement?.matches(key) == true, let previous = result {
            if previous.frame.x == x && previous.frame.y == y {
                return .placed(previous, changed: false)
            }
            let moved = previous.at(x: x, y: y)
            translateFrame(to: moved.frame)
            return .placed(moved, changed: true)
        }
        guard key.visibility != .excluded, let cached = lookup(key.proposal) else {
            return .descend(nil)
        }
        // A parent's visibility change must reach even an unchanged
        // prefix. Rebuild the full assignment at the new inherited value.
        if changes.contains(.children), placement?.visibility != key.visibility {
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
}
