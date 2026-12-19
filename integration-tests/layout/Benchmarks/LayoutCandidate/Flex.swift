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
    var probed = Extent()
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
    var shared = Extent()
    var size = Extent()
    // The line's running totals before this item.
    var used = 0.0
    var cross = 0.0
    var cursor = 0.0

    @inline(always) mutating func make(_ next: Offer) {
        if !next.asks(offer) { unplaced = true }
        offer = next
    }
}

struct Line: ~Copyable {
    var items = UniqueArray<Item>()
    /// Whether the items match the container's children.
    var built = false
    /// Whether the items answer `inner` under the current style.
    var valid = false
    private var staleFrom = Int.max
    private var staleThrough = -1
    private var inner = Offer()

    /// No item gains or loses space to another, so the totals before an
    /// edit still hold after it.
    var independent = false
    var grows = false
    var shrinks = false
    var used = 0.0
    var cross = 0.0
    var crossSize = Double.absent
    /// The first item whose position may differ from its published one.
    var movedFrom = 0

    /// Returns whether the container must forget its answers too. A child
    /// already marked had nothing read since, and neither had its ancestors.
    mutating func invalidate(_ ordinal: Int) -> Bool {
        guard built else { return true }
        if items[ordinal].stale, items[ordinal].unplaced { return false }
        items[ordinal].stale = true
        items[ordinal].unplaced = true
        staleFrom = min(staleFrom, ordinal)
        staleThrough = max(staleThrough, ordinal)
        return true
    }

    /// The items to read again for this content offer.
    mutating func prepare(_ inner: Offer) -> Range<Int> {
        let range = staleFrom > staleThrough ? 0..<0 : staleFrom..<(staleThrough + 1)
        staleFrom = .max
        staleThrough = -1
        if valid, inner == self.inner { return range }
        self.inner = inner
        for i in items.indices { items[i].stale = true }
        valid = true
        independent = false
        return 0..<items.count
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
    let host: LayoutHost
}

extension Tree {
    mutating func layout(width: Double, height: Double, host: LayoutHost) {
        let tight = Offer(
            width: Axis(minimum: width, space: width), height: Axis(minimum: height, space: height))
        let offer = styles[0].resolve(tight, base: Extent(width: .absent, height: .absent))
        let frame = Frame(x: 0, y: 0, width: width, height: height)
        if frames[0] != frame {
            frames[0] = frame
            changed.append(0)
        }
        _ = evaluate(0, offer, Pass(places: true, query: false, final: true, host: host))
    }

