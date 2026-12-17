// Flex redistribution revisits one line until its violations balance.
// Resolve the bounds once and keep the repeated scans off the style and
// placement records. The caller owns this scratch for just the line.
struct FlexFactor: BitwiseCopyable {
    let basis: Double
    let minimum: Double
    let maximum: Double
    var target: Double
    var factor = 0.0
    var weight = 0.0
    var violation = 0.0

    init(basis: Double, lower: LayoutDistance, upper: LayoutDistance, base: Double?) {
        self.basis = basis
        minimum = lower.length(base) ?? 0
        maximum = upper.length(base) ?? .greatestFiniteMagnitude
        target = max(minimum, min(maximum, basis))
    }

    mutating func activate(growing: Bool, factor: Double) {
        // A zero factor marks a frozen item. A zero shrink weight can
        // still participate in the sum of fractional factors.
        self.factor = (growing ? basis > target : basis < target) ? 0 : extent(factor)
        weight = growing ? self.factor : coordinate(self.factor * basis)
    }

    // Freeze only violations in the direction of the net correction. An
    // opposite limit can cease to bind once the remaining space changes.
    static func resolve(_ line: inout OutputSpan<Self>, target: Double) {
        var initial = target
        var total = 0.0
        var factors = 0.0
        var active = 0
        for i in line.indices {
            let item = line[i]
            if item.factor == 0 {
                initial = coordinate(initial - item.target)
            } else {
                factors = sum(factors, item.factor)
                total = sum(total, item.weight)
                initial = coordinate(initial - item.basis)
                active += 1
            }
        }
        var remaining = initial
        while active > 0 {
            #if LAYOUT_DIAGNOSTICS
            let count = line.count
            LayoutDiagnostics.record {
                $0.freezeRounds += 1
                $0.factorScans += count
            }
            #endif
            if factors < 1 && abs(initial * factors) < abs(remaining) {
                remaining = initial * factors
            }
            var correction = 0.0
            for i in line.indices where line[i].factor != 0 {
                let item = line[i]
                let share = total > 0 ? remaining * (item.weight / total) : 0
                let raw = coordinate(item.basis + share)
                let resolved = max(item.minimum, min(item.maximum, raw))
                line[i].target = resolved
                line[i].violation = resolved - raw
                correction = coordinate(correction + (resolved - raw))
            }
            if correction == 0 { return }
            // Accumulate the next round while freezing this one. Preserve
            // source order, including subtractions for already frozen items.
            remaining = target
            total = 0
            factors = 0
            for i in line.indices {
                let item = line[i]
                if item.factor == 0 {
                    remaining = coordinate(remaining - item.target)
                } else if correction > 0 ? item.violation > 0 : item.violation < 0 {
                    line[i].factor = 0
                    remaining = coordinate(remaining - item.target)
                    active -= 1
                } else {
                    remaining = coordinate(remaining - item.basis)
                    factors = sum(factors, item.factor)
                    total = sum(total, item.weight)
                }
            }
        }
    }
}

struct FlexLine {
    let range: Range<Int>
    var cross = 0.0
    var baselines = Baselines()
}

extension LayoutProposal {
    func permitsReflow(_ flow: LayoutFlow) -> Bool {
        let main = flow == .row ? width : height
        return main.definite != nil && main.available != .minContent
            && main.available != .maxContent
    }
}

extension LayoutStyle {
    private func isSimpleItem(_ child: LayoutStyle) -> Bool {
        child.visibility != .excluded && child.position == .relative
            && child.grow == 0 && child.shrink == 0 && child.basis == .auto
            && (child.alignSelf ?? alignItems) == .start
            && child.margin == LayoutInsets() && child.offsets == LayoutOffsets()
    }

    // A fixed item cannot change the space assigned to an earlier sibling.
    // Its resolved main extent is available directly from its proposal.
    func isFixedItem(_ child: LayoutStyle) -> Bool {
        guard isSimpleItem(child) else { return false }
        switch flow == .row ? child.width : child.height {
        case .points, .percent: return true
        default: return false
        }
    }

    // A wrapping item gets unbounded space along the main axis. Only
    // percentages on that axis can read the changing line length.
    func isIndependentItem(_ child: LayoutStyle) -> Bool {
        isSimpleItem(child) && !child.dependsOnMainSize(flow)
    }

    func dependsOnMainSize(_ flow: LayoutFlow) -> Bool {
        let lengths =
            flow == .row
            ? (width, minWidth, maxWidth)
            : (height, minHeight, maxHeight)
        switch lengths {
        case (.percent, _, _), (_, .percent, _), (_, _, .percent): return true
        default: return false
        }
    }

