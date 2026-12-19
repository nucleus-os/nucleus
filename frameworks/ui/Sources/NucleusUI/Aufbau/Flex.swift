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
        #if LAYOUT_PHASES
        let started = ContinuousClock.now
        defer {
            let elapsed = started.duration(to: .now)
            LayoutDiagnostics.record { $0.distributionTime += elapsed }
        }
        #endif
        if line.count > 1, target > 0, line[0].basis == 0,
            line[0].maximum < target, resolveOrderedCaps(&line, target: target)
        {
            return
        }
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
        // Every frozen prefix makes the same ordered subtractions on
        // subsequent rounds. Resume from that exact partial result.
        var start = 0
        var prefixRemaining = target
        while active > 0 {
            #if LAYOUT_DIAGNOSTICS
            let count = line.count - start
            LayoutDiagnostics.record {
                $0.freezeRounds += 1
                $0.factorScans += count
            }
            #endif
            if factors < 1 && abs(initial * factors) < abs(remaining) {
                remaining = initial * factors
            }
            var correction = 0.0
            for i in start..<line.count where line[i].factor != 0 {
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
            remaining = prefixRemaining
            total = 0
            factors = 0
            for i in start..<line.count {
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
                    continue
                }
                if i == start {
                    prefixRemaining = remaining
                    start += 1
                }
            }
        }
    }

    // With zero bases, only upper bounds can bind during growth. If
    // weights at least halve while caps at most halve, every violating
    // set is a prefix. Doubling a violating share is exact at normal
    // magnitudes, so its predecessor must violate too. The weight bounds
    // keep quotients normal and the factor sum above the fractional rule.
    private static func resolveOrderedCaps(_ line: inout OutputSpan<Self>, target: Double) -> Bool {
        guard line[0].weight <= Double.greatestFiniteMagnitude / 8 else { return false }
        for i in line.indices {
            let item = line[i]
            guard item.basis == 0, item.minimum == 0, item.maximum.isNormal,
                item.weight >= 1, item.weight == item.factor
            else { return false }
            if i > 0 {
                guard item.weight * 2 <= line[i - 1].weight,
                    item.maximum * 2 >= line[i - 1].maximum
                else { return false }
            }
        }
        var first = 0
        var remaining = target
        while first < line.count {
            // Preserve source-order rounding. Once a weight has no effect,
            // every later one is smaller. At most 55 additions suffice.
            var total = 0.0
            var end = first
            while end < line.count {
                let next = total + line[end].weight
                end += 1
                if next == total { break }
                total = next
            }
            let start = first
            let free = max(0, remaining)
            while first < line.count {
                let share = free * (line[first].weight / total)
                if share <= line[first].maximum { break }
                line[first].target = line[first].maximum
                remaining = coordinate(remaining - line[first].target)
                first += 1
            }
            #if LAYOUT_DIAGNOSTICS
            let weights = end - start
            let examined =
                first == start ? line.count - first + 1 : min(line.count, first + 1) - start
            LayoutDiagnostics.record {
                $0.freezeRounds += 1
                $0.factorScans += examined
                $0.weightScans += weights
            }
            #endif
            if first == start {
                for i in first..<line.count {
                    line[i].target = free * (line[i].weight / total)
                }
                break
            }
        }
        return true
    }
}

// Keep the two bounds off the common sizing record. The reference fits
// in the existing reuse payload even on views that never wrap.
final class StretchBreaks: Sendable {
    let lower: Double
    let upper: Double

    init(_ lower: Double, _ upper: Double) {
        self.lower = lower
        self.upper = upper
    }
}

struct WrapLayout: Sendable {
    struct Line: Sendable {
        let range: Range<Int>
        let cross: Double
        let breadth: Double
        let used: Double
    }
    let metrics: [LayoutMetrics]
    let lines: [Line]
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

extension LayoutRules {
    private func isSimpleItem(_ child: LayoutRules) -> Bool {
        child.visibility != .excluded && child.simple && (child.alignSelf ?? alignItems) == .start
    }

    // A fixed item cannot change the space assigned to an earlier sibling.
    // Its resolved main extent is available directly from its proposal.
    func isFixedItem(_ child: LayoutRules) -> Bool {
        let alignment = child.alignSelf ?? alignItems
        guard child.simple, child.visibility != .excluded,
            alignment == .start || alignment == .stretch
        else { return false }
        switch flow == .row ? child.width : child.height {
        case .points, .percent: return true
        default: return false
        }
    }

    // A wrapping item gets unbounded space along the main axis. Only
    // percentages on that axis can read the changing line length.
    func isIndependentItem(_ child: LayoutRules) -> Bool {
        isSimpleItem(child) && !child.dependsOnMainSize(flow)
    }

    func dependsOnMainSize(_ flow: LayoutFlow) -> Bool {
        flow == .row ? dependsOnWidth : dependsOnHeight
    }

    func stretches(_ child: LayoutRules) -> Bool {
        (child.alignSelf ?? alignItems) == .stretch
            && (flow == .row ? child.height : child.width) == .auto
    }

    func finalFlexOffer(_ child: LayoutRules, in inner: LayoutProposal, distributed: Bool) -> Bool {
        if !distributed {
            if flexSizing == .equal || flexSizing == .proportional { return false }
            let main = flow == .row ? inner.width : inner.height
            if child.grow > 0
                || (child.shrink > 0 && (main.limit != nil || main.available == .minContent))
            {
                return false
            }
        }
        return !stretches(child)
            || (wrap == .noWrap && (flow == .row ? inner.height : inner.width).definite != nil)
    }

    func flexOffer(for child: LayoutRules, in inner: LayoutProposal) -> LayoutProposal {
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
    let end: Int
    // The edited child's trailing edge starts the suffix. If its
    // extent held, there is no suffix and the old edge still applies.
    var edge: Double?
    let horizontal: Bool
    let gap: Double

    var origin: Double { coordinate(edge! + gap) }

    mutating func advance(_ size: LayoutSize) {
        edge = coordinate(origin + (horizontal ? size.width : size.height))
    }
}

// The cross-axis offer and child order survive a main-axis resize.
// Keep just the inputs needed to assign the new main extents.
struct FlexRule: Sendable {
    let preferred: LayoutLength
    let lower: LayoutDistance
    let upper: LayoutDistance
    let grow: Double
    let shrink: Double

    let cross: LayoutAxis
    let visibility: LayoutVisibility
    let overflow: LayoutOverflow

