/// A child's contribution to its container's line. It outlives the
/// evaluation, so an edit reads only the items it reached.
struct FlexItem {
    let node: Int32
    /// The child or something below it changed since these were read.
    var stale = true
    /// The child may need placing for its current offer.
    var unplaced = true
    /// Sharing the line supplies the first offer, so none was made before.
    var deferred = false
    var sized = false
    var stretches = false
    var isLeaf = false
    var hasOffsets = false
    var isStatic = false
    var propagates = true
    /// Whether the container's length on each axis can change the offers.
    var readsMain = false
    var readsCross = false
    var visibility = LayoutVisibility.visible
    var align = LayoutAlignment.start
    var priorities = LayoutPriorities()
    var grow = 0.0
    var shrink = 0.0
    var margin = Extent()
    var marginStart = Extent()
    // Main lengths before sharing.
    var basis = 0.0
    var lower = 0.0
    var upper = 0.0
    var preferred = 0.0
    /// The main length answering the first offer.
    var probed = 0.0
    /// The main length that sharing gave.
    var target = 0.0
    /// The current offer, the choices it was made for and its answer.
    var offer = Offer()
    var offeredMain = Double.absent
    var offeredCross = Double.absent
    var answer = Metrics()
    /// The cross length it had before stretching.
    var cross = 0.0
    // The line's running totals before this item.
    var used = 0.0
    var widest = 0.0
    var cursor = 0.0
    var reach = Reach()
    /// Position in the content box, for lines placed as a whole.
    var origin = Extent()

    init(node: Int32) { self.node = node }

    func priority(growing: Bool) -> UInt16 {
        growing ? priorities.hugging : priorities.compressionResistance
    }

    @inline(always) mutating func make(_ next: Offer) {
        if !next.asks(offer) { unplaced = true }
        offer = next
    }
}

/// An item that can still gain or lose space while its line is shared.
struct FlexShare {
    let item: Int
    let basis: Double
    let lower: Double
    let upper: Double
    let factor: Double
    let weight: Double
    var target = 0.0
    var violation = 0.0
}

/// One row or column of items in a container that wraps, aligns baselines
/// or shares by a fixed rule.
struct FlexRun {
    var start: Int
    var end: Int
    /// The items' preferred lengths, and the limit at which the next item
    /// would join them.
    var used = 0.0
    var next = Double.infinity
    var grows = false
    /// The cross length its items need, and the one it has.
    var needs = 0.0
    var cross = 0.0
    var baselines = Baselines()
    var hasBaselines = false
    /// Some item's answer differs from when its origins were worked out.
    var changed = true
    /// Some item's origin or answer differs from its published one.
    var moved = true
    /// Distance from the first run along the cross axis.
    var position = 0.0
    var reach = Reach()
}

/// A child outside the flow, with the item it precedes.
struct Aside {
    let node: Int32
    let before: Int
}

/// What a flex container remembers about its children.
struct FlexLine: ~Copyable {
    var items = UniqueArray<FlexItem>()
    var asides = UniqueArray<Aside>()
    var runs = UniqueArray<FlexRun>()
    /// Whether the items match the container's children.
    var built = false
    /// Whether the items answer `inner`, or an offer that differs only
    /// where no item reads it, under the current style.
    private var valid = false
    private var staleFrom = Int.max
    private var staleThrough = -1
    private var inner = Offer()
    /// The last item before the first whose place in the line is new. Its
    /// own running totals still hold.
    private var reordered = Int.max

    /// No item gains or loses space to another, so the totals before an
    /// edit still hold after it.
    var independent = false
    var grows = false
    var shrinks = false
    /// Some item is aligned by, or only has, a baseline.
    var alignsBaselines = false
    var hasBaselines = false
    var hasStatic = false
    /// Some item is offset, perhaps by a fraction of the content box.
    var hasOffsets = false
    var used = 0.0
    var cross = 0.0
    var mainSize = Double.absent
    var crossSize = Double.absent
    /// The limit the runs were broken for.
    var limit = 0.0
    /// What the runs' origins were worked out for.
    var arranged = Extent.absent
    /// The content box the offset items were shifted in.
    var offsetBase = Extent.absent
    /// The first item whose position may differ from its published one.
    /// With runs, zero moves them all.
    var movedFrom = 0
    var hidden = false
    var reach = Reach()
    var overflow = LayoutInsets()

    var bytes: Int {
        items.capacity * MemoryLayout<FlexItem>.stride
            + asides.capacity * MemoryLayout<Aside>.stride
            + runs.capacity * MemoryLayout<FlexRun>.stride
    }

    /// Forget every item, so that all are read and placed again.
    mutating func reset() {
        items.removeAll()
        asides.removeAll()
        runs.removeAll()
        built = false
        valid = false
        movedFrom = 0
    }

    mutating func restyle(rearranges: Bool) {
        if rearranges { valid = false }
        movedFrom = 0
    }

