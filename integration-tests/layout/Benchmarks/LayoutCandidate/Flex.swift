/// A child's contribution to its container's line. It outlives the
/// evaluation, so an edit reads only the items it reached.
struct Item: BitwiseCopyable {
    var node: Int32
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
    var visibility = Visibility.visible
    var align = Alignment.start
    var compression: Int16 = 0
    var hugging: Int16 = 0
    var grow = 0.0
    var shrink = 0.0
    var margin = Extent()
    var marginStart = Extent()
    // Main lengths before sharing.
    var basis = 0.0
    var lower = 0.0
    var upper = 0.0
    var preferred = 0.0
    /// The answer to the first offer.
    var probed = Metrics()
    // The line's sharing.
    var target = 0.0
    var factor = 0.0
    var weight = 0.0
    var violation = 0.0
    /// The current offer, the choices it was made for and its answers with
    /// and without stretching.
    var offer = Offer()
    var offeredMain = Double.absent
    var offeredCross = Double.absent
    var shared = Metrics()
    var answer = Metrics()
    // The line's running totals before this item.
    var used = 0.0
    var cross = 0.0
    var cursor = 0.0
    var reach = Reach()
    /// Position in the content box, for lines placed as a whole.
    var origin = Extent()

    @inline(always) mutating func make(_ next: Offer) {
        if !next.asks(offer) { unplaced = true }
        offer = next
    }
}

/// The space that items aligned by their baselines need around them.
struct Baselines: BitwiseCopyable {
    private var first = 0.0
    private var last = 0.0
    private var afterFirst = 0.0
    private var afterLast = 0.0

    mutating func include(_ item: Item) {
        let size = item.shared.size
        let end = item.margin.height - item.marginStart.height
        switch item.align {
        case .firstBaseline:
            let baseline = item.shared.first.or(size.height)
            first = max(first, sum(item.marginStart.height, baseline))
            afterFirst = max(afterFirst, sum(end, size.height - baseline))
        case .lastBaseline:
            let baseline = item.shared.last.or(size.height)
            last = max(last, sum(end, size.height - baseline))
            afterLast = max(afterLast, sum(item.marginStart.height, baseline))
        default: break
        }
    }
    var height: Double { max(sum(first, afterFirst), sum(last, afterLast)) }
    func offset(_ item: Item, _ height: Double) -> Double {
        let own = item.answer.size.height
        return item.align == .firstBaseline
            ? first - item.answer.first.or(own) : height - last - item.answer.last.or(own)
    }
}

/// One row or column of a container's items.
struct Run: BitwiseCopyable {
    var start: Int
    var end: Int
    var cross = 0.0
    var baselines = Baselines()
}

struct Line: ~Copyable {
    var items = UniqueArray<Item>()
    /// Children outside the flow, with the item each one precedes.
    var asides = UniqueArray<(node: Int32, before: Int32)>()
    var runs = UniqueArray<Run>()
    /// Whether the items match the container's children.
    var built = false
    /// Whether the items answer `inner`, or an offer that differs only
    /// where no item reads it, under the current style.
    var valid = false
    private var staleFrom = Int.max
    private var staleThrough = -1
    private var inner = Offer()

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
    /// The first item whose position may differ from its published one.
    var movedFrom = 0
    var hidden = false
    var reach = Reach()
    var overflow = Insets()

    /// Returns whether the container must forget its answers too. A child
    /// already marked had nothing read since, and neither had its ancestors.
    mutating func invalidate(_ ordinal: Int) -> Bool {
        guard built else { return true }
        guard ordinal >= 0 else {
            movedFrom = 0
            return true
        }
        if items[ordinal].stale, items[ordinal].unplaced { return false }
        items[ordinal].stale = true
        items[ordinal].unplaced = true
        staleFrom = min(staleFrom, ordinal)
        staleThrough = max(staleThrough, ordinal)
        return true
    }

    /// The items to read again for this content offer.
    mutating func prepare(_ inner: Offer, _ row: Bool) -> Range<Int> {
        defer {
            staleFrom = .max
            staleThrough = -1
            self.inner = inner
        }
        guard valid else {
            for i in items.indices { items[i].stale = true }
            valid = true
            independent = false
            alignsBaselines = false
            hasStatic = false
            hasOffsets = false
            return 0..<items.count
        }
        if inner != self.inner {
            // The intrinsic questions reach every child.
            let old = self.inner
            let asksContent =
                min(inner.width.space, old.width.space) <= Axis.minContent
                || min(inner.height.space, old.height.space) <= Axis.minContent
            let main = inner[row] != old[row]
            let cross = inner[!row] != old[!row]
            for i in items.indices
            where asksContent || (main && items[i].readsMain) || (cross && items[i].readsCross) {
                items[i].stale = true
                staleFrom = min(staleFrom, i)
                staleThrough = max(staleThrough, i)
            }
        }
        return staleFrom > staleThrough ? 0..<0 : staleFrom..<(staleThrough + 1)
    }
}