    // Encode the proof in the reuse tag. Keep the same rule storage so a
    // resize outside the certified range can still distribute normally.
    static func compile(_ rules: [Self]) -> Sizing.Reuse {
        guard let first = rules.first else { return .none }
        switch first.preferred {
        case .percent:
            for rule in rules {
                guard case .percent = rule.preferred, rule.grow == 0,
                    rule.lower == .auto, rule.upper == .auto
                else { return .flexibleLine(rules) }
            }
            return .percentageLine(rules)
        case .points(let base):
            guard rules.count > 1, base > 0, base.isFinite,
                first.grow == 1, first.shrink == 1,
                (first.lower.length(nil) ?? 0) <= base,
                (first.upper.length(nil) ?? .greatestFiniteMagnitude) >= base
            else { return .flexibleLine(rules) }
            if case .percent = first.lower { return .flexibleLine(rules) }
            if case .percent = first.upper { return .flexibleLine(rules) }
            for rule in rules.dropFirst() {
                guard rule.preferred == first.preferred, rule.grow == 1, rule.shrink == 1,
                    rule.lower == .auto, rule.upper == .auto
                else { return .flexibleLine(rules) }
            }
            return .balancedLine(rules)
        default: return .flexibleLine(rules)
        }
    }

    // Recheck the original line and the edited line in source order.
    // Only strictly positive free space proves shrink cannot participate.
    static func permitsRefit(
        _ rules: [Self], replacing index: Int, with edit: Self, main: Double, gap: Double
    ) -> Bool {
        guard edit.grow == 0 else { return false }
        let target = main - coordinate(Double(rules.count - 1) * gap)
        var before = 0.0
        var after = 0.0
        for i in rules.indices {
            let rule = rules[i]
            guard rule.grow == 0 else { return false }
            let extent = rule.naturalSize(main)
            before = sum(before, extent)
            after = sum(after, i == index ? edit.naturalSize(main) : extent)
        }
        return before < target && after < target
    }

    func naturalSize(_ main: Double) -> Double {
        FlexFactor(
            basis: preferred.length(main)!, lower: lower, upper: upper, base: main
        ).target
    }

    init?(_ child: LayoutRules, parent: LayoutRules, key: LayoutProposal) {
        cross = parent.flow == .row ? key.height : key.width
        visibility = child.visibility
        overflow = child.overflow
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

// A definite line can write directly into the pass's dense plan buffer.
// Only the strategy and its inputs survive placement.
struct AssignedLine {
    var reuse: Sizing.Reuse
    let start: Int
    var count: Int
    var cursor = 0
    private var firstIndex = Int.max
    private var lastIndex = -1
    private var firstValue = 0.0
    private var lastValue = 0.0
    var first: Double? { firstIndex == Int.max ? nil : firstValue }
    var last: Double? { lastIndex < 0 ? nil : lastValue }

    // Only scalar line inputs escape the record borrow. A failed
    // selection leaves the ordinary flex scan in charge.
    private struct Input {
        var width: Double
        var height: Double
        let share: Bool
        let visibility: LayoutVisibility
        let overflow: LayoutOverflow
        var metrics: LayoutMetrics?
        var unchanged = false
    }

    @MainActor
    static func compile(
        _ node: View, _ count: Int, _ style: LayoutRules, _ key: LayoutProposal,
        pass: inout LayoutPass
    ) -> Self? {
        let row = style.flow == .row
        let gap = row ? style.horizontalGap : style.verticalGap
        let start = pass.plans.count
        var cursor = 0.0
        var sharedCross: Double?
        var measured = false
        var line = Self(reuse: .none, start: start, count: count)
        let store = node.layoutAttachment!.store
        // A fixed leaf receives the same final offer in the general scan.
        // If a later item needs distribution, only discard the positions.
        // The scan can reuse every measurement already made in source order.
        defer {
            if case .none = line.reuse { pass.plans.removeLast(pass.plans.count - start) }
        }
        for index in 0..<count {
            #if LAYOUT_DIAGNOSTICS
            let selecting = ContinuousClock.now
            #endif
            let child = node.layoutChild(at: index)
            guard !child.collapsesLayout else { return nil }
            var proposal = key
            let input = store.withRecord(child.layoutAttachment!.token) { record -> Input? in
                #if LAYOUT_DIAGNOSTICS
                ViewLayoutDiagnostics.current.ruleReads += 1
                #endif
                let alignment = record.rules.alignSelf ?? style.alignItems
                if record.rules.lineRole == .measured, alignment == .start,
                    record.rules.visibility != .excluded, sharedCross == nil,
                    child.layoutChildCount == 0
                {
                    measured = true
                    proposal = record.rules.resolve(style.flexOffer(for: record.rules, in: key))
                    #if LAYOUT_DIAGNOSTICS
                    ViewLayoutDiagnostics.current.stateAccesses += 1
                    #endif
                    var value = Input(
                        width: 0, height: 0, share: false, visibility: record.rules.visibility,
                        overflow: record.rules.overflow,
                        metrics: record.state.lookup(proposal)?.metrics)
                    // A measured leaf has no descendants. Its committed
                    // extent is sufficient once its exact offer matches.
                    if index == 0, count > 1, let metrics = value.metrics,
                        !metrics.hasBaseline, !record.state.dirty, record.state.ordinal == 0,
                        record.state.singleProposal, record.state.placement?.proposal == proposal,
                        let old = record.state.result, old.visibility == .visible,
                        old.frame.x == 0, old.frame.y == 0,
                        metrics.size.width <= key.width.definite!,
                        metrics.size.height <= key.height.definite!
                    {
                        value.width = metrics.size.width
                        value.height = metrics.size.height
                        value.unchanged = true
                    }
                    return value
                }
                guard record.rules.lineRole != .general, record.rules.visibility != .excluded,
                    alignment == .start || alignment == .stretch,
                    case .points(let w) = record.rules.width,
                    case .points(let h) = record.rules.height
                else { return nil }
                var value = Input(
                    width: extent(w), height: extent(h), share: record.rules.lineRole == .share,
                    visibility: record.rules.visibility, overflow: record.rules.overflow)
                if !value.share {
                    guard sharedCross == nil else { return nil }
                    proposal.width = LayoutAxis(definite: value.width)
                    proposal.height = LayoutAxis(definite: value.height)
                    #if LAYOUT_DIAGNOSTICS
                    ViewLayoutDiagnostics.current.stateAccesses += 1
                    #endif
                    value.metrics = record.state.lookup(proposal)?.metrics
                    // A clean end item with no escaping ink can be left
                    // in place. Keep one explicit plan to carry the range.
                    if (index == 0 || index == count - 1), line.count > 1,
                        value.metrics?.hasBaseline == false, !record.state.dirty,
                        record.state.ordinal == index, record.state.singleProposal,
                        let old = record.state.result, old.visibility == .visible,
                        record.state.placement?.proposal == proposal,
                        old.frame.x == (row ? cursor : 0), old.frame.y == (row ? 0 : cursor),
                        old.overflow == LayoutInsets(),
                        old.frame.x + value.width <= key.width.definite!,
                        old.frame.y + value.height <= key.height.definite!
                    {
                        value.unchanged = true
                    }
                }
                return value
            }
            guard let input else { return nil }
            let width = input.width
            let height = input.height
            if input.share {
                let cross = row ? height : width
                guard (row ? width : height) == 0, input.visibility == .visible,
                    index == 0 || sharedCross == cross
                else { return nil }
                sharedCross = cross
                continue
            }
            #if LAYOUT_DIAGNOSTICS
            let selected = selecting.duration(to: .now)
            #endif
            var metrics = input.metrics
            if metrics == nil, child.layoutChildCount == 0 {
                #if LAYOUT_DIAGNOSTICS
                LayoutDiagnostics.record { $0.sizingVisits += 1 }
                #endif
                let leaf = Sizing.leaf(child.measureLeaf(proposal: proposal), key: proposal)
                child.withLayoutState { $0.store(leaf, intent: .assignment) }
                metrics = leaf.metrics
            }
            #if LAYOUT_DIAGNOSTICS
            let writing = ContinuousClock.now
            #endif
            if index == 0 { pass.reserve(count) }
            if input.unchanged {
                line.count -= 1
                cursor = coordinate(cursor + (row ? width : height))
                if index + 1 < count { cursor = coordinate(cursor + gap) }
                continue
            }
            let y = row ? 0 : cursor
            if let metrics {
                line.accept(metrics, index: index, y: y)
                if line.cursor == pass.plans.count - start { line.cursor += 1 }
            }
            pass.plans.append(
                ChildPlan(
                    index: index, key: proposal, singleProposal: true,
                    measurement: metrics == nil ? .pending : .measured,
                    visibility: input.visibility,
                    overflow: input.overflow,
                    x: row ? cursor : 0, y: y))
            let size = metrics?.size ?? LayoutSize(width: width, height: height)
            cursor = coordinate(cursor + (row ? size.width : size.height))
            if index + 1 < count { cursor = coordinate(cursor + gap) }
            #if LAYOUT_DIAGNOSTICS
            let written = writing.duration(to: .now)
            LayoutDiagnostics.record {
                $0.selectedItems += 1
                $0.selectionTime += selected
                $0.prefixTime += written
            }
            #endif
        }
        if line.count < count {
            pass.plans[start].omittedEnds = true
            #if LAYOUT_DIAGNOSTICS
            let skipped = count - line.count
            LayoutDiagnostics.record { $0.skippedMembers += skipped }
            #endif
        }
        if let sharedCross {
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.equalLines += 1 }
            #endif
            line = equal(sharedCross, count, style, key, pass: &pass)
        } else if measured {
            line.reuse = .measuredLine
        } else {
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.fixedLines += 1 }
            #endif
            line.reuse = row ? .independentRow(cursor) : .independentColumn(cursor)
        }
        return line
    }