    mutating func invalidate(_ ordinal: Int32, _ node: Int32) {
        let i = Int(ordinal)
        // Before a pending rebuild, the ordinal may be out of date.
        guard i >= 0, i < items.count, items[i].node == node else {
            movedFrom = 0
            return
        }
        items[i].stale = true
        items[i].unplaced = true
        staleFrom = min(staleFrom, i)
        staleThrough = max(staleThrough, i)
    }

    mutating func forget(_ ordinal: Int32, _ node: Int32) {
        let i = Int(ordinal)
        guard i >= 0, i < items.count, items[i].node == node else { return }
        // The totals before the item belong to its place in the line, which
        // a new child can take.
        var item = FlexItem(node: node)
        item.used = items[i].used
        item.widest = items[i].widest
        items[i] = item
    }

    /// Keep the items before the first change and reuse the others
    /// wherever they went.
    @MainActor
    mutating func build(_ children: [View], _ count: Int, _ tree: inout LayoutTree) {
        var old = UniqueArray<FlexItem>()
        var kept = 0
        var keeps = true
        let previous = items.count
        // Their overflow counts in the totals of the items after them.
        if !asides.isEmpty { movedFrom = 0 }
        asides.removeAll()
        if previous == 0 { items.reserveCapacity(count) }
        for native in children.indices where children[native].childSlot.participates {
            let node = Int32(children[native].layoutAttachment!.token.slot)
            tree.links[Int(node)].native = Int32(native)
            guard tree.styles[Int(node)].inFlow else {
                tree.links[Int(node)].ordinal = -1
                asides.append(Aside(node: node, before: keeps ? kept : items.count))
                continue
            }
            if keeps {
                if kept < previous, items[kept].node == node {
                    // A new child can take the slot of the one it replaced.
                    tree.links[Int(node)].ordinal = Int32(kept)
                    kept += 1
                    continue
                }
                keeps = false
                if kept < previous {
                    swap(&old, &items)
                    items.reserveCapacity(count)
                    for i in 0..<kept { items.append(old[i]) }
                }
            }
            let ordinal = Int(tree.links[Int(node)].ordinal)
            let reuses = ordinal >= 0 && ordinal < old.count && old[ordinal].node == node
            tree.links[Int(node)].ordinal = Int32(items.count)
            items.append(reuses ? old[ordinal] : FlexItem(node: node))
        }
        if keeps { items.removeLast(previous - kept) }
        if !keeps || kept < previous { reordered = min(reordered, max(0, kept - 1)) }
        staleFrom = .max
        staleThrough = -1
        for i in items.indices where items[i].stale {
            staleFrom = min(staleFrom, i)
            staleThrough = i
        }
        built = true
    }

    /// The items to read again for this content offer, and all those whose
    /// answers or places in the line may be new.
    mutating func prepare(_ inner: Offer, _ row: Bool) -> (
        reread: Range<Int>, changed: Range<Int>
    ) {
        defer {
            staleFrom = .max
            staleThrough = -1
            reordered = .max
            self.inner = inner
        }
        guard valid else {
            for i in items.indices { items[i].stale = true }
            valid = true
            independent = false
            alignsBaselines = false
            hasStatic = false
            hasOffsets = false
            return (0..<items.count, 0..<items.count)
        }
        if inner != self.inner {
            // The intrinsic questions reach every child.
            let old = self.inner
            let asksContent =
                min(inner.width.space, old.width.space) <= OfferAxis.minContent
                || min(inner.height.space, old.height.space) <= OfferAxis.minContent
            let main = inner[row] != old[row]
            let cross = inner[!row] != old[!row]
            for i in items.indices
            where asksContent || (main && items[i].readsMain) || (cross && items[i].readsCross) {
                items[i].stale = true
                staleFrom = min(staleFrom, i)
                staleThrough = max(staleThrough, i)
            }
        }
        let from = min(staleFrom, reordered, items.count)
        let through = reordered < items.count ? items.count : max(from, staleThrough + 1)
        return (staleFrom > staleThrough ? 0..<0 : staleFrom..<(staleThrough + 1), from..<through)
    }
}