    func stretches(_ child: LayoutStyle) -> Bool {
        (child.alignSelf ?? alignItems) == .stretch
            && (flow == .row ? child.height : child.width) == .auto
    }

    func flexOffer(for child: LayoutStyle, in inner: LayoutProposal) -> LayoutProposal {
        let horizontal = flow == .row
        var offer = inner
        offer.width = inner.width.child(
            main: horizontal, margin: child.margin.horizontal,
            fixed: child.width.intrinsic != nil || child.width.length(inner.width.definite) != nil)
        offer.height = inner.height.child(
            main: !horizontal, margin: child.margin.vertical,
            fixed: child.height.intrinsic != nil
                || child.height.length(inner.height.definite) != nil)
        // A single line fills a definite cross axis. Pass the final offer
        // through nested containers before measuring any of their children.
        if wrap == .noWrap, stretches(child),
            let cross = (horizontal ? inner.height : inner.width).definite
        {
            let margin = horizontal ? child.margin.vertical : child.margin.horizontal
            let axis = LayoutAxis(definite: cross - margin, percentageBase: cross)
            if horizontal { offer.height = axis } else { offer.width = axis }
        }
        let main = horizontal ? inner.width : inner.height
        let basis = child.basis.length(main.definite)
        if basis != nil || child.basis.intrinsic != nil {
            let axis = LayoutAxis(
                available: child.basis.intrinsic ?? .unbounded,
                definite: basis, percentageBase: main.definite)
            if horizontal { offer.width = axis } else { offer.height = axis }
        }
        return offer
    }
}

struct LineRefit {
    let sizing: Sizing
    let end: Int
}

// The cross-axis offer and child order survive a main-axis resize.
// Keep just the inputs needed to assign the new main extents.
struct FlexRule: Sendable {
    let preferred: LayoutLength
    let lower: LayoutDistance
    let upper: LayoutDistance
    let grow: Double
    let shrink: Double

    init?(_ child: LayoutStyle, parent: LayoutStyle) {
        let alignment = child.alignSelf ?? parent.alignItems
        guard child.position == .relative, child.margin == LayoutInsets(),
            child.offsets == LayoutOffsets(), child.aspectRatio == nil,
            alignment == .start || alignment == .stretch
        else { return nil }
        let row = parent.flow == .row
        let dimension = row ? child.width : child.height
        preferred = child.basis == .auto ? dimension : child.basis
        switch preferred {
        case .points, .percent: break
        default: return nil
        }
        grow = child.grow
        shrink = child.shrink
        // An inflexible item with a separate basis can receive a probe
        // different from its final assignment.
        guard grow > 0 || shrink > 0 || child.basis == .auto else { return nil }
        lower = row ? child.minWidth : child.minHeight
        upper = row ? child.maxWidth : child.maxHeight
    }
}

struct ResizedLine {
    let rules: [FlexRule]
    var plans: [ChildPlan]
    var first: Double?
    var last: Double?

    mutating func assign(_ style: LayoutStyle, _ key: LayoutProposal) {
        let row = style.flow == .row
        let main = (row ? key.width : key.height).definite!
        let gap = row ? style.horizontalGap : style.verticalGap
        let target = main - coordinate(Double(rules.count - 1) * gap)
        withTemporaryAllocation(of: FlexFactor.self, capacity: rules.count) { line in
            #if LAYOUT_DIAGNOSTICS
            let bytes = rules.count * MemoryLayout<FlexFactor>.stride
            LayoutDiagnostics.record { $0.temporaryBuffer(bytes) }
            #endif
            var used = 0.0
            for rule in rules {
                let item = FlexFactor(
                    basis: rule.preferred.length(main)!, lower: rule.lower, upper: rule.upper,
                    base: main)
                used = sum(used, item.target)
                line.append(item)
            }
            let growing = used < target
            for i in rules.indices {
                line[i].activate(
                    growing: growing, factor: growing ? rules[i].grow : rules[i].shrink)
            }
            FlexFactor.resolve(&line, target: target)
            var cursor = 0.0
            for i in rules.indices {
                let rule = rules[i]
                let extent = line[i].target
                let assigned = rule.grow > 0 || rule.shrink > 0
                let axis = LayoutAxis(definite: assigned ? extent : nil, percentageBase: main)
                    .resolving(rule.preferred, min: rule.lower, max: rule.upper)
                if row {
                    plans[i].key.width = axis
                    plans[i].x = cursor
                } else {
                    plans[i].key.height = axis
                    plans[i].y = cursor
                }
                cursor = coordinate(cursor + extent + gap)
            }
        }
    }