    // Only an unchanged parent and dense membership can supply ordinals.
    // Recheck edited operands before reusing the distribution proof.
    @MainActor
    static func patch(
        _ node: View, _ first: Int, _ reuse: Sizing.Reuse, _ style: LayoutRules,
        _ key: LayoutProposal
    ) -> LayoutState.Resume? {
        var index = first
        var replacement: [FlexRule]?
        while index >= 0 {
            let child = node.layoutChild(at: index)
            let (next, changed) = child.withLayoutState {
                ($0.nextAffected, $0.changes.contains(.style))
            }
            if changed {
                let item = child.layoutRules
                guard item.visibility != .excluded else { return nil }
                switch reuse {
                case .equalShares(let cross):
                    let row = style.flow == .row
                    let alignment = item.alignSelf ?? style.alignItems
                    guard item.lineRole == .share, item.visibility == .visible,
                        alignment == .start || alignment == .stretch,
                        (row ? item.width : item.height) == .points(0),
                        (row ? item.height : item.width) == .points(cross)
                    else { return nil }
                case .balancedLine(let rules), .flexibleLine(let rules),
                    .percentageLine(let rules):
                    let offer = style.flexOffer(for: item, in: key)
                    guard item.grow > 0 || item.shrink > 0,
                        let rule = FlexRule(
                            item, parent: style, key: item.resolve(offer))
                    else { return nil }
                    if replacement == nil { replacement = rules }
                    replacement![index] = rule
                default: return nil
                }
            }
            index = next
        }
        return .line(replacement.map(FlexRule.compile) ?? reuse)
    }

    static func resume(
        _ reuse: Sizing.Reuse, _ count: Int, _ style: LayoutRules, _ key: LayoutProposal,
        pass: inout LayoutPass
    ) -> Self {
        switch reuse {
        case .equalShares(let cross):
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.equalResumes += 1 }
            #endif
            return equal(cross, count, style, key, pass: &pass)
        case .percentageLine(let rules), .balancedLine(let rules), .flexibleLine(let rules):
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.flexibleResumes += 1 }
            #endif
            let start = pass.plans.count
            pass.reserve(rules.count)
            distribute(rules, reuse, style, key) { i, proposal, x, y in
                pass.plans.append(
                    ChildPlan(
                        index: i, key: proposal, singleProposal: true,
                        visibility: rules[i].visibility, overflow: rules[i].overflow, x: x, y: y))
            }
            return Self(reuse: reuse, start: start, count: rules.count)
        default: preconditionFailure()
        }
    }

    // Zero bases, unit growth and no limits make every factor identical.
    // Match the factor solver's multiply by the reciprocal, even for thirds.
    private static func equal(
        _ cross: Double, _ count: Int, _ style: LayoutRules, _ key: LayoutProposal,
        pass: inout LayoutPass
    ) -> Self {
        let start = pass.plans.count
        pass.reserve(count)
        distributeEqual(cross, count, style, key) { index, proposal, x, y in
            pass.plans.append(
                ChildPlan(index: index, key: proposal, singleProposal: true, x: x, y: y))
        }
        return Self(reuse: .equalShares(cross), start: start, count: count)
    }

    static func distributeEqual(
        _ cross: Double, _ count: Int, _ style: LayoutRules, _ key: LayoutProposal,
        emit: (Int, LayoutProposal, Double, Double) -> Void
    ) {
        let row = style.flow == .row
        let gap = row ? style.horizontalGap : style.verticalGap
        let main = (row ? key.width : key.height).definite!
        let available = main - coordinate(Double(count - 1) * gap)
        let share = max(0, available) * (1 / Double(count))
        let assigned = LayoutAxis(available: .limited(share), definite: share)
        let fixed = LayoutAxis(definite: cross)
        var proposal = key
        proposal.width = row ? assigned : fixed
        proposal.height = row ? fixed : assigned
        var cursor = 0.0
        for index in 0..<count {
            emit(index, proposal, row ? cursor : 0, row ? 0 : cursor)
            cursor = coordinate(cursor + share + gap)
        }
    }

    // Bound the eligibility scan to one record page worth of children.
    // Even the general constraint kernel needs at most 64 factors here.
    static let directLimit = 64