extension LayoutTree {
    mutating func flex(_ node: Int32, _ offer: Offer, _ pass: LayoutPass) -> Metrics {
        let arrangement = styles[Int(node)].arrangement
        let row = arrangement.row
        let edges = edges(node)
        let gap = row ? arrangement.columnGap : arrangement.rowGap
        let wraps = arrangement.wrap != .noWrap
        // A filling stack supplies unit factors as we read each member.
        // From there on it is the same priority-aware flexible line.
        let sharing = arrangement.sharing == .fill ? LayoutFlexSizing.flexible : arrangement.sharing
        let inner = offer.inset(edges.total)

        // Hold the line outside the tree: a nested query of this container
        // resolves a line of its own instead of sharing a half-built one.
        let slot = links[Int(node)].container
        var line = FlexLine()
        swap(&line, &lines[slot])
        defer { swap(&line, &lines[slot]) }
        if !line.built {
            let view = views[Int(node)].view
            line.build(view.childViews, view.layoutMemberCount, &self)
        }
        let (stale, changed) = line.prepare(inner, row)
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.current.lines += 1
        #endif
        for i in stale where line.items[i].stale {
            read(&line.items[i], inner, arrangement, pass)
            if line.items[i].align.isBaseline { line.alignsBaselines = true }
            if line.items[i].isStatic { line.hasStatic = true }
            if line.items[i].hasOffsets { line.hasOffsets = true }
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.current.itemsRead += 1
            #endif
        }

        var content = Extent()
        let alignsBaselines = row && line.alignsBaselines
        if !wraps, sharing == .flexible, !alignsBaselines {
            content = single(&line, inner, gap, row, from: changed.lowerBound, pass)
        } else {
            let crossGap = row ? arrangement.rowGap : arrangement.columnGap
            content = general(
                &line, inner, gap, crossGap, row, wraps: wraps, sharing,
                fills: arrangement.alignContent == .stretch, changed, pass)
            line.independent = false
        }
        if deep.isPending {
            line.reset()
            return Metrics()
        }

        // A line that only runs forward is placed while it is published.
        // Baselines need every position to answer a size question too.
        let whole =
            wraps || sharing != .flexible || alignsBaselines || line.hasBaselines || rightToLeft
            || arrangement.reverse || arrangement.justifyContent != .start
        var first = Double.absent
        var last = Double.absent
        if whole, pass.places || line.hasBaselines {
            arrange(&line, arrangement, content)
            for i in line.items.indices {
                let answer = line.items[i].answer
                if !first.present, answer.first.present {
                    first = coordinate(line.items[i].origin.height + answer.first)
                }
                if answer.last.present {
                    last = coordinate(line.items[i].origin.height + answer.last)
                }
            }
        }
        let metrics = outer(Metrics(content, first: first, last: last), edges, offer)
        if pass.places {
            if line.hasOffsets, content != line.offsetBase { line.movedFrom = 0 }
            line.offsetBase = content
            place(node, &line, content, metrics.size, edges.start, gap, row, whole: whole, pass)
            if deep.isPending { line.reset() }
        }
        return metrics
    }

    // MARK: Offers

    /// The offer a child gets, with its share of the line if it has one.
    private func offer(
        _ item: FlexItem, _ inner: Offer, _ row: Bool, share: Double, wraps: Bool
    ) -> Offer {
        let i = Int(item.node)
        let base = inner.definite
        // An intrinsic basis replaces the preferred main length.
        let basis = styles[i].basis
        let intrinsic = basis.intrinsic
        let width = row && intrinsic != nil ? basis : styles[i].width
        let height = !row && intrinsic != nil ? basis : styles[i].height
        var offer = Offer(
            width: inner.width.child(
                main: row, margin: item.margin.width,
                sized: width.intrinsic != nil || width.length(base.width).present),
            height: inner.height.child(
                main: !row, margin: item.margin.height,
                sized: height.intrinsic != nil || height.length(base.height).present))
        // A line fills a definite cross axis, so nested containers see
        // their final offer before they measure anything.
        if !wraps, item.stretches, base[!row].present {
            offer[!row] = OfferAxis(definite: extent(base[!row] - item.margin[!row]))
        }
        if share.present {
            offer[row] = OfferAxis(definite: extent(share))
        } else if let intrinsic {
            offer[row] = OfferAxis(space: intrinsic)
        } else {
            let basis = basis.length(base[row])
            if basis.present { offer[row] = OfferAxis(definite: basis) }
        }
        return resolve(item.node, offer, base: base, width: width, height: height)
    }