    mutating func evaluate(_ node: Int, _ offer: Offer, _ pass: Pass) -> Extent {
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

    private mutating func leaf(_ node: Int, _ offer: Offer, _ host: LayoutHost) -> Extent {
        let insets = styles[node].insets
        let view = views[node]
        // Even a tight offer runs the callback: a view may depend on
        // seeing its final size.
        if insets == Extent() {
            let bounds = Bounds(offer)
            return bounds.constrain(host.call(view, &self, bounds))
        }
        let bounds = Bounds(offer.inset(insets))
        let content = bounds.constrain(host.call(view, &self, bounds))
        return offer.constrain(
            Extent(
                width: sum(content.width, insets.width), height: sum(content.height, insets.height))
        )
    }

    private mutating func flex(_ node: Int, _ offer: Offer, _ pass: Pass) -> Extent {
        let row = styles[node].row
        let insets = styles[node].insets
        let gap = extent(styles[node].gap)
        let inner = offer.inset(insets)

        // Hold the line outside the tree: a nested query of this container
        // resolves a line of its own instead of sharing a half-built one.
        let slot = Int(links[node].line)
        var line = Line()
        swap(&line, &lines[slot])
        defer { swap(&line, &lines[slot]) }
        if !line.built { build(node, &line) }
        let stale = line.prepare(inner)
        if !stale.isEmpty {
            let align = styles[node].alignItems
            var reread = 0
            for i in stale where line.items[i].stale {
                read(&line.items[i], inner, row, align, pass)
                reread += 1
            }
            pass.host.count(items: reread)
        }
        pass.host.count(lines: 1)

        // Main axis. Resume at the first item read again.
        let count = line.items.count
        var from = line.independent ? min(stale.isEmpty ? count : stale.lowerBound, count) : 0
        if from == 0 {
            line.grows = false
            line.shrinks = false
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
            && (!line.shrinks || used <= mainSize * (1 - 0x1p-40)
                || inner[row].limit.present == false)
        if !line.independent {
            from = 0
            var target = mainSize - coordinate(Double(count - 1) * gap)
            var preferred = 0.0
            for i in line.items.indices {
                target = coordinate(target - line.items[i].margin[row])
                preferred = sum(preferred, line.items[i].preferred)
                line.items[i].target = line.items[i].preferred
            }
            share(&line.items, target, growing: preferred < target)
        }

        // Cross axis.
        var cross = from == 0 ? 0 : from == count ? line.cross : line.items[from].cross
        for i in from..<count {
            line.items[i].cross = cross
            offerShare(&line.items[i], inner, row, pass)
            cross = max(cross, sum(line.items[i].shared[!row], line.items[i].margin[!row]))
        }
        line.cross = cross
        let crossSize = inner[!row].constrain(cross)
        if crossSize != line.crossSize { from = 0 }
        line.crossSize = crossSize
        line.movedFrom = min(line.movedFrom, from)
        if inner[!row].fixed < 0 {
            for i in from..<count where line.items[i].stretches {
                stretch(&line.items[i], crossSize, inner, row, pass)
            }
        }

        var content = Extent()
        content[row] = mainSize
        content[!row] = crossSize
        if pass.places { place(node, &line, content, gap, row, pass) }
        return offer.constrain(
            Extent(
                width: sum(content.width, insets.width), height: sum(content.height, insets.height))
        )
    }

    private func build(_ node: Int, _ line: inout Line) {
        line.movedFrom = 0
        line.items.removeAll()
        line.items.reserveCapacity(links[node].children.count)
        for i in links[node].children.indices {
            line.items.append(Item(node: links[node].children[i]))
        }
        line.built = true
        line.valid = false
    }

    /// The offer a child gets before sharing.
    private func firstOffer(_ item: Item, _ inner: Offer, _ row: Bool) -> Offer {
        let node = Int(item.node)
        let base = Extent(width: inner.width.definite, height: inner.height.definite)
        let width =
            row && styles[node].basis.intrinsic != nil ? styles[node].basis : styles[node].width
        let height =
            !row && styles[node].basis.intrinsic != nil ? styles[node].basis : styles[node].height
        var offer = Offer(
            width: inner.width.child(
                main: row, margin: item.margin.width,
                sized: width.intrinsic != nil || width.resolve(base.width).present),
            height: inner.height.child(
                main: !row, margin: item.margin.height,
                sized: height.intrinsic != nil || height.resolve(base.height).present))
        // A line fills a definite cross axis, so nested containers see
        // their final offer before they measure anything.
        if item.stretches, base[!row].present {
            offer[!row] = Axis(definite: extent(base[!row] - item.margin[!row]))
        }
        let basis = styles[node].basis.resolve(base[row])
        if let mode = styles[node].basis.intrinsic {
            offer[row] = Axis(space: mode)
        } else if basis.present {
            offer[row] = Axis(definite: basis)
        }
        return Offer(
            width: offer.width.resolving(
                width, styles[node].minWidth, styles[node].maxWidth, base: base.width),
            height: offer.height.resolving(
                height, styles[node].minHeight, styles[node].maxHeight, base: base.height))
    }

    /// Ask a child for its size without placing it. Placement follows in
    /// the parent's order.
    @inline(always)
    private mutating func ask(_ item: Item, _ pass: Pass, final: Bool) -> Extent {
        evaluate(
            Int(item.node), item.offer,
            Pass(places: false, query: pass.query, final: pass.final && final, host: pass.host))
    }

    /// Read one child's style and, unless sharing will decide it, its size.
    private mutating func read(
        _ item: inout Item, _ inner: Offer, _ row: Bool, _ align: Alignment, _ pass: Pass
    ) {
        let node = Int(item.node)
        let base = inner[row].definite
        item.stale = false
        item.isLeaf = links[node].kind == .leaf
        item.align = styles[node].alignSelf ?? align
        item.stretches =
            item.align == .stretch && (row ? styles[node].height : styles[node].width).isAuto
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
        let intrinsic = styles[node].basis.intrinsic != nil
        // An unresolved fraction falls back to the preferred size.
        var basis = intrinsic ? .absent : styles[node].basis.resolve(base)
        let basisIsAuto = styles[node].basis.isAuto
        item.deferred =
            (item.grow > 0 || item.shrink > 0)
            && (basisIsAuto ? dimension.resolve(base).present : basis.present)
        if !basis.present, !intrinsic { basis = dimension.resolve(base) }
        item.offeredMain = .absent
        item.offeredCross = .absent
        item.sized = !item.deferred
        if !item.deferred {
            item.make(firstOffer(item, inner, row))
            let sharing =
                item.grow > 0
                || (item.shrink > 0
                    && (inner[row].limit.present || inner[row].space == Axis.minContent))
            item.probed = ask(
                item, pass, final: !sharing && (!item.stretches || inner[!row].fixed >= 0))
            item.shared = item.probed
            item.size = item.probed
        }
        item.basis = basis.or(item.probed[row])
        item.preferred = max(item.lower, min(item.upper, item.basis))
    }

    /// Offer a child its share of the line, unless it already has it.
    private mutating func offerShare(
        _ item: inout Item, _ inner: Offer, _ row: Bool, _ pass: Pass
    ) {
        let main: Double = !item.deferred && item.target == item.probed[row] ? .absent : item.target
        if item.sized, main.matches(item.offeredMain) {
            if inner[!row].fixed >= 0 { item.size = item.shared }
            return
        }
        item.make(sharedOffer(item, main, inner, row))
        item.offeredMain = main
        item.offeredCross = .absent
        item.sized = true
        item.shared =
            main.present
            ? ask(item, pass, final: !item.stretches || inner[!row].fixed >= 0) : item.probed
        item.size = item.shared
    }

    private func sharedOffer(_ item: Item, _ main: Double, _ inner: Offer, _ row: Bool) -> Offer {
        var offer = firstOffer(item, inner, row)
        guard main.present else { return offer }
        let style = Int(item.node)
        let axis = Axis(definite: extent(main))
        let base = inner[row].definite
        offer[row] =
            row
            ? axis.resolving(
                styles[style].width, styles[style].minWidth, styles[style].maxWidth, base: base)
            : axis.resolving(
                styles[style].height, styles[style].minHeight, styles[style].maxHeight, base: base)
        return offer
    }

    /// Offer the line's resolved cross size to a child that fills it.
    private mutating func stretch(
        _ item: inout Item, _ crossSize: Double, _ inner: Offer, _ row: Bool, _ pass: Pass
    ) {
        if item.offeredCross == crossSize { return }
        let node = Int(item.node)
        var offer =
            item.offeredCross.present ? sharedOffer(item, item.offeredMain, inner, row) : item.offer
        offer[!row] = Axis(definite: extent(crossSize - item.margin[!row]))
        // Percentages on the main axis were consumed by the first offer.
        offer = styles[node].resolve(offer, base: Extent(width: .absent, height: .absent))
        item.offeredCross = crossSize
        if offer == item.offer { return }
        item.make(offer)
        item.size = ask(item, pass, final: true)
    }

    /// Share the space left on the line, one priority at a time. A higher
    /// priority takes part only once every lower one has reached its limits.
    private func share(_ items: inout UniqueArray<Item>, _ target: Double, growing: Bool) {
        var lowest = Int16.max
        var highest = Int16.min
        for i in items.indices where (growing ? items[i].grow : items[i].shrink) > 0 {
            let priority = growing ? items[i].hugging : items[i].compression
            lowest = min(lowest, priority)
            highest = max(highest, priority)
        }
        // No item takes part, or all of them do at once.
        if lowest > highest { return }
        while true {
            share(&items, target, growing: growing, priority: lowest)
            if lowest == highest { return }
            var next = highest
            for i in items.indices where (growing ? items[i].grow : items[i].shrink) > 0 {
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
        _ items: inout UniqueArray<Item>, _ target: Double, growing: Bool, priority: Int16
    ) {
        var remaining = target
        var total = 0.0
        var factors = 0.0
        var active = 0
        for i in items.indices {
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
            for i in items.indices where items[i].factor != 0 {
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
            for i in items.indices {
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

    private mutating func place(
        _ node: Int, _ line: inout Line, _ content: Extent, _ gap: Double,
        _ row: Bool, _ pass: Pass
    ) {
        let start = styles[node].insetStart
        let justify = styles[node].justify
        var cursor = 0.0
        var spacing = 0.0
        if justify != .start {
            var used = coordinate(Double(line.items.count - 1) * gap)
            for i in line.items.indices {
                used = sum(used, sum(line.items[i].size[row], line.items[i].margin[row]))
            }
            (cursor, spacing) = justify.place(content[row] - used, line.items.count)
        }
        let from = justify == .start ? min(line.movedFrom, line.items.count) : 0
        line.movedFrom = .max
        if from > 0, from < line.items.count { cursor = line.items[from].cursor }
        for i in from..<line.items.count {
            line.items[i].cursor = cursor
            let child = Int(line.items[i].node)
            let size = line.items[i].size
            let free = content[!row] - sum(size[!row], line.items[i].margin[!row])
            let aligned: Double =
                switch line.items[i].align {
                case .end: free
                case .center: free / 2
                case .start, .stretch: 0
                }
            var origin = Extent()
            origin[row] = coordinate(
                coordinate(cursor + line.items[i].marginStart[row]) + start[row])
            origin[!row] = coordinate(
                coordinate(line.items[i].marginStart[!row] + aligned) + start[!row])
            let frame = Frame(
                x: origin.width, y: origin.height, width: size.width, height: size.height)
            if frames[child] != frame {
                frames[child] = frame
                changed.append(line.items[i].node)
            }
            if line.items[i].unplaced {
                line.items[i].unplaced = false
                if line.items[i].isLeaf {
                    // Keep the final answer apart from provisional ones.
                    caches[child].store(line.items[i].offer, size, placed: true, query: false)
                } else {
                    _ = evaluate(child, line.items[i].offer, pass)
                }
            }
            cursor = coordinate(
                cursor + sum(size[row], line.items[i].margin[row]) + gap + spacing)
        }
    }
}