struct Pass {
    /// Place descendants as well as answering.
    var places: Bool
    /// The question came from outside layout and may not displace answers
    /// that layout will ask for again.
    var query: Bool
    /// The offer is the one layout will commit, not a step towards it.
    var final: Bool
    /// An ancestor hides everything below it.
    var hidden: Bool
    let host: LayoutHost

    @inline(always) func visibility(_ own: Visibility) -> Visibility {
        hidden && own == .visible ? .hidden : own
    }
    @inline(always) func inside(_ visibility: Visibility) -> Pass {
        var pass = self
        pass.hidden = visibility == .hidden
        return pass
    }
}

extension Tree {
    mutating func layout(width: Double, height: Double, host: LayoutHost) {
        if styles[0].visibility == .excluded {
            exclude(0)
            return
        }
        let tight = Offer(
            width: Axis(minimum: width, space: width), height: Axis(minimum: height, space: height))
        let offer = styles[0].resolve(tight, base: Extent(width: .absent, height: .absent))
        let visibility = styles[0].visibility
        prepare(0, visibility)
        let pass = Pass(places: true, query: false, final: true, hidden: false, host: host)
        let metrics = evaluate(0, offer, pass.inside(visibility))
        _ = publish(
            0, Frame(x: 0, y: 0, width: metrics.size.width, height: metrics.size.height), metrics,
            visibility)
    }

    mutating func evaluate(_ node: Int, _ offer: Offer, _ pass: Pass) -> Metrics {
        let isLeaf = links[node].kind == .leaf
        var offer = offer
        if isLeaf {
            // Content sees the same open bounds for both questions.
            if offer.width.space == Axis.maxContent { offer.width.space = Axis.unbounded }
            if offer.height.space == Axis.maxContent { offer.height.space = Axis.unbounded }
        }
        if let size = caches[node].lookup(offer, placed: pass.places && !isLeaf) { return size }
        let size =
            switch links[node].kind {
            case .line: flex(node, offer, pass)
            case .leaf: leaf(node, offer, pass.host)
            case .custom: custom(node, offer, pass)
            }
        caches[node].store(
            offer, size, placed: isLeaf ? pass.final : pass.places, query: pass.query)
        return size
    }

    private mutating func leaf(_ node: Int, _ offer: Offer, _ host: LayoutHost) -> Metrics {
        let edges = styles[node].edges
        let view = views[node]
        // Even a tight offer runs the callback: a view may depend on
        // seeing its final size.
        if edges == Insets() { return host.call(view, &self, Bounds(offer)) }
        return outer(host.call(view, &self, Bounds(offer.inset(edges.total))), edges, offer)
    }

    /// A content answer with the box's insets around it.
    @inline(always)
    private func outer(_ content: Metrics, _ edges: Insets, _ offer: Offer) -> Metrics {
        let insets = edges.total
        return Metrics(
            offer.constrain(
                Extent(
                    width: sum(content.size.width, insets.width),
                    height: sum(content.size.height, insets.height))),
            first: content.first.present ? sum(edges.top, content.first) : .absent,
            last: content.last.present ? sum(edges.top, content.last) : .absent)
    }