    mutating func accept(_ metrics: LayoutMetrics, at index: Int) {
        let y = plans[index].y
        if first == nil, let value = metrics.firstBaseline { first = coordinate(y + value) }
        if let value = metrics.lastBaseline { last = coordinate(y + value) }
    }
}

extension LayoutState {
    enum Resume {
        case complete(Sizing)
        case line(ResizedLine)
    }

    func canResize(to proposal: LayoutProposal, along flow: LayoutFlow) -> Bool {
        guard !dirty, let key = sizing?.key,
            key.direction == proposal.direction,
            key.environmentRevision == proposal.environmentRevision,
            proposal.permitsReflow(flow)
        else { return false }
        return flow == .row ? key.height == proposal.height : key.width == proposal.width
    }

    mutating func resume(to proposal: LayoutProposal, style: LayoutStyle) -> Resume? {
        guard canResize(to: proposal, along: style.flow) else { return nil }
        // Both axes stay definite. This solve will replace the primary
        // entry, so take its buffer before updating the child proposals.
        switch sizing?.reuse {
        case .wrapping(let metrics):
            let plans = sizing!.children
            sizing!.children = []
            return .complete(Sizing.reflow(style, proposal, plans, metrics))
        case .flexibleLine(let rules):
            let plans = sizing!.children
            sizing!.children = []
            return .line(ResizedLine(rules: rules, plans: plans))
        default: return nil
        }
    }
}

extension Sizing {
    // Recompute breaks, origins and both baselines from independent
    // contributions. Keep the break test and cursor additions in the same
    // order as formLines and placeLines for fractional gaps.
    static func reflow(
        _ style: LayoutStyle, _ key: LayoutProposal, _ children: consuming [ChildPlan],
        _ metrics: [LayoutMetrics]
    ) -> Sizing {
        let horizontal = style.flow == .row
        let size = key.constrain(LayoutSize())
        let limit = horizontal ? size.width : size.height
        let gap = horizontal ? style.horizontalGap : style.verticalGap
        let lineGap = horizontal ? style.verticalGap : style.horizontalGap
        var cursor = 0.0
        var cross = 0.0
        var breadth = 0.0
        var first: Double?
        var last: Double?
        for i in children.indices {
            let item = metrics[i]
            let main = horizontal ? item.size.width : item.size.height
            if i > 0 && sum(cursor, main) > limit {
                cross = coordinate(cross + breadth + lineGap)
                cursor = 0
                breadth = 0
            }
            breadth = max(breadth, horizontal ? item.size.height : item.size.width)
            children[i].x = horizontal ? cursor : cross
            let y = horizontal ? cross : cursor
            children[i].y = y
            if first == nil, let baseline = item.firstBaseline { first = coordinate(y + baseline) }
            if let baseline = item.lastBaseline { last = coordinate(y + baseline) }
            cursor = coordinate(cursor + main + gap)
        }
        return Sizing(
            key: key, metrics: LayoutMetrics(size: size, firstBaseline: first, lastBaseline: last),
            children: children, reuse: .wrapping(metrics))
    }

    // Reproduce the forward cursor arithmetic, including saturation and
    // rounding, instead of translating the suffix by an accumulated delta.
    mutating func updateFixedLine(
        _ index: Int, child: LayoutStyle, proposal: LayoutProposal, parent: LayoutStyle
    ) -> LineRefit {
        let old = children[index].key
        let stable =
            parent.flow == .row
            ? old.width.definite == proposal.width.definite
            : old.height.definite == proposal.height.definite
        children[index].key = proposal
        children[index].visibility = child.visibility
        children[index].overflow = child.overflow
        if child.dependsOnMainSize(parent.flow) {
            reuse = .fixedLine
        }
        if stable { return LineRefit(sizing: self, end: index + 1) }
        for i in (index + 1)..<children.count {
            let previous = children[i - 1]
            if parent.flow == .row {
                children[i].x = coordinate(
                    previous.x + previous.key.width.definite! + parent.horizontalGap)
            } else {
                children[i].y = coordinate(
                    previous.y + previous.key.height.definite! + parent.verticalGap)
            }
        }
        return LineRefit(sizing: self, end: children.count)
    }
}