    /// Read one child's style and, unless sharing will decide it, its size.
    private mutating func read(
        _ item: inout FlexItem, _ inner: Offer, _ arrangement: Arrangement, _ pass: LayoutPass
    ) {
        let row = arrangement.row
        let sharing = arrangement.sharing
        let wraps = arrangement.wrap != .noWrap
        let i = Int(item.node)
        let base = inner[row].definite
        let extra = styles[i].rare
        let dimension = row ? styles[i].width : styles[i].height
        let across = row ? styles[i].height : styles[i].width
        let preferred = styles[i].basis
        item.stale = false
        item.isLeaf = links[i].kind == .leaf
        item.align = styles[i].alignSelf ?? arrangement.alignItems
        item.stretches = item.align == .stretch && across.isAuto
        item.isStatic = styles[i].position == .static
        item.propagates = styles[i].propagatesOverflow
        item.visibility = styles[i].visibility
        item.readsMain = dimension.isPercent || preferred.isPercent
        item.readsCross = across.isAuto || across.isPercent
        item.lower = 0
        item.upper = .greatestFiniteMagnitude
        if extra >= 0 {
            item.priorities =
                row ? rare[extra].horizontalPriorities : rare[extra].verticalPriorities
            let margin = rare[extra].margin
            let lower = row ? rare[extra].minWidth : rare[extra].minHeight
            let upper = row ? rare[extra].maxWidth : rare[extra].maxHeight
            let lowerCross = row ? rare[extra].minHeight : rare[extra].minWidth
            let upperCross = row ? rare[extra].maxHeight : rare[extra].maxWidth
            item.margin = margin.total
            item.marginStart = margin.start
            item.hasOffsets = styles[i].position == .relative && rare[extra].hasOffsets
            item.lower = lower.length(base).or(0)
            item.upper = upper.length(base).or(.greatestFiniteMagnitude)
            if lower.isPercent || upper.isPercent { item.readsMain = true }
            if lowerCross.isPercent || upperCross.isPercent { item.readsCross = true }
        } else {
            item.priorities = LayoutPriorities()
            item.margin = Extent()
            item.marginStart = Extent()
            item.hasOffsets = false
        }
        if sharing == .fill {
            let expandGaps =
                arrangement.justifyContent == .spaceBetween
                && item.priorities.hugging >= LayoutPriorities().hugging
            item.grow = expandGaps ? 0 : 1
            item.shrink = 1
        } else {
            item.grow = styles[i].grow
            item.shrink = styles[i].shrink
        }
        let intrinsic = preferred.intrinsic != nil
        // An unresolved fraction falls back to the preferred size.
        var basis = intrinsic ? .absent : preferred.length(base)
        item.deferred =
            (item.grow > 0 || item.shrink > 0)
            && (preferred.isAuto ? dimension.length(base).present : basis.present)
        if !basis.present, !intrinsic { basis = dimension.length(base) }
        item.offeredMain = .absent
        item.offeredCross = .absent
        item.sized = !item.deferred
        if !item.deferred {
            item.make(offer(item, inner, row, share: .absent, wraps: wraps))
            let shares =
                sharing == .equal || sharing == .proportional || item.grow > 0
                || (item.shrink > 0
                    && (inner[row].limit.present || inner[row].space == OfferAxis.minContent))
            item.answer = ask(
                item.node, item.offer, pass,
                final: !shares && (!item.stretches || (!wraps && inner[!row].fixed >= 0)))
            item.probed = item.answer.size[row]
            item.cross = item.answer.size[!row]
        } else {
            item.answer = Metrics()
            item.probed = 0
        }
        item.basis = basis.or(item.probed)
        item.preferred = max(item.lower, min(item.upper, item.basis))
    }

    /// Offer a child its share of the line, unless it already has it.
    private mutating func offerShare(
        _ item: inout FlexItem, _ inner: Offer, _ row: Bool, wraps: Bool, _ pass: LayoutPass
    ) {
        let main: Double =
            !item.deferred && item.target == item.probed ? .absent : item.target
        if item.sized, main.matches(item.offeredMain) { return }
        item.make(offer(item, inner, row, share: main, wraps: wraps))
        item.offeredMain = main
        item.offeredCross = .absent
        item.sized = true
        item.answer = ask(
            item.node, item.offer, pass,
            final: !item.stretches || (!wraps && inner[!row].fixed >= 0))
        item.cross = item.answer.size[!row]
    }

    /// Offer the line's resolved cross size to a child that fills it.
    private mutating func stretch(
        _ item: inout FlexItem, _ cross: Double, _ inner: Offer, _ row: Bool, wraps: Bool,
        _ pass: LayoutPass
    ) {
        if item.offeredCross == cross { return }
        let i = Int(item.node)
        let basis = styles[i].basis
        let intrinsic = basis.intrinsic != nil
        var next =
            item.offeredCross.present
            ? offer(item, inner, row, share: item.offeredMain, wraps: wraps) : item.offer
        next[!row] = OfferAxis(definite: extent(cross - item.margin[!row]))
        // Percentages on the main axis were consumed by the first offer.
        var base = Extent.absent
        base[!row] = inner[!row].definite
        next = resolve(
            item.node, next, base: base, width: row && intrinsic ? basis : styles[i].width,
            height: !row && intrinsic ? basis : styles[i].height)
        let same = next == item.offer
        // The memo names the offer in place, even when nothing changed.
        item.offeredCross = cross
        if same { return }
        item.make(next)
        item.answer = ask(item.node, item.offer, pass, final: true)
    }

    // MARK: Lines