    private mutating func flex(_ node: Int, _ offer: Offer, _ pass: Pass) -> Metrics {
        let row = styles[node].row
        let edges = styles[node].edges
        let gap = extent(row ? styles[node].columnGap : styles[node].rowGap)
        let wraps = styles[node].wrap != .none
        let sharing = styles[node].sharing
        let inner = offer.inset(edges.total)

        // Hold the line outside the tree: a nested query of this container
        // resolves a line of its own instead of sharing a half-built one.
        let slot = Int(links[node].line)
        var line = Line()
        swap(&line, &lines[slot])
        defer { swap(&line, &lines[slot]) }
        if !line.built { build(node, &line) }
        let stale = line.prepare(inner, row)
        if !stale.isEmpty {
            let align = styles[node].alignItems
            var reread = 0
            for i in stale where line.items[i].stale {
                read(&line.items[i], inner, row, align, wraps: wraps, sharing, pass)
                if line.items[i].align.isBaseline { line.alignsBaselines = true }
                if line.items[i].isStatic { line.hasStatic = true }
                if line.items[i].hasOffsets { line.hasOffsets = true }
                reread += 1
            }
            pass.host.count(items: reread)
        }
        pass.host.count(lines: 1)

        var content = Extent()
        let alignsBaselines = row && line.alignsBaselines
        if !wraps, sharing == .flexible, !alignsBaselines {
            content = single(
                &line, inner, gap, row, from: stale.isEmpty ? nil : stale.lowerBound, pass)
        } else {
            let crossGap = extent(row ? styles[node].rowGap : styles[node].columnGap)
            content = general(
                &line, inner, gap, crossGap, row, wraps: wraps, sharing,
                fills: styles[node].alignContent == .stretch, pass)
            line.independent = false
            line.crossSize = .absent
            line.movedFrom = 0
        }

        // A line that only runs forward is placed while it is published.
        // Baselines need every position to answer a size question too.
        let whole =
            wraps || sharing != .flexible || alignsBaselines || line.hasBaselines || rightToLeft
            || styles[node].reverse || styles[node].justify != .start
        var first = Double.absent
        var last = Double.absent
        if whole, pass.places || line.hasBaselines {
            arrange(node, &line, content, gap, row)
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
            place(node, &line, content, metrics.size, edges.start, gap, row, whole: whole, pass)
        }
        return metrics
    }

    private mutating func build(_ node: Int, _ line: inout Line) {
        line.movedFrom = 0
        line.items.removeAll()
        line.asides.removeAll()
        line.items.reserveCapacity(links[node].children.count)
        for i in links[node].children.indices {
            let child = links[node].children[i]
            if styles[Int(child)].inFlow {
                links[Int(child)].ordinal = Int32(line.items.count)
                line.items.append(Item(node: child))
            } else {
                links[Int(child)].ordinal = -1
                line.asides.append((child, Int32(line.items.count)))
            }
        }
        line.built = true
        line.valid = false
    }

    // MARK: Offers

    /// The offer a child gets, with its share of the line if it has one.
    private func offer(
        _ item: Item, _ inner: Offer, _ row: Bool, share: Double, wraps: Bool
    ) -> Offer {
        let node = Int(item.node)
        let base = Extent(width: inner.width.definite, height: inner.height.definite)
        // An intrinsic basis replaces the preferred main length.
        let intrinsic = styles[node].basis.intrinsic
        let width = row && intrinsic != nil ? styles[node].basis : styles[node].width
        let height = !row && intrinsic != nil ? styles[node].basis : styles[node].height
        var offer = Offer(
            width: inner.width.child(
                main: row, margin: item.margin.width,
                sized: width.intrinsic != nil || width.resolve(base.width).present),
            height: inner.height.child(
                main: !row, margin: item.margin.height,
                sized: height.intrinsic != nil || height.resolve(base.height).present))
        // A line fills a definite cross axis, so nested containers see
        // their final offer before they measure anything.
        if !wraps, item.stretches, base[!row].present {
            offer[!row] = Axis(definite: extent(base[!row] - item.margin[!row]))
        }
        if share.present {
            offer[row] = Axis(definite: extent(share))
        } else if let intrinsic {
            offer[row] = Axis(space: intrinsic)
        } else {
            let basis = styles[node].basis.resolve(base[row])
            if basis.present { offer[row] = Axis(definite: basis) }
        }
        return styles[node].resolve(offer, base: base, width: width, height: height)
    }

    /// Ask a child for its size without placing it. Placement follows in
    /// the parent's order.
    @inline(always)
    private mutating func ask(_ item: Item, _ pass: Pass, final: Bool) -> Metrics {
        evaluate(
            Int(item.node), item.offer,
            Pass(
                places: false, query: pass.query, final: pass.final && final, hidden: false,
                host: pass.host))
    }