extension Container {
    func lineReuse() -> Sizing.Reuse {
        if wrapping { return .wrapping(items.map(\.metrics)) }
        let fallback: Sizing.Reuse = fixedLine ? .fixedLine : .none
        guard canResize else { return fallback }
        if fixedLine && independent {
            return style.flow == .row ? .independentRow : .independentColumn
        }
        var rules = [FlexRule]()
        for i in items.indices {
            let item = items[i]
            guard item.plan.index == i, item.plan.singleProposal,
                let rule = FlexRule(item.style, parent: style)
            else { return fallback }
            if i == 0 { rules.reserveCapacity(items.count) }
            rules.append(rule)
        }
        return .flexibleLine(rules)
    }

    private var horizontal: Bool { style.flow == .row }
    private var mainGap: Double { horizontal ? style.horizontalGap : style.verticalGap }
    private var crossGap: Double { horizontal ? style.verticalGap : style.horizontalGap }

    private func margin(_ item: Item) -> Double {
        horizontal ? item.style.margin.horizontal : item.style.margin.vertical
    }

    private func clamp(_ value: Double, _ child: LayoutStyle) -> Double {
        let base = horizontal ? inner.width.definite : inner.height.definite
        let minimum = (horizontal ? child.minWidth : child.minHeight).length(base) ?? 0
        let maximum =
            (horizontal ? child.maxWidth : child.maxHeight).length(base) ?? .greatestFiniteMagnitude
        return max(minimum, min(maximum, value))
    }

    func formLines() {
        let main = horizontal ? inner.width : inner.height
        let limit = main.available == .minContent ? 0 : main.limit ?? Double.greatestFiniteMagnitude
        var start = 0
        var longest = 0.0
        var used = 0.0
        var needsDistribution = style.flexSizing == .equal || style.flexSizing == .proportional
        for i in items.indices {
            let child = items[i].style
            let basisIsAuto =
                child.basis == .auto
                || (child.basis.intrinsic == nil && child.basis.length(main.definite) == nil)
            let preferred = basisIsAuto ? (horizontal ? child.width : child.height) : child.basis
            let basis =
                preferred.length(main.definite) ?? (horizontal ? items[i].width : items[i].height)
            let size = clamp(basis, child)
            if child.grow > 0 || child.shrink > 0
                || size != (horizontal ? items[i].width : items[i].height)
            {
                needsDistribution = true
            }
            items[i].basis = basis
            items[i].target = size
            let outer = sum(size, margin(items[i]))
            if style.wrap != .noWrap && i > start && sum(sum(used, mainGap), outer) > limit {
                lines.append(FlexLine(range: start..<i))
                longest = max(longest, used)
                start = i
                used = 0
            }
            used = sum(sum(used, i == start ? 0 : mainGap), outer)
        }
        if start < items.count { lines.append(FlexLine(range: start..<items.count)) }
        mainSize = main.constrain(max(used, longest))
        if needsDistribution {
            for line in lines { distribute(line.range) }
        }
    }

    private func distribute(_ range: Range<Int>) {
        let mode = style.flexSizing
        let gaps = mode == .equalSpacing ? 0 : coordinate(Double(range.count - 1) * mainGap)
        var target = mainSize - gaps
        for i in range { target = coordinate(target - margin(items[i])) }
        if mode == .equal || mode == .proportional {
            let total = range.reduce(0.0) { sum($0, items[$1].target) }
            for i in range {
                let fraction =
                    mode == .equal
                    ? 1 / Double(range.count)
                    : total == 0 ? 0 : items[i].target / total
                items[i].target = clamp(max(0, target) * fraction, items[i].style)
            }
        } else {
            resolveFactors(range, target: target)
        }
        for i in range {
            let item = items[i]
            if !item.deferred && item.target == (horizontal ? item.width : item.height) { continue }
            var offer = style.flexOffer(for: item.style, in: inner)
            if horizontal {
                offer.width = LayoutAxis(
                    definite: item.target, percentageBase: inner.width.definite)
            } else {
                offer.height = LayoutAxis(
                    definite: item.target, percentageBase: inner.height.definite)
            }
            // A deferred basis never measured the child. Distribution
            // supplies its first proposal, even when the target changed.
            if item.deferred {
                items[i].plan.key = item.style.resolve(offer)
                items[i].plan.singleProposal = true
            } else {
                items[i].request(item.style.resolve(offer))
            }
            items[i].needsSize = true
        }
    }

