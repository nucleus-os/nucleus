// Saturate intermediate coordinates before they reach host state.
func coordinate(_ value: Double) -> Double {
    if value.isNaN { return 0 }
    return max(-Double.greatestFiniteMagnitude, min(Double.greatestFiniteMagnitude, value))
}

extension LayoutDistance {
    func offset(_ base: Double?) -> Double? {
        switch self {
        case .points(let length): return length.isFinite ? length : 0
        case .percent(let fraction):
            return base.map { coordinate($0 * (fraction.isFinite ? fraction : 0)) }
        default: return nil
        }
    }

    func length(_ base: Double?) -> Double? { offset(base).map(extent) }
}

extension LayoutLength {
    func length(_ base: Double?) -> Double? {
        switch self {
        case .points(let value): extent(value)
        case .percent(let fraction): base.map { coordinate($0 * extent(fraction)) }
        default: nil
        }
    }

    var intrinsic: LayoutSpace? {
        switch self {
        case .minContent: .minContent
        case .maxContent: .maxContent
        default: nil
        }
    }
}

extension LayoutAxis {
    var limit: Double? {
        if let definite { return definite }
        if case .limited(let upper) = available { return upper }
        return nil
    }

    func fixing(_ target: Double) -> LayoutAxis {
        LayoutAxis(minimum: minimum, available: available, definite: constrain(target))
    }

    func resolving(_ length: LayoutLength, min lower: LayoutDistance, max upper: LayoutDistance)
        -> LayoutAxis
    {
        let floor = lower.length(percentageBase) ?? 0
        let ceiling = Swift.max(floor, upper.length(percentageBase) ?? .greatestFiniteMagnitude)
        let low = Swift.min(limit ?? .greatestFiniteMagnitude, Swift.max(minimum, floor))
        var space = length.intrinsic ?? available
        if ceiling < .greatestFiniteMagnitude || limit != nil {
            space = .limited(Swift.max(low, Swift.min(limit ?? .greatestFiniteMagnitude, ceiling)))
        }
        // A parent assignment can override a preferred size, but item limits
        // still apply. Consume percentage references before caching the key.
        let target = (definite ?? length.length(percentageBase)).map {
            Swift.max(floor, Swift.min(ceiling, $0))
        }
        return LayoutAxis(minimum: low, available: space, definite: target)
    }

    func inset(_ amount: Double) -> LayoutAxis {
        var space = available
        if case .limited(let upper) = space { space = .limited(upper - amount) }
        return LayoutAxis(
            minimum: minimum - amount, available: space, definite: definite.map { $0 - amount })
    }

    func child(main: Bool, margin: Double, fixed: Bool) -> LayoutAxis {
        let space: LayoutSpace
        switch available {
        case .minContent, .maxContent: space = available
        default:
            if !main, !fixed, let limit {
                space = .limited(max(0, limit - margin))
            } else {
                space = .unbounded
            }
        }
        return LayoutAxis(available: space, percentageBase: definite)
    }
}

extension LayoutProposal {
    func inset(_ edges: LayoutInsets) -> Self {
        var result = self
        result.width = width.inset(edges.horizontal)
        result.height = height.inset(edges.vertical)
        return result
    }

    func constrain(_ size: LayoutSize) -> LayoutSize {
        LayoutSize(width: width.constrain(size.width), height: height.constrain(size.height))
    }
}

extension LayoutStyle {
    var insets: LayoutInsets {
        LayoutInsets(
            top: sum(border.top, padding.top), right: sum(border.right, padding.right),
            bottom: sum(border.bottom, padding.bottom), left: sum(border.left, padding.left))
    }

    var horizontalGap: Double { extent(columnGap ?? gap) }
    var verticalGap: Double { extent(rowGap ?? gap) }