    /// Read one child's style and, unless sharing will decide it, its size.
    private mutating func read(
        _ item: inout Item, _ inner: Offer, _ row: Bool, _ align: Alignment, wraps: Bool,
        _ sharing: Sharing, _ pass: Pass
    ) {
        let node = Int(item.node)
        let base = inner[row].definite
        item.stale = false
        item.isLeaf = links[node].kind == .leaf
        item.align = styles[node].alignSelf ?? align
        item.stretches =
            item.align == .stretch && (row ? styles[node].height : styles[node].width).isAuto
        item.hasOffsets = styles[node].position == .relative && !styles[node].offsets.isEmpty
        item.isStatic = styles[node].position == .static
        item.propagates = styles[node].propagatesOverflow
        item.visibility = styles[node].visibility
        item.grow = styles[node].grow
        item.shrink = styles[node].shrink
        item.compression = styles[node].compression
        item.hugging = styles[node].hugging
        item.margin = styles[node].margin.total
        item.marginStart = styles[node].margin.start
        item.lower = (row ? styles[node].minWidth : styles[node].minHeight).resolve(base).or(0)
        item.upper = (row ? styles[node].maxWidth : styles[node].maxHeight).resolve(base)
            .or(.greatestFiniteMagnitude)
        let dimension = row ? styles[node].width : styles[node].height
        let across = row ? styles[node].height : styles[node].width
        item.readsMain =
            dimension.isFraction || styles[node].basis.isFraction
            || (row ? styles[node].minWidth : styles[node].minHeight).isFraction
            || (row ? styles[node].maxWidth : styles[node].maxHeight).isFraction
        item.readsCross =
            across.isAuto || across.isFraction
            || (row ? styles[node].minHeight : styles[node].minWidth).isFraction
            || (row ? styles[node].maxHeight : styles[node].maxWidth).isFraction
        let intrinsic = styles[node].basis.intrinsic != nil
        // An unresolved fraction falls back to the preferred size.
        var basis = intrinsic ? .absent : styles[node].basis.resolve(base)
        item.deferred =
            (item.grow > 0 || item.shrink > 0)
            && (styles[node].basis.isAuto ? dimension.resolve(base).present : basis.present)
        if !basis.present, !intrinsic { basis = dimension.resolve(base) }
        item.offeredMain = .absent
        item.offeredCross = .absent
        item.sized = !item.deferred
        if !item.deferred {
            item.make(offer(item, inner, row, share: .absent, wraps: wraps))
            let shares =
                sharing == .equal || sharing == .proportional || item.grow > 0
                || (item.shrink > 0
                    && (inner[row].limit.present || inner[row].space == Axis.minContent))
            item.probed = ask(
                item, pass,
                final: !shares && (!item.stretches || (!wraps && inner[!row].fixed >= 0)))
            item.shared = item.probed
            item.answer = item.probed
        }
        item.basis = basis.or(item.probed.size[row])
        item.preferred = max(item.lower, min(item.upper, item.basis))
    }

    /// Offer a child its share of the line, unless it already has it.
    private mutating func offerShare(
        _ item: inout Item, _ inner: Offer, _ row: Bool, wraps: Bool, _ pass: Pass
    ) {
        let main: Double =
            !item.deferred && item.target == item.probed.size[row] ? .absent : item.target
        if item.sized, main.matches(item.offeredMain) { return }
        item.make(offer(item, inner, row, share: main, wraps: wraps))
        item.offeredMain = main
        item.offeredCross = .absent
        item.sized = true
        item.shared =
            main.present
            ? ask(item, pass, final: !item.stretches || (!wraps && inner[!row].fixed >= 0))
            : item.probed
        item.answer = item.shared
    }

    /// Offer the line's resolved cross size to a child that fills it.
    private mutating func stretch(
        _ item: inout Item, _ cross: Double, _ inner: Offer, _ row: Bool, wraps: Bool, _ pass: Pass
    ) {
        if item.offeredCross == cross { return }
        let node = Int(item.node)
        let intrinsic = styles[node].basis.intrinsic != nil
        var next =
            item.offeredCross.present
            ? offer(item, inner, row, share: item.offeredMain, wraps: wraps) : item.offer
        next[!row] = Axis(definite: extent(cross - item.margin[!row]))
        // Percentages on the main axis were consumed by the first offer.
        var base = Extent(width: .absent, height: .absent)
        base[!row] = inner[!row].definite
        next = styles[node].resolve(
            next, base: base, width: row && intrinsic ? styles[node].basis : styles[node].width,
            height: !row && intrinsic ? styles[node].basis : styles[node].height)
        let same = next == item.offer
        // The memo names the offer in place, even when nothing changed.
        item.offeredCross = cross
        if same { return }
        item.make(next)
        item.answer = ask(item, pass, final: true)
    }

    // MARK: Lines