    private func resolveFactors(_ range: Range<Int>, target: Double) {
        let growing = range.reduce(0.0) { sum($0, items[$1].target) } < target
        if growing && style.flexSizing == .equalSpacing { return }
        let row = horizontal
        let base = row ? inner.width.definite : inner.height.definite
        withTemporaryAllocation(of: FlexFactor.self, capacity: range.count) { line in
            #if LAYOUT_DIAGNOSTICS
            let bytes = bufferBytes - recordedBytes + range.count * MemoryLayout<FlexFactor>.stride
            LayoutDiagnostics.record { $0.temporaryBuffer(bytes) }
            #endif
            for i in range {
                let child = items[i].style
                var item =
                    FlexFactor(
                        basis: items[i].basis,
                        lower: row ? child.minWidth : child.minHeight,
                        upper: row ? child.maxWidth : child.maxHeight,
                        base: base)
                item.activate(growing: growing, factor: growing ? child.grow : child.shrink)
                line.append(item)
            }
            FlexFactor.resolve(&line, target: target)
            for i in line.indices { items[range.lowerBound + i].target = line[i].target }
        }
    }

    func sizeLines() {
        var total = 0.0
        for l in lines.indices {
            var line = lines[l]
            for i in line.range {
                let item = items[i]
                line.cross = max(line.cross, horizontal ? item.outerHeight : item.outerWidth)
                if horizontal {
                    line.baselines.include(
                        item, alignment: item.style.alignSelf ?? style.alignItems)
                }
            }
            line.cross = max(line.cross, line.baselines.height)
            total = sum(sum(total, l == 0 ? 0 : crossGap), line.cross)
            lines[l] = line
        }
        let axis = horizontal ? inner.height : inner.width
        crossSize = axis.constrain(total)
        let extra = max(0, crossSize - total) / Double(max(1, lines.count))
        for l in lines.indices {
            if style.wrap == .noWrap {
                lines[l].cross = crossSize
                if axis.definite != nil { continue }
            } else if style.alignContent == .stretch {
                lines[l].cross = sum(lines[l].cross, extra)
            }
            let line = lines[l]
            for i in line.range {
                let item = items[i]
                guard style.stretches(item.style) else { continue }
                var offer = item.plan.key
                if horizontal {
                    offer.height = LayoutAxis(
                        definite: line.cross - item.style.margin.vertical,
                        percentageBase: inner.height.definite)
                } else {
                    offer.width = LayoutAxis(
                        definite: line.cross - item.style.margin.horizontal,
                        percentageBase: inner.width.definite)
                }
                items[i].request(item.style.resolve(offer))
            }
        }
    }

    func placeLines() -> LayoutSize {
        let total =
            lines.reduce(0.0) { sum($0, $1.cross) } + Double(max(0, lines.count - 1)) * crossGap
        let (start, spacing) = style.alignContent.distribute(
            crossSize - coordinate(total), lines.count)
        let rtl = inner.direction == .rightToLeft
        let reverseMain = style.reverse != (horizontal && rtl)
        let reverseCross = (style.wrap == .wrapReverse) != (!horizontal && rtl)
        var cross = start
        for line in lines {
            let equalSpacing = style.flexSizing == .equalSpacing
            let gap = equalSpacing ? 0 : mainGap
            let distribution = equalSpacing ? LayoutDistribution.spaceBetween : style.justifyContent
            var used = 0.0
            if distribution != .start {
                used = coordinate(Double(line.range.count - 1) * gap)
                for i in line.range {
                    used = sum(used, horizontal ? items[i].outerWidth : items[i].outerHeight)
                }
            }
            var (cursor, space) = distribution.distribute(mainSize - used, line.range.count)
            let origin = reverseCross ? crossSize - cross - line.cross : cross
            for i in line.range {
                let item = items[i]
                let alignment = item.style.alignSelf ?? style.alignItems
                let outer = horizontal ? item.outerWidth : item.outerHeight
                let main = reverseMain ? mainSize - cursor - outer : cursor
                let margin = item.style.margin
                let free = line.cross - (horizontal ? item.outerHeight : item.outerWidth)
                let offset = reverseCross ? free - alignment.offset(free) : alignment.offset(free)
                if horizontal {
                    items[i].plan.x = coordinate(main + margin.left)
                    let baseline = alignment == .firstBaseline || alignment == .lastBaseline
                    let y =
                        baseline
                        ? line.baselines.offset(item, alignment: alignment, height: line.cross)
                        : margin.top + offset
                    items[i].plan.y = coordinate(origin + y)
                } else {
                    items[i].plan.x = coordinate(origin + margin.left + offset)
                    items[i].plan.y = coordinate(main + margin.top)
                }
                cursor = coordinate(cursor + outer + gap + space)
            }
            cross = coordinate(cross + line.cross + crossGap + spacing)
        }
        return horizontal
            ? LayoutSize(width: mainSize, height: crossSize)
            : LayoutSize(width: crossSize, height: mainSize)
    }
}