    // Join compatible lines in native order. The recursion here and in
    // the two evaluation passes is bounded independently of tree depth.
    // Larger or mixed regions stay on the iterative traversal.
    @MainActor
    static func region(
        _ node: View, _ reuse: Sizing.Reuse, _ flow: LayoutFlow, depth: Int = 4,
        remaining: inout Int
    ) -> LayoutState.Region {
        let count = node.layoutChildCount
        guard depth > 0, node.layoutUsesNativePrefix, count > 0,
            count <= directLimit, count <= remaining
        else { return .unknown }
        remaining -= count
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.current.regionChecks += 1
        #endif
        var nested = false
        var fixedOnly = flow == .row
        for index in 0..<count {
            let child = node.childViews[index]
            let cross: LayoutAxis
            var constant: LayoutAxis?
            switch reuse {
            case .equalShares(let value): cross = LayoutAxis(definite: value)
            case .percentageLine(let rules), .balancedLine(let rules), .flexibleLine(let rules):
                let rule = rules[index]
                cross = rule.cross
                if rule.grow == 0, rule.shrink == 0, case .points = rule.preferred,
                    rule.lower == .auto, rule.upper == .auto
                {
                    constant = LayoutAxis().resolving(rule.preferred, min: .auto, max: .auto)
                }
            default: return .unknown
            }
            var checkOverflow = false
            var stationary = false
            let kind = child.withLayoutState { state -> Sizing.Reuse? in
                guard !state.dirty, let sizing = state.sizing, let old = state.placement,
                    old.visibility != .excluded, old.inherited == nil
                else { return nil }
                if case .plainLeaf = sizing.reuse { return .plainLeaf }
                let axis = flow == .row ? old.proposal.height : old.proposal.width
                guard axis == cross, old.proposal == sizing.key else { return nil }
                // A constant offer preserves every break, track and span.
                // Only the parent-local origin can change at this boundary.
                if let constant,
                    constant == (flow == .row ? old.proposal.width : old.proposal.height)
                {
                    stationary = true
                    return sizing.reuse
                }
                if let fixed = sizing.reuse.independentAxis {
                    guard fixed == flow,
                        flow == .row || !sizing.metrics.hasBaseline
                    else { return nil }
                    checkOverflow = !state.publishedLine
                }
                return sizing.reuse
            }
            guard let kind else { return .unknown }
            if case .plainLeaf = kind {
                fixedOnly = false
                continue
            }
            nested = true
            if stationary { continue }
            if kind.independentAxis != nil {
                // A suffix refit only folded the edited range. Recheck
                // escaping overflow before relying on its trailing edge.
                if checkOverflow {
                    let count = child.layoutChildCount
                    guard count <= remaining else { return .unknown }
                    remaining -= count
                    for i in 0..<count {
                        guard
                            child.layoutChild(at: i).withLayoutState({
                                !$0.dirty && $0.result?.overflow == LayoutInsets()
                            })
                        else { return .unknown }
                    }
                    child.withLayoutState { $0.publishedLine = true }
                }
                continue
            }
            guard child.layoutRules.flow == flow else { return .unknown }
            let part = region(child, kind, flow, depth: depth - 1, remaining: &remaining)
            guard part != .unknown else { return .unknown }
            if part != .fixed { fixedOnly = false }
        }
        if fixedOnly { return .fixed }
        return nested ? .nested : .leaves
    }

    // Emit each offer from its actual parent. A nested line consumes the
    // assigned width immediately, so it needs neither a ChildPlan nor a
    // sizing stack entry. Keep published frames intact until every leaf
    // callback has returned. Never borrow a record across a callback.
    @MainActor
    static func assignRegion(
        _ node: View, _ reuse: Sizing.Reuse, _ style: LayoutRules, _ key: LayoutProposal
    ) -> Sizing {
        let count = node.layoutChildCount
        var line = Self(reuse: reuse, start: 0, count: count)
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.current.regionLines += 1
        LayoutDiagnostics.current.sizingVisits += count
        #endif
        distributeRegion(reuse, count, style, key) { i, proposal, _, y in
            let child = node.childViews[i]
            var next: Sizing.Reuse = .none
            let cached = child.withLayoutState { state -> LayoutMetrics? in
                let prior = state.sizing!
                if prior.key == proposal { return prior.metrics }
                if case .plainLeaf = prior.reuse {
                    guard let hit = state.lookup(proposal) else { return nil }
                    state.sizing = hit
                    return hit.metrics
                }
                if prior.reuse.independentAxis != nil {
                    let entry = prior.resized(to: proposal)
                    state.store(entry, intent: .assignment)
                    return entry.metrics
                }
                next = prior.reuse
                return nil
            }
            if let cached {
                line.accept(cached, index: i, y: y)
                return
            }
            let sizing: Sizing
            if case .none = next {
                sizing = .leaf(child.measureLeaf(proposal: proposal), key: proposal)
            } else {
                sizing = assignRegion(child, next, child.layoutRules, proposal)
            }
            child.withLayoutState { $0.store(sizing, intent: .assignment) }
            line.accept(sizing.metrics, index: i, y: y)
        }
        let metrics = LayoutMetrics(
            size: key.constrain(LayoutSize()), firstBaseline: line.first, lastBaseline: line.last)
        return Sizing(key: key, metrics: metrics, reuse: reuse)
    }

    @inline(always)
    static func distributeRegion(
        _ reuse: Sizing.Reuse, _ count: Int, _ style: LayoutRules, _ key: LayoutProposal,
        emit: (Int, LayoutProposal, Double, Double) -> Void
    ) {
        switch reuse {
        case .equalShares(let cross):
            distributeEqual(cross, count, style, key, emit: emit)
        case .percentageLine(let rules), .balancedLine(let rules), .flexibleLine(let rules):
            distribute(rules, reuse, style, key, emit: emit)
        default: preconditionFailure()
        }
    }