    /// One line whose items share by flexibility, resumed at the first item
    /// read again.
    private mutating func single(
        _ line: inout Line, _ inner: Offer, _ gap: Double, _ row: Bool, from stale: Int?,
        _ pass: Pass
    ) -> Extent {
        let count = line.items.count
        var from = line.independent ? min(stale ?? count, count) : 0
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

        var cross = from == 0 ? 0 : from == count ? line.cross : line.items[from].cross
        for i in from..<count {
            line.items[i].cross = cross
            offerShare(&line.items[i], inner, row, wraps: false, pass)
            if line.items[i].shared.hasBaseline { line.hasBaselines = true }
            cross = max(cross, sum(line.items[i].shared.size[!row], line.items[i].margin[!row]))
        }
        line.cross = cross
        let crossSize = inner[!row].constrain(cross)
        if crossSize != line.crossSize { from = 0 }
        line.crossSize = crossSize
        let shifts = line.hasOffsets && mainSize != line.mainSize
        line.mainSize = mainSize
        line.movedFrom = shifts ? 0 : min(line.movedFrom, from)
        if inner[!row].fixed < 0 {
            for i in from..<count where line.items[i].stretches {
                stretch(&line.items[i], crossSize, inner, row, wraps: false, pass)
                if line.items[i].answer.hasBaseline { line.hasBaselines = true }
            }
        }
        line.runs.removeAll()
        line.runs.append(Run(start: 0, end: count, cross: crossSize))
        var content = Extent()
        content[row] = mainSize
        content[!row] = crossSize
        return content
    }

    /// Wrapped lines, baseline alignment and the fixed ways of sharing.
    private mutating func general(
        _ line: inout Line, _ inner: Offer, _ gap: Double, _ crossGap: Double, _ row: Bool,
        wraps: Bool, _ sharing: Sharing, fills: Bool, _ pass: Pass
    ) -> Extent {
        let count = line.items.count
        let limit =
            inner[row].space == Axis.minContent
            ? 0 : inner[row].limit.or(.greatestFiniteMagnitude)
        line.runs.removeAll()
        line.hasBaselines = false
        var start = 0
        var longest = 0.0
        var used = 0.0
        for i in 0..<count {
            let outer = sum(line.items[i].preferred, line.items[i].margin[row])
            if wraps, i > start, sum(sum(used, gap), outer) > limit {
                line.runs.append(Run(start: start, end: i))
                longest = max(longest, used)
                start = i
                used = 0
            }
            used = sum(sum(used, i == start ? 0 : gap), outer)
            line.items[i].target = line.items[i].preferred
        }
        if start < count { line.runs.append(Run(start: start, end: count)) }
        let mainSize = inner[row].constrain(max(used, longest))

        for l in line.runs.indices {
            let range = line.runs[l].start..<line.runs[l].end
            let gaps = sharing == .equalSpacing ? 0 : coordinate(Double(range.count - 1) * gap)
            if sharing == .equal || sharing == .proportional {
                var target = mainSize - gaps
                var total = 0.0
                for i in range {
                    target = coordinate(target - line.items[i].margin[row])
                    total = sum(total, line.items[i].target)
                }
                for i in range {
                    let part =
                        sharing == .equal
                        ? 1 / Double(range.count) : total == 0 ? 0 : line.items[i].target / total
                    line.items[i].target = max(
                        line.items[i].lower, min(line.items[i].upper, max(0, target) * part))
                }
            } else {
                share(&line.items, range, mainSize - gaps, row, grows: sharing == .flexible)
            }
        }

        var total = 0.0
        for l in line.runs.indices {
            var run = line.runs[l]
            for i in run.start..<run.end {
                offerShare(&line.items[i], inner, row, wraps: wraps, pass)
                run.cross = max(
                    run.cross, sum(line.items[i].shared.size[!row], line.items[i].margin[!row]))
                if row { run.baselines.include(line.items[i]) }
            }
            run.cross = max(run.cross, run.baselines.height)
            total = sum(sum(total, l == 0 ? 0 : crossGap), run.cross)
            line.runs[l] = run
        }
        let crossSize = inner[!row].constrain(total)
        let extra = max(0, crossSize - total) / Double(max(1, line.runs.count))
        for l in line.runs.indices {
            if !wraps {
                line.runs[l].cross = crossSize
            } else if fills {
                line.runs[l].cross = sum(line.runs[l].cross, extra)
            }
            let run = line.runs[l]
            for i in run.start..<run.end {
                if line.items[i].stretches, wraps || inner[!row].fixed < 0 {
                    stretch(&line.items[i], run.cross, inner, row, wraps: wraps, pass)
                }
                if line.items[i].answer.hasBaseline { line.hasBaselines = true }
            }
        }
        var content = Extent()
        content[row] = mainSize
        content[!row] = crossSize
        return content
    }