    /// One line whose items share by flexibility, resumed at the first item
    /// whose totals no longer hold.
    private mutating func single(
        _ line: inout FlexLine, _ inner: Offer, _ gap: Double, _ row: Bool, from resumed: Int,
        _ pass: LayoutPass
    ) -> Extent {
        let count = line.items.count
        var from = line.independent ? resumed : 0
        if from == 0 {
            line.grows = false
            line.shrinks = false
            line.hasBaselines = false
        }
        var used = from == 0 ? 0 : from == count ? line.used : line.items[from].used
        for i in from..<count {
            let size = line.items[i].preferred
            line.items[i].used = used
            used = sum(sum(used, i == 0 ? 0 : gap), sum(size, line.items[i].margin[row]))
            line.items[i].target = size
            if line.items[i].grow > 0 { line.grows = true }
            if line.items[i].shrink > 0 { line.shrinks = true }
        }
        line.used = used
        let mainSize = inner[row].constrain(used)
        // Leave room for rounding: near the limit, the exact test decides.
        line.independent =
            !line.grows
            && (!line.shrinks || used <= mainSize * (1 - 0x1p-40) || !inner[row].limit.present)
        if !line.independent {
            from = 0
            share(&line.items, 0..<count, mainSize - coordinate(Double(count - 1) * gap), row)
        }

        var cross = from == 0 ? 0 : from == count ? line.cross : line.items[from].widest
        for i in from..<count {
            line.items[i].widest = cross
            offerShare(&line.items[i], inner, row, wraps: false, pass)
            if line.items[i].answer.hasBaseline { line.hasBaselines = true }
            cross = max(cross, sum(line.items[i].cross, line.items[i].margin[!row]))
        }
        line.cross = cross
        let crossSize = inner[!row].constrain(cross)
        if crossSize != line.crossSize { from = 0 }
        line.crossSize = crossSize
        line.movedFrom = min(line.movedFrom, from)
        if inner[!row].fixed < 0 {
            for i in from..<count where line.items[i].stretches {
                stretch(&line.items[i], crossSize, inner, row, wraps: false, pass)
                if line.items[i].answer.hasBaseline { line.hasBaselines = true }
            }
        }
        // The whole line is one run, which needs no storage of its own.
        if !line.runs.isEmpty { line.runs = UniqueArray() }
        var content = Extent()
        content[row] = mainSize
        content[!row] = crossSize
        return content
    }

    /// Wrapped lines, baseline alignment and the fixed ways of sharing. Only
    /// runs that contain a change, or whose length changed, are worked out.
    private mutating func general(
        _ line: inout FlexLine, _ inner: Offer, _ gap: Double, _ crossGap: Double, _ row: Bool,
        wraps: Bool, _ sharing: LayoutFlexSizing, fills: Bool, _ changed: Range<Int>,
        _ pass: LayoutPass
    ) -> Extent {
        let limit =
            inner[row].space == OfferAxis.minContent
            ? 0 : inner[row].limit.or(.greatestFiniteMagnitude)
        breakRuns(&line, changed, limit, gap, row, wraps: wraps)
        var longest = 0.0
        for l in line.runs.indices { longest = max(longest, line.runs[l].used) }
        let mainSize = inner[row].constrain(longest)

        let shorter = min(mainSize, line.mainSize.or(mainSize))
        let resized = mainSize != line.mainSize
        var total = 0.0
        for l in line.runs.indices {
            var run = line.runs[l]
            let reads = sharing != .flexible || run.grows || run.used > shorter
            if run.needs < 0 || resized && reads {
                run.changed = true
                run.needs = 0
                run.baselines = Baselines()
                share(&line.items, run, mainSize, gap, row, sharing)
                for i in run.start..<run.end {
                    offerShare(&line.items[i], inner, row, wraps: wraps, pass)
                    let item = line.items[i]
                    run.needs = max(run.needs, sum(item.cross, item.margin[!row]))
                    // An item aligned by its baseline never stretches.
                    if row {
                        run.baselines.include(
                            item.align, item.answer, item.margin, item.marginStart)
                    }
                }
                run.needs = max(run.needs, run.baselines.height)
                line.runs[l] = run
            }
            total = sum(sum(total, l == 0 ? 0 : crossGap), run.needs)
        }
        let crossSize = inner[!row].constrain(total)
        let extra = fills ? max(0, crossSize - total) / Double(max(1, line.runs.count)) : 0
        line.hasBaselines = false
        for l in line.runs.indices {
            let needs = line.runs[l].needs
            let cross = !wraps ? crossSize : fills ? sum(needs, extra) : needs
            if line.runs[l].changed || cross != line.runs[l].cross {
                line.runs[l].changed = true
                line.runs[l].cross = cross
                line.runs[l].hasBaselines = false
                for i in line.runs[l].start..<line.runs[l].end {
                    if line.items[i].stretches, wraps || inner[!row].fixed < 0 {
                        stretch(&line.items[i], cross, inner, row, wraps: wraps, pass)
                    }
                    if line.items[i].answer.hasBaseline { line.runs[l].hasBaselines = true }
                }
            }
            if line.runs[l].hasBaselines { line.hasBaselines = true }
        }
        line.mainSize = mainSize
        line.crossSize = crossSize
        var content = Extent()
        content[row] = mainSize
        content[!row] = crossSize
        return content
    }