    // Prove the entire line before the first measurement. A measurement
    // may query another view, so never hold a page borrow across it.
    // The committed sizing slot retains the exact final offer until
    // placement. No frame becomes visible during this scan.
    @MainActor
    static func assignLeaves(
        _ node: View, _ reuse: Sizing.Reuse, _ style: LayoutRules, _ key: LayoutProposal,
        store: LayoutStore, proven: Bool = false
    ) -> Sizing? {
        let rules: [FlexRule]
        switch reuse {
        case .percentageLine(let values), .balancedLine(let values), .flexibleLine(let values):
            rules = values
        default: return nil
        }
        guard rules.count <= directLimit, node.layoutUsesNativePrefix else { return nil }
        if !proven {
            var eligible = true
            store.visitNativeStates(of: node, in: rules.indices) { _, state in
                guard !state.dirty, case .plainLeaf = state.sizing?.reuse else {
                    eligible = false
                    return false
                }
                return true
            }
            guard eligible else { return nil }
        }
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.current.flexibleResumes += 1
        LayoutDiagnostics.current.sizingVisits += rules.count
        if store.root === node { LayoutDiagnostics.current.rootDistributions += 1 }
        #endif
        var line = Self(reuse: reuse, start: 0, count: rules.count)
        distribute(rules, reuse, style, key) { i, proposal, _, y in
            let child = node.childViews[i]
            let metrics: LayoutMetrics
            if let hit = child.withLayoutState({ state -> LayoutMetrics? in
                guard let cached = state.lookup(proposal) else { return nil }
                state.sizing = cached
                return cached.metrics
            }) {
                metrics = hit
            } else {
                let leaf = Sizing.leaf(child.measureLeaf(proposal: proposal), key: proposal)
                child.withLayoutState { $0.store(leaf, intent: .assignment) }
                metrics = leaf.metrics
            }
            line.accept(metrics, index: i, y: y)
        }
        let metrics = LayoutMetrics(
            size: key.constrain(LayoutSize()), firstBaseline: line.first, lastBaseline: line.last)
        return Sizing(key: key, metrics: metrics, reuse: reuse)
    }

    static func distribute(
        _ rules: [FlexRule], _ reuse: Sizing.Reuse, _ style: LayoutRules, _ key: LayoutProposal,
        emit: (Int, LayoutProposal, Double, Double) -> Void
    ) {
        let row = style.flow == .row
        let main = (row ? key.width : key.height).definite!
        let gap = row ? style.horizontalGap : style.verticalGap
        let target = main - coordinate(Double(rules.count - 1) * gap)
        switch reuse {
        case .percentageLine:
            // A rounded sum equal to the target does not prove that the
            // ordered subtractions leave zero free space.
            var used = 0.0
            var remaining = target
            let shrinks = rules.contains { $0.shrink > 0 }
            if shrinks {
                for rule in rules {
                    let size = rule.preferred.length(main)!
                    used = sum(used, size)
                    remaining = coordinate(remaining - size)
                }
            }
            if !shrinks || used < target || remaining == 0 {
                #if LAYOUT_DIAGNOSTICS
                LayoutDiagnostics.record { $0.directPercentages += 1 }
                #endif
                write(rules, key, row, gap, emit: emit) { i in
                    let size = rules[i].preferred.length(main)!
                    let space: LayoutSpace = rules[i].shrink > 0 ? .limited(size) : .unbounded
                    return LayoutAxis(available: space, definite: size)
                }
                return
            }
        case .balancedLine:
            let (first, peer) = balanced(rules, target: target)
            write(rules, key, row, gap, emit: emit) { $0 == 0 ? first : peer }
            return
        default: break
        }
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
            write(rules, key, row, gap, emit: emit) { i in
                let rule = rules[i]
                let extent = line[i].target
                let assigned = rule.grow > 0 || rule.shrink > 0
                return LayoutAxis(definite: assigned ? extent : nil, percentageBase: main)
                    .resolving(rule.preferred, min: rule.lower, max: rule.upper)
            }
        }
    }

    // All peers have one positive basis and unit factors. Only the first
    // item can have tighter bounds. Test the unconstrained share against
    // that interval before recomputing the peers with a frozen leader.
    private static func balanced(_ rules: [FlexRule], target: Double) -> (LayoutAxis, LayoutAxis) {
        let first = rules[0]
        let base = first.preferred.length(nil)!
        let lower = first.lower.length(nil) ?? 0
        let upper = first.upper.length(nil) ?? .greatestFiniteMagnitude
        var used = 0.0
        var remaining = target
        for _ in rules.indices {
            used = sum(used, base)
            remaining = coordinate(remaining - base)
        }
        let growing = used < target
        let weight = growing ? 1 : base
        let total = growing ? Double(rules.count) : used
        let raw = coordinate(base + remaining * (weight / total))
        let leader = max(lower, min(upper, raw))
        var peer = max(0, raw)
        if raw != leader && raw >= 0 {
            remaining = coordinate(target - leader)
            var peers = 0.0
            for _ in 1..<rules.count {
                remaining = coordinate(remaining - base)
                peers = sum(peers, weight)
            }
            peer = max(0, coordinate(base + remaining * (weight / peers)))
        }
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.record { $0.directBalances += 1 }
        #endif
        return (
            LayoutAxis(minimum: lower, available: .limited(leader), definite: leader),
            LayoutAxis(available: .limited(peer), definite: peer)
        )
    }

    private static func write(
        _ rules: [FlexRule], _ key: LayoutProposal, _ row: Bool, _ gap: Double,
        emit: (Int, LayoutProposal, Double, Double) -> Void, axisAt: (Int) -> LayoutAxis
    ) {
        var cursor = 0.0
        for i in rules.indices {
            let rule = rules[i]
            let axis = axisAt(i)
            var proposal = key
            proposal.width = row ? axis : rule.cross
            proposal.height = row ? rule.cross : axis
            emit(i, proposal, row ? cursor : 0, row ? 0 : cursor)
            cursor = coordinate(cursor + axis.definite! + gap)
        }
    }

    // A container can finish after a later sibling's leaf probe.
    // Choose baselines by logical order, independent of completion order.
    mutating func accept(_ metrics: LayoutMetrics, index: Int, y: Double) {
        if let value = metrics.firstBaseline, index < firstIndex {
            firstIndex = index
            firstValue = coordinate(y + value)
        }
        if let value = metrics.lastBaseline, index > lastIndex {
            lastIndex = index
            lastValue = coordinate(y + value)
        }
    }
}

extension LayoutState {
    enum Resume {
        case patch(Int, Sizing.Reuse)
        case wrap(WrapLayout, stationary: Int)
        case line(Sizing.Reuse)
        case membership(Int, Int, Sizing.Reuse)
    }

    func canResize(to proposal: LayoutProposal, along flow: LayoutFlow) -> Bool {
        guard !dirty, let key = sizing?.key,
            key.direction == proposal.direction,
            key.environmentRevision == proposal.environmentRevision,
            proposal.permitsReflow(flow)
        else { return false }
        return flow == .row ? key.height == proposal.height : key.width == proposal.width
    }