    /// Give every item its preferred length, then share what the line has
    /// left or lacks, one priority at a time. A higher priority takes part
    /// only once every lower one has reached its limits.
    private func share(
        _ items: inout UniqueArray<Item>, _ range: Range<Int>, _ available: Double, _ row: Bool,
        grows: Bool = true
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
        var lowest = Int16.max
        var highest = Int16.min
        for i in range where (growing ? items[i].grow : items[i].shrink) > 0 {
            let priority = growing ? items[i].hugging : items[i].compression
            lowest = min(lowest, priority)
            highest = max(highest, priority)
        }
        // No item takes part, or all of them do at once.
        if lowest > highest { return }
        while true {
            share(&items, range, target, growing: growing, priority: lowest)
            if lowest == highest { return }
            var next = highest
            for i in range where (growing ? items[i].grow : items[i].shrink) > 0 {
                let priority = growing ? items[i].hugging : items[i].compression
                if priority == lowest,
                    items[i].target != (growing ? items[i].upper : items[i].lower)
                {
                    return
                }
                if priority > lowest { next = min(next, priority) }
            }
            lowest = next
        }
    }

    /// Share among one priority's items, fixing those that reach a limit
    /// and sharing again among the rest.
    private func share(
        _ items: inout UniqueArray<Item>, _ range: Range<Int>, _ target: Double, growing: Bool,
        priority: Int16
    ) {
        var remaining = target
        var total = 0.0
        var factors = 0.0
        var active = 0
        for i in range {
            let basis = items[i].basis
            let fixed =
                (growing ? items[i].hugging : items[i].compression) != priority
                || (growing ? basis > items[i].target : basis < items[i].target)
            let factor = fixed ? 0 : extent(growing ? items[i].grow : items[i].shrink)
            items[i].factor = factor
            items[i].weight = growing ? factor : coordinate(factor * basis)
            if factor == 0 {
                remaining = coordinate(remaining - items[i].target)
            } else {
                factors = sum(factors, factor)
                total = sum(total, items[i].weight)
                remaining = coordinate(remaining - basis)
                active += 1
            }
        }
        let initial = remaining
        while active > 0 {
            if factors < 1, abs(initial * factors) < abs(remaining) {
                remaining = initial * factors
            }
            var correction = 0.0
            for i in range where items[i].factor != 0 {
                let share = total > 0 ? remaining * (items[i].weight / total) : 0
                let raw = coordinate(items[i].basis + share)
                let bounded = max(items[i].lower, min(items[i].upper, raw))
                items[i].target = bounded
                items[i].violation = bounded - raw
                correction = coordinate(correction + (bounded - raw))
            }
            if correction == 0 { return }
            remaining = target
            total = 0
            factors = 0
            for i in range {
                if items[i].factor != 0 {
                    let stays = correction > 0 ? items[i].violation <= 0 : items[i].violation >= 0
                    if stays {
                        remaining = coordinate(remaining - items[i].basis)
                        factors = sum(factors, items[i].factor)
                        total = sum(total, items[i].weight)
                        continue
                    }
                    items[i].factor = 0
                    active -= 1
                }
                remaining = coordinate(remaining - items[i].target)
            }
        }
    }

    // MARK: Placement