    /// Break the items into runs, from the first run a change can reach to
    /// the first break after it that has not moved.
    private func breakRuns(
        _ line: inout FlexLine, _ changed: Range<Int>, _ limit: Double, _ gap: Double,
        _ row: Bool, wraps: Bool
    ) {
        let count = line.items.count
        var changed = line.runs.isEmpty ? 0..<count : changed
        if wraps, limit != line.limit {
            for l in line.runs.indices
            where line.runs[l].used > limit || line.runs[l].next <= limit {
                changed = min(changed.lowerBound, line.runs[l].start)..<count
                break
            }
        }
        line.limit = limit
        if changed.lowerBound == count, count > 0 { return }

        // An item can join the run before its own.
        var first = 0
        while first < line.runs.count, line.runs[first].end < changed.lowerBound { first += 1 }
        var old = UniqueArray<FlexRun>()
        swap(&old, &line.runs)
        line.runs.reserveCapacity(old.count)
        for l in 0..<first { line.runs.append(old[l]) }
        var run = FlexRun(start: first == 0 ? 0 : old[first - 1].end, end: 0, needs: -1)
        for i in run.start..<count {
            let outer = sum(line.items[i].preferred, line.items[i].margin[row])
            let joined = sum(sum(run.used, i == run.start ? 0 : gap), outer)
            if wraps, i > run.start, joined > limit {
                run.end = i
                run.next = joined
                line.runs.append(run)
                while first < old.count, old[first].start < i { first += 1 }
                if i >= changed.upperBound, first < old.count, old[first].start == i {
                    for l in first..<old.count { line.runs.append(old[l]) }
                    return
                }
                run = FlexRun(start: i, end: 0, needs: -1)
                run.used = outer
            } else {
                run.used = joined
            }
            if line.items[i].grow > 0 { run.grows = true }
        }
        run.end = count
        if run.start < count { line.runs.append(run) }
    }

    /// Give every item of a run its length.
    private mutating func share(
        _ items: inout UniqueArray<FlexItem>, _ run: FlexRun, _ mainSize: Double, _ gap: Double,
        _ row: Bool, _ sharing: LayoutFlexSizing
    ) {
        let range = run.start..<run.end
        let gaps = sharing == .equalSpacing ? 0 : coordinate(Double(range.count - 1) * gap)
        guard sharing == .equal || sharing == .proportional else {
            share(&items, range, mainSize - gaps, row, grows: sharing == .flexible)
            return
        }
        var target = mainSize - gaps
        var total = 0.0
        for i in range {
            target = coordinate(target - items[i].margin[row])
            total = sum(total, items[i].preferred)
        }
        // Under compression a weaker resistance yields before the
        // distribution. Ties retain the equal or proportional rule.
        if target < total,
            range.contains(where: {
                items[$0].priorities.compressionResistance
                    != items[run.start].priorities.compressionResistance
            })
        {
            share(&items, range, mainSize - gaps, row)
            return
        }
        for i in range {
            let part =
                sharing == .equal
                ? 1 / Double(range.count) : total == 0 ? 0 : items[i].preferred / total
            items[i].target = max(items[i].lower, min(items[i].upper, max(0, target) * part))
        }
    }

    /// Give every item its preferred length, then share what the line has
    /// left or lacks. An item that reaches a limit keeps it, and the rest
    /// share again.
    private mutating func share(
        _ items: inout UniqueArray<FlexItem>, _ range: Range<Int>, _ available: Double,
        _ row: Bool, grows: Bool = true
    ) {
        var target = available
        var preferred = 0.0
        for i in range {
            target = coordinate(target - items[i].margin[row])
            preferred = sum(preferred, items[i].preferred)
            items[i].target = items[i].preferred
        }
        let growing = preferred < target
        if growing, !grows { return }
        var priority: UInt16?
        for i in range where (growing ? items[i].grow : items[i].shrink) > 0 {
            let next = items[i].priority(growing: growing)
            if let priority, priority != next {
                shareByPriority(&items, range, target - preferred, growing: growing)
                return
            }
            priority = next
        }
        if priority != nil { distribute(&items, range, target, growing: growing) }
    }

    /// Only mixed priorities need an ordering. Keep the native order within
    /// each group and reserve every other item's preferred length.
    private mutating func shareByPriority(
        _ items: inout UniqueArray<FlexItem>, _ range: Range<Int>, _ space: Double,
        growing: Bool
    ) {
        let ordered = range.filter { (growing ? items[$0].grow : items[$0].shrink) > 0 }
            .sorted { items[$0].priority(growing: growing) < items[$1].priority(growing: growing) }
        var remaining = space
        var start = 0
        while start < ordered.count, growing ? remaining > 0 : remaining < 0 {
            let priority = items[ordered[start]].priority(growing: growing)
            var end = start
            var preferred = 0.0
            while end < ordered.count, items[ordered[end]].priority(growing: growing) == priority {
                preferred = sum(preferred, items[ordered[end]].preferred)
                end += 1
            }
            let group = ordered[start..<end]
            distribute(&items, group, coordinate(preferred + remaining), growing: growing)
            for i in group { remaining -= items[i].target - items[i].preferred }
            start = end
        }
    }