    func resume(to proposal: LayoutProposal, style: LayoutRules) -> Resume? {
        if let first = affectedChild, let prior = sizing,
            prior.key.direction == proposal.direction,
            prior.key.environmentRevision == proposal.environmentRevision,
            proposal.permitsReflow(style.flow),
            style.flow == .row
                ? prior.key.height == proposal.height : prior.key.width == proposal.width
        {
            switch prior.reuse {
            case .equalShares, .balancedLine, .percentageLine, .flexibleLine:
                return .patch(first, prior.reuse)
            default: break
            }
        }
        if let ends = unchangedEnds, let prior = sizing, prior.key == proposal,
            prior.reuse.canRepairMembership, !prior.metrics.hasBaseline,
            placement?.visibility == style.visibility, result?.overflow == LayoutInsets()
        {
            return .membership(ends.start, ends.tail, prior.reuse)
        }
        guard canResize(to: proposal, along: style.flow) else { return nil }
        guard let sizing else { return nil }
        let reuse = sizing.reuse
        switch reuse {
        case .wrapping(let metrics):
            // Widening cannot displace the original first line. A clean
            // overflow fold still fits, including any visible descendants.
            let row = style.flow == .row
            let old = row ? sizing.key.width : sizing.key.height
            let next = row ? proposal.width : proposal.height
            let skip =
                next.definite! >= old.definite! && result?.overflow == LayoutInsets()
                && placement?.visibility == .visible && !sizing.metrics.hasBaseline
            return .wrap(metrics, stationary: skip ? metrics.lines.first?.range.count ?? 0 : 0)
        case .flexibleLine, .percentageLine, .balancedLine, .equalShares: return .line(reuse)
        default: return nil
        }
    }
}

extension LayoutSolver {
    // A definite independent line needs only the changed slice. New or
    // transferred children have fresh attachment state. Read identities
    // from the current membership, never from an old ordinal or a slot
    // that could have been recycled since invalidation.
    static func repairMembership(
        _ node: View, _ count: Int, _ style: LayoutRules, _ key: LayoutProposal,
        start: Int, tail: Int, reuse: Sizing.Reuse, pass: inout LayoutPass
    ) -> Prepared? {
        if case .wrapping(let prior) = reuse {
            return repairWrap(node, count, style, key, prior, start: start, tail: tail, pass: &pass)
        }
        let row = style.flow == .row
        let gap = row ? style.horizontalGap : style.verticalGap
        let base = pass.plans.count
        var edge = 0.0
        var fixed = reuse.independentAxis != nil
        if start > 0 {
            guard let previous = node.layoutChild(at: start - 1).layoutResult?.frame else {
                return nil
            }
            edge = coordinate(
                row ? previous.x + previous.size.width : previous.y + previous.size.height)
        }
        var accepted = false
        defer {
            if !accepted { pass.plans.removeLast(pass.plans.count - base) }
        }
        for index in start..<count {
            let child = node.layoutChild(at: index)
            let origin = index == 0 ? 0 : coordinate(edge + gap)
            let x = row ? origin : 0
            let y = row ? 0 : origin
            let previous = child.withLayoutState { state -> (Int32, LayoutFrame)? in
                guard !state.dirty, state.ordinal >= 0, let result = state.result else {
                    return nil
                }
                return (state.ordinal, result.frame)
            }
            let size: LayoutSize
            if let (ordinal, frame) = previous {
                // A shifted suffix still needs its committed ordinals
                // updated even when zero-sized children share a position.
                if index >= count - tail, ordinal == index, frame.x == x, frame.y == y {
                    edge = reuse.trailing ?? 0
                    break
                }
                size = frame.size
                pass.plans.append(ChildPlan(index: index, key: key, translate: true, x: x, y: y))
            } else {
                let rule = child.layoutRules
                guard !rule.isGrid, child.layoutChildCount == 0 else { return nil }
                if !style.isFixedItem(rule) || rule.dependsOnMainSize(style.flow) {
                    guard style.isIndependentItem(rule) else { return nil }
                    fixed = false
                }
                let offer = rule.resolve(style.flexOffer(for: rule, in: key))
                let metrics: LayoutMetrics
                if let cached = child.withLayoutState({ $0.lookup(offer)?.metrics }) {
                    metrics = cached
                } else {
                    #if LAYOUT_DIAGNOSTICS
                    LayoutDiagnostics.record { $0.sizingVisits += 1 }
                    #endif
                    let leaf = Sizing.measureLeaf(child, rule, offer)
                    child.withLayoutState { $0.store(leaf, intent: .assignment) }
                    metrics = leaf.metrics
                }
                guard !metrics.hasBaseline else { return nil }
                size = metrics.size
                pass.plans.append(
                    ChildPlan(
                        index: index, key: offer, singleProposal: true,
                        visibility: rule.visibility, overflow: rule.overflow, x: x, y: y))
            }
            edge = coordinate(origin + (row ? size.width : size.height))
        }
        accepted = true
        let range = base..<pass.plans.count
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.record {
            $0.plansBuilt += range.count
            $0.membershipRepairs += 1
            $0.skippedMembers += count - range.count
        }
        #endif
        let line: Sizing.Reuse =
            fixed
            ? (row ? .independentRow(edge) : .independentColumn(edge)) : .measuredLine
        return Prepared(
            sizing: Sizing(
                key: key, metrics: LayoutMetrics(size: key.constrain(LayoutSize())), reuse: line),
            children: range)
    }

    // Independent items keep the same offer on a main-axis resize. Read
    // that offer from the child's last placement, rebuilding it on eviction.
    static func previousPlan(
        _ node: View, _ index: Int, _ style: LayoutRules, _ key: LayoutProposal
    ) -> ChildPlan {
        let child = node.layoutChild(at: index)
        let rules = child.layoutRules
        let proposal =
            child.withLayoutState { $0.placement?.proposal }
            ?? rules.resolve(style.flexOffer(for: rules, in: key))
        return ChildPlan(
            index: index, key: proposal, singleProposal: true, visibility: rules.visibility,
            position: .relative, overflow: rules.overflow)
    }

    // Rebuild the changed membership from attachment identities. A shifted
    // suffix keeps its metrics, but placement must update every ordinal.
    private static func repairWrap(
        _ node: View, _ count: Int, _ style: LayoutRules, _ key: LayoutProposal,
        _ prior: WrapLayout, start: Int, tail: Int, pass: inout LayoutPass
    ) -> Prepared? {
        guard start + tail <= min(count, prior.metrics.count) else { return nil }
        var metrics = Array(prior.metrics.prefix(start))
        metrics.reserveCapacity(count)
        var edits = [ChildPlan]()
        for index in start..<(count - tail) {
            let child = node.layoutChild(at: index)
            let ordinal = child.withLayoutState { $0.dirty ? -1 : Int($0.ordinal) }
            if prior.metrics.indices.contains(ordinal) {
                metrics.append(prior.metrics[ordinal])
                continue
            }
            let rule = child.layoutRules
            guard style.isIndependentItem(rule), !rule.isGrid, child.layoutChildCount == 0
            else { return nil }
            let offer = rule.resolve(style.flexOffer(for: rule, in: key))
            let value = size(child, style: rule, key: offer, pass: &pass)
            guard !value.metrics.hasBaseline else { return nil }
            metrics.append(value.metrics)
            edits.append(
                ChildPlan(
                    index: index, key: offer, singleProposal: true,
                    visibility: rule.visibility, overflow: rule.overflow))
        }
        metrics.append(contentsOf: prior.metrics.suffix(tail))
        return reflow(
            style, key, prior, metrics: metrics, prefix: start, tail: tail,
            partial: true, edits: edits, pass: &pass)
    }