    func resolve(_ proposal: LayoutProposal) -> LayoutProposal {
        var result = proposal
        result.width = proposal.width.resolving(width, min: minWidth, max: maxWidth)
        result.height = proposal.height.resolving(height, min: minHeight, max: maxHeight)
        if let ratio = aspectRatio, ratio.isFinite, ratio > 0 {
            if let w = result.width.definite, result.height.definite == nil, height == .auto {
                result.height = result.height.fixing(coordinate(w / ratio))
            } else if let h = result.height.definite, result.width.definite == nil, width == .auto {
                result.width = result.width.fixing(coordinate(h * ratio))
            }
        }
        return result
    }

    func outer(_ inner: LayoutMetrics, key: LayoutProposal) -> LayoutMetrics {
        let edges = insets
        let size = key.constrain(
            LayoutSize(
                width: sum(inner.size.width, edges.horizontal),
                height: sum(inner.size.height, edges.vertical)))
        return LayoutMetrics(
            size: size, firstBaseline: inner.firstBaseline.map { sum(edges.top, $0) },
            lastBaseline: inner.lastBaseline.map { sum(edges.top, $0) })
    }
}

extension LayoutDistribution {
    func distribute(_ free: Double, _ count: Int) -> (start: Double, spacing: Double) {
        guard count > 0 else { return (0, 0) }
        let positive = max(0, free)
        switch self {
        case .end: return (free, 0)
        case .center: return (free / 2, 0)
        case .spaceBetween where count > 1: return (0, positive / Double(count - 1))
        case .spaceAround:
            let gap = positive / Double(count)
            return (gap / 2, gap)
        case .spaceEvenly:
            let gap = positive / Double(count + 1)
            return (gap, gap)
        default: return (0, 0)
        }
    }
}

extension LayoutAlignment {
    func offset(_ free: Double) -> Double {
        switch self {
        case .center: free / 2
        case .end: free
        default: 0
        }
    }
}

// Only positions, proposals and stable child indices survive the pass.
// Styles and scratch arrays never retain host storage.
struct ChildPlan: Sendable {
    let index: Int
    var key: LayoutProposal
    var singleProposal = false
    var visibility = LayoutVisibility.visible
    var position = LayoutPosition.relative
    var overflow = LayoutOverflow.visible
    var x = 0.0
    var y = 0.0
}

struct Item {
    var plan: ChildPlan
    let style: LayoutStyle
    var metrics = LayoutMetrics()
    var needsSize = true
    var deferred = false
    var column = 0
    var row = 0
    var basis = 0.0
    var target = 0.0
    var violation = 0.0
    var frozen = false

    var width: Double { metrics.size.width }
    var height: Double { metrics.size.height }
    var outerWidth: Double { sum(width, style.margin.horizontal) }
    var outerHeight: Double { sum(height, style.margin.vertical) }

    mutating func request(_ key: LayoutProposal) {
        if plan.key != key {
            plan.singleProposal = false
            plan.key = key
            needsSize = true
        }
    }
}

struct Baselines {
    private var first: Double?
    private var last: Double?
    private var afterFirst = 0.0
    private var afterLast = 0.0

    mutating func include(_ item: Item, alignment: LayoutAlignment) {
        let margin = item.style.margin
        switch alignment {
        case .firstBaseline:
            let baseline = item.metrics.firstBaseline ?? item.height
            first = max(first ?? 0, sum(margin.top, baseline))
            afterFirst = max(afterFirst, sum(margin.bottom, item.height - baseline))
        case .lastBaseline:
            let baseline = item.metrics.lastBaseline ?? item.height
            last = max(last ?? 0, sum(margin.bottom, item.height - baseline))
            afterLast = max(afterLast, sum(margin.top, baseline))
        default: break
        }
    }

    var height: Double { max(sum(first ?? 0, afterFirst), sum(last ?? 0, afterLast)) }

    func offset(_ item: Item, alignment: LayoutAlignment, height: Double) -> Double {
        switch alignment {
        case .firstBaseline: return (first ?? 0) - (item.metrics.firstBaseline ?? item.height)
        case .lastBaseline: return height - (last ?? 0) - (item.metrics.lastBaseline ?? item.height)
        default: return item.style.margin.top + alignment.offset(height - item.outerHeight)
        }
    }
}