    private mutating func distribute(
        _ items: inout UniqueArray<FlexItem>, _ range: some Collection<Int>, _ target: Double,
        growing: Bool
    ) {
        shares.removeAll()
        // What the items that keep their length leave to the others.
        var available = target
        var bases = 0.0
        var total = 0.0
        var factors = 0.0
        for i in range {
            let basis = items[i].basis
            let fixed = growing ? basis > items[i].target : basis < items[i].target
            let factor = fixed ? 0 : extent(growing ? items[i].grow : items[i].shrink)
            if factor == 0 {
                available = coordinate(available - items[i].target)
                continue
            }
            let weight = growing ? factor : coordinate(factor * basis)
            shares.append(
                FlexShare(
                    item: i, basis: basis, lower: items[i].lower, upper: items[i].upper,
                    factor: factor, weight: weight))
            factors = sum(factors, factor)
            total = sum(total, weight)
            bases = sum(bases, basis)
        }
        let initial = coordinate(available - bases)
        while !shares.isEmpty {
            var remaining = coordinate(available - bases)
            if factors < 1, abs(initial * factors) < abs(remaining) {
                remaining = initial * factors
            }
            var correction = 0.0
            for k in shares.indices {
                let share = total > 0 ? remaining * (shares[k].weight / total) : 0
                let raw = coordinate(shares[k].basis + share)
                let bounded = max(shares[k].lower, min(shares[k].upper, raw))
                shares[k].target = bounded
                shares[k].violation = bounded - raw
                correction = coordinate(correction + (bounded - raw))
            }
            if correction == 0 { break }
            bases = 0
            total = 0
            factors = 0
            var kept = 0
            for k in shares.indices {
                let share = shares[k]
                if correction > 0 ? share.violation <= 0 : share.violation >= 0 {
                    shares[kept] = share
                    kept += 1
                    bases = sum(bases, share.basis)
                    factors = sum(factors, share.factor)
                    total = sum(total, share.weight)
                } else {
                    items[share.item].target = share.target
                    available = coordinate(available - share.target)
                }
            }
            shares.removeLast(shares.count - kept)
        }
        for k in shares.indices { items[shares[k].item].target = shares[k].target }
    }

    // MARK: Placement

    /// Position every item in the content box. A run that is where it was,
    /// with the same answers, keeps its origins.
    private func arrange(
        _ line: inout FlexLine, _ arrangement: Arrangement, _ content: Extent
    ) {
        let row = arrangement.row
        let crossGap = row ? arrangement.rowGap : arrangement.columnGap
        let equalSpacing = arrangement.sharing == .equalSpacing
        let gap = equalSpacing ? 0 : row ? arrangement.columnGap : arrangement.rowGap
        let justify = equalSpacing ? .spaceBetween : arrangement.justifyContent
        let reverseMain = arrangement.reverse != (row && rightToLeft)
        let reverseCross = (arrangement.wrap == .wrapReverse) != (!row && rightToLeft)
        func arrange(_ run: FlexRun, at position: Double) {
            var used = 0.0
            if justify != .start {
                used = coordinate(Double(run.end - run.start - 1) * gap)
                for i in run.start..<run.end {
                    used = sum(
                        used, sum(line.items[i].answer.size[row], line.items[i].margin[row]))
                }
            }
            var (cursor, spacing) = justify.place(content[row] - used, run.end - run.start)
            let start = reverseCross ? content[!row] - position - run.cross : position
            for i in run.start..<run.end {
                let item = line.items[i]
                let outer = sum(item.answer.size[row], item.margin[row])
                let main = reverseMain ? content[row] - cursor - outer : cursor
                let free = run.cross - sum(item.answer.size[!row], item.margin[!row])
                let offset = reverseCross ? free - item.align.offset(free) : item.align.offset(free)
                var origin = Extent()
                origin[row] = coordinate(main + item.marginStart[row])
                if row {
                    let y =
                        item.align.isBaseline
                        ? run.baselines.offset(item.align, item.answer, run.cross)
                        : item.marginStart.height + offset
                    origin.height = coordinate(start + y)
                } else {
                    origin.width = coordinate(start + item.marginStart.width + offset)
                }
                line.items[i].origin = origin
                cursor = coordinate(cursor + outer + gap + spacing)
            }
        }
        if line.runs.isEmpty {
            arrange(FlexRun(start: 0, end: line.items.count, cross: content[!row]), at: 0)
            return
        }

        let count = line.runs.count
        var total = Double(count - 1) * crossGap
        for l in line.runs.indices { total = sum(total, line.runs[l].cross) }
        let (start, between) = arrangement.alignContent.place(
            content[!row] - coordinate(total), count)
        let holds =
            (content[!row] == line.arranged[!row] || !reverseCross)
            && (content[row] == line.arranged[row] || justify == .start && !reverseMain)
        line.arranged = content
        var position = start
        for l in 0..<count {
            let run = line.runs[l]
            if run.changed || !holds || run.position != position {
                arrange(run, at: position)
                line.runs[l].position = position
                line.runs[l].changed = false
                line.runs[l].moved = true
            }
            position = coordinate(position + run.cross + crossGap + between)
        }
    }