    // A break survives if its last item still fits (or stands alone)
    // and the following item still overflows. Reuse the whole line even
    // when an earlier change translates its cross origin.
    static func reflow(
        _ style: LayoutRules, _ key: LayoutProposal, _ prior: WrapLayout,
        metrics: [LayoutMetrics], prefix: Int, tail: Int, partial: Bool = false,
        edit: ChildPlan? = nil, edits: [ChildPlan] = [], stationary: Int = 0,
        pass: inout LayoutPass
    ) -> Prepared {
        let start = pass.plans.count
        let horizontal = style.flow == .row
        let size = key.constrain(LayoutSize())
        let limit = horizontal ? size.width : size.height
        let gap = horizontal ? style.horizontalGap : style.verticalGap
        let lineGap = horizontal ? style.verticalGap : style.horizontalGap
        let delta = metrics.count - prior.metrics.count
        var lines = [WrapLayout.Line]()
        lines.reserveCapacity(prior.lines.count)
        var old = 0
        var begin = 0
        var cross = 0.0
        var first: Double?
        var last: Double?
        var nextEdit = 0
        func main(_ index: Int) -> Double {
            horizontal ? metrics[index].size.width : metrics[index].size.height
        }
        while begin < metrics.count {
            let suffix = begin >= metrics.count - tail
            let shift = suffix ? delta : 0
            while old < prior.lines.count && prior.lines[old].range.lowerBound < begin - shift {
                old += 1
            }
            var end = begin
            var breadth = 0.0
            var used = 0.0
            var skip = false
            if old < prior.lines.count {
                let line = prior.lines[old]
                let upper = line.range.upperBound + shift
                if line.range.lowerBound + shift == begin, suffix || upper <= prefix,
                    line.range.count == 1 || line.used <= limit,
                    upper == metrics.count || sum(sum(line.used, gap), main(upper)) > limit
                {
                    // The remaining order and offer agree. Cross equality
                    // proves that even zero-height lines can be omitted.
                    if partial, suffix, delta == 0, line.cross == cross {
                        lines.append(contentsOf: prior.lines[old...])
                        #if LAYOUT_DIAGNOSTICS
                        LayoutDiagnostics.record { $0.reusedBreaks += prior.lines.count - old }
                        #endif
                        break
                    }
                    end = upper
                    breadth = line.breadth
                    used = line.used
                    skip = partial && !suffix
                    #if LAYOUT_DIAGNOSTICS
                    LayoutDiagnostics.record { $0.reusedBreaks += 1 }
                    #endif
                }
            }
            if end == begin {
                #if LAYOUT_DIAGNOSTICS
                LayoutDiagnostics.record { $0.wrapLines += 1 }
                #endif
                while end < metrics.count {
                    let extent = sum(end == begin ? 0 : sum(used, gap), main(end))
                    if end > begin && extent > limit { break }
                    used = extent
                    let item = metrics[end].size
                    breadth = max(breadth, horizontal ? item.height : item.width)
                    end += 1
                }
            }
            lines.append(.init(range: begin..<end, cross: cross, breadth: breadth, used: used))
            if !skip {
                var cursor = 0.0
                for i in begin..<end {
                    if i < stationary && i + 1 < metrics.count {
                        cursor = coordinate(cursor + main(i) + gap)
                        continue
                    }
                    var plan = ChildPlan(
                        index: i, key: .init(), singleProposal: true, translate: true)
                    if let edit, edit.index == i {
                        plan = edit
                    } else if nextEdit < edits.count, edits[nextEdit].index == i {
                        plan = edits[nextEdit]
                        nextEdit += 1
                    }
                    plan.x = horizontal ? cursor : cross
                    plan.y = horizontal ? cross : cursor
                    pass.plans.append(plan)
                    if first == nil, let baseline = metrics[i].firstBaseline {
                        first = coordinate(plan.y + baseline)
                    }
                    if let baseline = metrics[i].lastBaseline {
                        last = coordinate(plan.y + baseline)
                    }
                    cursor = coordinate(cursor + main(i) + gap)
                }
            }
            begin = end
            cross = coordinate(cross + breadth + lineGap)
        }
        let range = start..<pass.plans.count
        if stationary > 0, !range.isEmpty { pass.plans[start].omittedEnds = true }
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.record {
            $0.plansBuilt += range.count
            $0.skippedMembers += metrics.count - range.count
        }
        #endif
        return Prepared(
            sizing: Sizing(
                key: key,
                metrics: LayoutMetrics(size: size, firstBaseline: first, lastBaseline: last),
                reuse: .wrapping(WrapLayout(metrics: metrics, lines: lines))), children: range)
    }
}

extension SizingScratch {
    // A sole in-flow child that kept its original flex offer needs no
    // second distribution when the provisional line becomes final. Only
    // the fact that the offer survived is retained, never its position.
    func contributionReuse() -> Sizing.Reuse {
        guard items.count == 1, style.forward, style.wrap == .noWrap,
            inner.direction == .leftToRight, !frame.canResize
        else { return .none }
        let item = items[0]
        let alignment = item.style.alignSelf ?? style.alignItems
        guard item.plan.index == 0, item.plan.singleProposal, !item.deferred,
            item.style.basis == .auto, !item.style.hasOffsets,
            item.style.margin == LayoutInsets(), alignment == .start || alignment == .stretch
        else { return .none }
        return .singleAtOrigin
    }