    /// Position every item in the content box.
    private func arrange(
        _ node: Int, _ line: inout Line, _ content: Extent, _ mainGap: Double, _ row: Bool
    ) {
        let crossGap = extent(row ? styles[node].rowGap : styles[node].columnGap)
        let equalSpacing = styles[node].sharing == .equalSpacing
        let gap = equalSpacing ? 0 : mainGap
        let justify = equalSpacing ? .spaceBetween : styles[node].justify
        let reverseMain = styles[node].reverse != (row && rightToLeft)
        let reverseCross = (styles[node].wrap == .reverse) != (!row && rightToLeft)
        let count = line.runs.count
        var total = 0.0
        for l in line.runs.indices { total = sum(total, line.runs[l].cross) }
        total += Double(max(0, count - 1)) * crossGap
        var (cross, between) = styles[node].alignContent.place(
            content[!row] - coordinate(total), count)
        for l in line.runs.indices {
            let run = line.runs[l]
            var used = 0.0
            if justify != .start {
                used = coordinate(Double(run.end - run.start - 1) * gap)
                for i in run.start..<run.end {
                    used = sum(
                        used, sum(line.items[i].answer.size[row], line.items[i].margin[row]))
                }
            }
            var (cursor, spacing) = justify.place(content[row] - used, run.end - run.start)
            let start = reverseCross ? content[!row] - cross - run.cross : cross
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
                        ? run.baselines.offset(item, run.cross) : item.marginStart.height + offset
                    origin.height = coordinate(start + y)
                } else {
                    origin.width = coordinate(start + item.marginStart.width + offset)
                }
                line.items[i].origin = origin
                cursor = coordinate(cursor + outer + gap + spacing)
            }
            cross = coordinate(cross + run.cross + crossGap + between)
        }
    }

    private mutating func place(
        _ node: Int, _ line: inout Line, _ content: Extent, _ size: Extent, _ start: Extent,
        _ gap: Double, _ row: Bool, whole: Bool, _ pass: Pass
    ) {
        let count = line.items.count
        var from = min(line.movedFrom, count)
        // Positions, visibility or blocks before the edit may differ too.
        if whole || line.hidden != pass.hidden || line.hasStatic || !line.asides.isEmpty {
            from = 0
        }
        line.movedFrom = .max
        line.hidden = pass.hidden
        let block =
            line.hasStatic || !line.asides.isEmpty ? containingBlock(node, size) : Frame.zero
        var reach = from == 0 ? Reach() : from == count ? line.reach : line.items[from].reach
        var cursor = from > 0 && from < count ? line.items[from].cursor : 0
        var aside = 0
        for i in from..<count {
            while aside < line.asides.count, line.asides[aside].before == i {
                placeAside(Int(line.asides[aside].node), block, &reach, pass)
                aside += 1
            }
            line.items[i].reach = reach
            line.items[i].cursor = cursor
            let child = Int(line.items[i].node)
            let answer = line.items[i].answer
            var origin: Extent
            if whole {
                origin = line.items[i].origin
            } else {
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
            let frame = Frame(
                x: origin.width, y: origin.height, width: answer.size.width,
                height: answer.size.height)
            let visibility = pass.visibility(line.items[i].visibility)
            if !line.items[i].isLeaf {
                if line.items[i].isStatic { inherit(child, block, frame) }
                if prepare(child, visibility) { line.items[i].unplaced = true }
            }
            if line.items[i].unplaced || (line.items[i].isStatic && !line.items[i].isLeaf) {
                line.items[i].unplaced = false
                if line.items[i].isLeaf {
                    // Keep the final answer apart from provisional ones.
                    caches[child].store(line.items[i].offer, answer, placed: true, query: false)
                } else {
                    _ = evaluate(child, line.items[i].offer, pass.inside(visibility))
                }
            }
            let overflow = publish(child, frame, answer, visibility)
            reach.include(frame, line.items[i].propagates ? overflow : Insets())
        }
        while aside < line.asides.count {
            placeAside(Int(line.asides[aside].node), block, &reach, pass)
            aside += 1
        }
        line.reach = reach
        line.overflow = reach.overflow(size)
    }

    private func shift(_ origin: inout Extent, _ child: Int, _ content: Extent) {
        let left = styles[child].offsets.left.offset(content.width)
        let right = styles[child].offsets.right.offset(content.width)
        let top = styles[child].offsets.top.offset(content.height)
        let bottom = styles[child].offsets.bottom.offset(content.height)
        let x = rightToLeft ? -right.or(-left.or(0)) : left.or(-right.or(0))
        let y = top.or(-bottom.or(0))
        origin.width = coordinate(origin.width + x)
        origin.height = coordinate(origin.height + y)
    }

    /// The box that absolute children of this container are placed against,
    /// in the container's coordinates.
    private func containingBlock(_ node: Int, _ size: Extent) -> Frame {
        if styles[node].position == .static, let inherited = blocks[node] { return inherited }
        let border = styles[node].border
        return Frame(
            x: border.left, y: border.top, width: extent(size.width - border.total.width),
            height: extent(size.height - border.total.height))
    }

    private mutating func inherit(_ child: Int, _ block: Frame, _ frame: Frame) {
        let inherited = Frame(
            x: coordinate(block.x - frame.x), y: coordinate(block.y - frame.y), width: block.width,
            height: block.height)
        if blocks[child] == inherited { return }
        blocks[child] = inherited
        caches[child].unplace()
    }

    private mutating func placeAside(
        _ child: Int, _ block: Frame, _ reach: inout Reach, _ pass: Pass
    ) {
        if styles[child].visibility == .excluded {
            exclude(child)
            return
        }
        let offsets = styles[child].offsets
        let left = offsets.left.offset(block.width)
        let right = offsets.right.offset(block.width)
        let top = offsets.top.offset(block.height)
        let bottom = offsets.bottom.offset(block.height)
        let margin = styles[child].margin
        let width = max(
            0, coordinate(block.width - left.or(0) - right.or(0) - margin.total.width))
        let height = max(
            0, coordinate(block.height - top.or(0) - bottom.or(0) - margin.total.height))
        let fillsWidth = styles[child].width.isAuto
        let fillsHeight = styles[child].height.isAuto
        let offer = styles[child].resolve(
            Offer(
                width: Axis(
                    space: fillsWidth ? width : Axis.unbounded,
                    definite: fillsWidth && left.present && right.present ? width : .absent),
                height: Axis(
                    space: fillsHeight ? height : Axis.unbounded,
                    definite: fillsHeight && top.present && bottom.present ? height : .absent)),
            base: Extent(width: block.width, height: block.height))
        let visibility = pass.visibility(styles[child].visibility)
        prepare(child, visibility)
        let answer = evaluate(child, offer, pass.inside(visibility))
        let size = answer.size
        let fromRight =
            rightToLeft ? right.present || !left.present : right.present && !left.present
        let x =
            fromRight
            ? block.width - right.or(0) - margin.right - size.width : left.or(0) + margin.left
        let y =
            !top.present && bottom.present
            ? block.height - bottom.or(0) - margin.bottom - size.height : top.or(0) + margin.top
        let frame = Frame(
            x: coordinate(block.x + x), y: coordinate(block.y + y), width: size.width,
            height: size.height)
        let overflow = publish(child, frame, answer, visibility)
        reach.include(frame, styles[child].propagatesOverflow ? overflow : Insets())
    }

    // MARK: Publication

    /// Make a container place its children again when they inherit a
    /// different visibility. Returns whether it must.
    @discardableResult
    mutating func prepare(_ node: Int, _ visibility: Visibility) -> Bool {
        let index = Int(links[node].details)
        let old = index < 0 ? Visibility.visible : details[index].visibility
        if old == visibility || links[node].kind == .leaf { return false }
        caches[node].unplace()
        return true
    }

    /// Publish a node after its descendants and return its overflow.
    @inline(always)
    mutating func publish(
        _ node: Int, _ frame: Frame, _ metrics: Metrics, _ visibility: Visibility
    ) -> Insets {
        let overflow = links[node].line < 0 ? Insets() : lines[Int(links[node].line)].overflow
        var changes = frames[node] != frame
        if changes { frames[node] = frame }
        links[node].excluded = false
        if links[node].details >= 0 || visibility != .visible || metrics.hasBaseline
            || overflow != Insets() || styles[node].hasEdges
        {
            let next = Details(
                visibility: visibility, contentInsets: styles[node].edges, overflow: overflow,
                firstBaseline: metrics.first, lastBaseline: metrics.last)
            if publish(node, next) { changes = true }
        }
        if changes { changed.append(Int32(node)) }
        return overflow
    }

    private mutating func publish(_ node: Int, _ next: Details) -> Bool {
        let index = Int(links[node].details)
        if index < 0 {
            if next.matches(Details()) { return false }
            links[node].details = Int32(details.count)
            details.append(next)
            return true
        }
        if details[index].matches(next) { return false }
        details[index] = next
        return true
    }

    /// Publish a whole subtree as excluded, with empty frames.
    mutating func exclude(_ node: Int) {
        if links[node].excluded { return }
        if links[node].line >= 0 {
            // Publish everything again when the subtree returns.
            lines[Int(links[node].line)].built = false
            lines[Int(links[node].line)].overflow = Insets()
            caches[node].unplace()
        }
        for i in links[node].children.indices { exclude(Int(links[node].children[i])) }
        links[node].excluded = true
        var changes = frames[node] != .zero
        frames[node] = .zero
        if publish(node, Details(visibility: .excluded)) { changes = true }
        if changes { changed.append(Int32(node)) }
    }
}