    private mutating func place(
        _ node: Int32, _ line: inout FlexLine, _ content: Extent, _ size: Extent, _ start: Extent,
        _ gap: Double, _ row: Bool, whole: Bool, _ pass: LayoutPass
    ) {
        let count = line.items.count
        // Positions, visibility or blocks before the edit may differ too.
        let reads = line.hasStatic || !line.asides.isEmpty
        if line.hidden != pass.hidden || reads { line.movedFrom = 0 }
        line.hidden = pass.hidden
        let block = reads ? containingBlock(node, size) : Placed.zero
        var reach = Reach()
        var cursor = 0.0
        if !line.runs.isEmpty {
            let all = line.movedFrom == 0
            for l in line.runs.indices {
                if all || line.runs[l].moved {
                    var own = Reach()
                    place(
                        &line, line.runs[l].start..<line.runs[l].end, block, content, start, gap,
                        row, whole: true, &own, &cursor, pass)
                    if deep.isPending { return }
                    line.runs[l].reach = own
                    line.runs[l].moved = false
                }
                reach.include(line.runs[l].reach)
            }
        } else {
            let from = whole ? 0 : min(line.movedFrom, count)
            if from == count, from > 0 {
                reach = line.reach
            } else if from > 0 {
                reach = line.items[from].reach
                cursor = line.items[from].cursor
            }
            place(
                &line, from..<count, block, content, start, gap, row, whole: whole, &reach,
                &cursor, pass)
            if deep.isPending { return }
        }
        // The rest of the children outside the flow follow the last item.
        var aside = line.asides.count
        while aside > 0, line.asides[aside - 1].before == count { aside -= 1 }
        while aside < line.asides.count {
            placeAside(line.asides[aside].node, block, &reach, pass)
            aside += 1
        }
        line.movedFrom = .max
        line.reach = reach
        line.overflow = reach.overflow(size)
    }

    /// Place and publish a range of items and the asides before each.
    private mutating func place(
        _ line: inout FlexLine, _ range: Range<Int>, _ block: Placed, _ content: Extent,
        _ start: Extent, _ gap: Double, _ row: Bool, whole: Bool, _ reach: inout Reach,
        _ cursor: inout Double, _ pass: LayoutPass
    ) {
        var aside = 0
        while aside < line.asides.count, line.asides[aside].before < range.lowerBound { aside += 1 }
        for i in range {
            while aside < line.asides.count, line.asides[aside].before == i {
                placeAside(line.asides[aside].node, block, &reach, pass)
                aside += 1
            }
            let child = line.items[i].node
            let answer = line.items[i].answer
            var origin: Extent
            if whole {
                origin = line.items[i].origin
            } else {
                line.items[i].reach = reach
                line.items[i].cursor = cursor
                let free = content[!row] - sum(answer.size[!row], line.items[i].margin[!row])
                origin = Extent()
                origin[row] = coordinate(cursor + line.items[i].marginStart[row])
                origin[!row] = coordinate(
                    line.items[i].marginStart[!row] + line.items[i].align.offset(free))
                cursor = coordinate(cursor + sum(answer.size[row], line.items[i].margin[row]) + gap)
            }
            origin.width = coordinate(origin.width + start.width)
            origin.height = coordinate(origin.height + start.height)
            if line.items[i].hasOffsets { shift(&origin, child, content) }
            let frame = Placed(
                x: origin.width, y: origin.height, width: answer.size.width,
                height: answer.size.height)
            let visibility = pass.visibility(line.items[i].visibility)
            if line.items[i].isLeaf {
                if line.items[i].unplaced {
                    // Keep the final answer apart from provisional ones.
                    store(child, line.items[i].offer, answer, placed: true, query: false)
                }
            } else {
                let isStatic = line.items[i].isStatic
                if isStatic { inherit(child, block, frame) }
                if prepare(child, visibility) || isStatic || line.items[i].unplaced {
                    _ = evaluate(child, line.items[i].offer, pass.inside(visibility))
                    if deep.isPending { return }
                }
            }
            line.items[i].unplaced = false
            let overflow = publish(child, frame, answer, visibility)
            reach.include(frame, line.items[i].propagates ? overflow : LayoutInsets())
        }
    }
}