    func lineReuse() -> Sizing.Reuse {
        // Stretch can change a child's measured width after the break.
        // Use pre-stretch targets and the exact ordered fit comparisons.
        // The published trailing edge is checked separately on resize.
        if horizontal, style.wrap == .wrap, style.forward, style.alignContent == .stretch,
            inner.direction == .leftToRight, inner.permitsReflow(.row),
            inner.height.definite != nil, items.count > 0, frame.dense, mainGap == 0,
            items.indices.allSatisfy({
                let child = items[$0].style
                return child.position == .relative && child.margin == LayoutInsets()
                    && !child.hasOffsets && child.basis == .auto && child.grow == 0
                    && child.width == .auto && child.minWidth == .auto && child.maxWidth == .auto
            })
        {
            var lower = 0.0
            var upper = Double.infinity
            for i in lines.indices {
                let range = lines[i].range
                var used = 0.0
                for j in range {
                    used = sum(used, items[j].basis)
                    lower = max(lower, coordinate(items[j].plan.x + items[j].width))
                }
                // Positive free space excludes shrink and its ordered
                // subtraction roundoff on both the old and new line.
                lower = max(lower, used.nextUp)
                if range.upperBound < items.count {
                    upper = min(upper, sum(used, items[range.upperBound].basis))
                }
            }
            if lower <= inner.width.definite! { return .stretchBreaks(StretchBreaks(lower, upper)) }
        }
        if frame.wrapping {
            let breaks = lines.indices.map { i in
                let line = lines[i]
                let end = items[line.range.upperBound - 1]
                return WrapLayout.Line(
                    range: line.range,
                    cross: horizontal ? end.plan.y : end.plan.x, breadth: line.cross,
                    used: coordinate(horizontal ? end.plan.x + end.width : end.plan.y + end.height))
            }
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.wrapLines += breaks.count }
            #endif
            return .wrapping(
                WrapLayout(metrics: items.indices.map { items[$0].metrics }, lines: breaks))
        }
        let fallback: Sizing.Reuse = frame.fixedLine ? .fixedLine : .none
        guard frame.canResize else { return fallback }
        if frame.fixedLine && frame.independent {
            guard items.count > 0 else { return fallback }
            let last = items[items.count - 1].plan
            return style.flow == .row
                ? .independentRow(coordinate(last.x + last.key.width.definite!))
                : .independentColumn(coordinate(last.y + last.key.height.definite!))
        }
        if !frame.fixedLine, items.count > 0,
            items.indices.allSatisfy({
                items[$0].plan.singleProposal && style.isIndependentItem(items[$0].style)
            })
        {
            return .measuredLine
        }
        var rules = [FlexRule]()
        for i in items.indices {
            let item = items[i]
            guard item.plan.index == i, item.plan.singleProposal,
                let rule = FlexRule(item.style, parent: style, key: item.plan.key)
            else { return fallback }
            if i == 0 { rules.reserveCapacity(items.count) }
            rules.append(rule)
        }
        return FlexRule.compile(rules)
    }

    private var horizontal: Bool { style.flow == .row }
    private var mainGap: Double { horizontal ? style.horizontalGap : style.verticalGap }
    private var crossGap: Double { horizontal ? style.verticalGap : style.horizontalGap }

    private func margin(_ item: Item) -> Double {
        horizontal ? item.style.margin.horizontal : item.style.margin.vertical
    }

    private func clamp(_ value: Double, _ child: LayoutRules) -> Double {
        let base = horizontal ? inner.width.definite : inner.height.definite
        let minimum = (horizontal ? child.minWidth : child.minHeight).length(base) ?? 0
        let maximum =
            (horizontal ? child.maxWidth : child.maxHeight).length(base) ?? .greatestFiniteMagnitude
        return max(minimum, min(maximum, value))
    }

    mutating func formLines() {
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
        frame.mainSize = main.constrain(max(used, longest))
        if needsDistribution {
            for i in lines.indices { distribute(lines[i].range) }
        }
    }

    private mutating func distribute(_ range: Range<Int>) {
        let mode = style.flexSizing
        let gaps = mode == .equalSpacing ? 0 : coordinate(Double(range.count - 1) * mainGap)
        var target = frame.mainSize - gaps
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

    private mutating func resolveFactors(_ range: Range<Int>, target: Double) {
        let growing = range.reduce(0.0) { sum($0, items[$1].target) } < target
        if growing && style.flexSizing == .equalSpacing { return }
        if growing && !range.contains(where: { items[$0].style.grow > 0 }) { return }
        let row = horizontal
        let base = row ? inner.width.definite : inner.height.definite
        withTemporaryAllocation(of: FlexFactor.self, capacity: range.count) { line in
            #if LAYOUT_DIAGNOSTICS
            let bytes = range.count * MemoryLayout<FlexFactor>.stride
            let buffers = bufferBytes
            LayoutDiagnostics.record {
                $0.sizingBuffers(stack: buffers); $0.temporaryBuffer(bytes)
            }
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

    mutating func sizeLines() {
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
        frame.crossSize = axis.constrain(total)
        let extra = max(0, frame.crossSize - total) / Double(max(1, lines.count))
        for l in lines.indices {
            if style.wrap == .noWrap {
                lines[l].cross = frame.crossSize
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

    mutating func placeLines(assigning: Bool) -> LayoutSize {
        let size =
            horizontal
            ? LayoutSize(width: frame.mainSize, height: frame.crossSize)
            : LayoutSize(width: frame.crossSize, height: frame.mainSize)
        if !assigning && !items.indices.contains(where: { items[$0].metrics.hasBaseline }) {
            return size
        }
        let total =
            lines.indices.reduce(0.0) { sum($0, lines[$1].cross) } + Double(max(0, lines.count - 1))
            * crossGap
        let (start, spacing) = style.alignContent.distribute(
            frame.crossSize - coordinate(total), lines.count)
        let rtl = inner.direction == .rightToLeft
        let reverseMain = style.reverse != (horizontal && rtl)
        let reverseCross = (style.wrap == .wrapReverse) != (!horizontal && rtl)
        var cross = start
        for i in lines.indices {
            let line = lines[i]
            let equalSpacing = style.flexSizing == .equalSpacing
            let gap = equalSpacing ? 0 : mainGap
            let distribution = equalSpacing ? LayoutDistribution.spaceBetween : style.justifyContent
            var used = 0.0
            if distribution != .start && (assigning || !horizontal) {
                used = coordinate(Double(line.range.count - 1) * gap)
                for i in line.range {
                    used = sum(used, horizontal ? items[i].outerWidth : items[i].outerHeight)
                }
            }
            var (cursor, space) = distribution.distribute(frame.mainSize - used, line.range.count)
            let origin = reverseCross ? frame.crossSize - cross - line.cross : cross
            for i in line.range {
                let item = items[i]
                if !assigning && horizontal && !item.metrics.hasBaseline { continue }
                let alignment = item.style.alignSelf ?? style.alignItems
                let outer = horizontal ? item.outerWidth : item.outerHeight
                let main = reverseMain ? frame.mainSize - cursor - outer : cursor
                let margin = item.style.margin
                let free = line.cross - (horizontal ? item.outerHeight : item.outerWidth)
                let offset = reverseCross ? free - alignment.offset(free) : alignment.offset(free)
                if horizontal {
                    if assigning { items[i].plan.x = coordinate(main + margin.left) }
                    let baseline = alignment == .firstBaseline || alignment == .lastBaseline
                    let y =
                        baseline
                        ? line.baselines.offset(item, alignment: alignment, height: line.cross)
                        : margin.top + offset
                    items[i].plan.y = coordinate(origin + y)
                } else {
                    if assigning { items[i].plan.x = coordinate(origin + margin.left + offset) }
                    items[i].plan.y = coordinate(main + margin.top)
                }
                cursor = coordinate(cursor + outer + gap + space)
            }
            cross = coordinate(cross + line.cross + crossGap + spacing)
        }
        return size
    }
}
