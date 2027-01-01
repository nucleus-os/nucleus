// Lengths saturate instead of overflowing, and an undefined coordinate is
// zero. The order of these operations is part of the result.
@inline(always) func extent(_ value: Double) -> Double { value.isFinite ? max(0, value) : 0 }
@inline(always) func sum(_ a: Double, _ b: Double) -> Double {
    min(a + b, .greatestFiniteMagnitude)
}
@inline(always) func coordinate(_ value: Double) -> Double {
    if value != value { return 0 }
    return max(-.greatestFiniteMagnitude, min(.greatestFiniteMagnitude, value))
}

// An absent dimension is NaN, which keeps every value one word wide.
extension Double {
    @inline(always) static var absent: Double { .nan }
    @inline(always) var present: Bool { self == self }
    @inline(always) func or(_ other: Double) -> Double { self == self ? self : other }
    /// Identity, under which two absent dimensions are equal.
    @inline(always) func matches(_ other: Double) -> Bool { bitPattern == other.bitPattern }
    @inline(always) var optional: Double? { self == self ? self : nil }
}

/// A pair of dimensions. Subscripting with the flow's direction gives the
/// main dimension and with its negation the cross dimension.
struct Extent: BitwiseCopyable, Equatable {
    static var absent: Extent { Extent(width: .absent, height: .absent) }

    var width = 0.0
    var height = 0.0
    @inline(always) subscript(horizontal: Bool) -> Double {
        get { horizontal ? width : height }
        set { if horizontal { width = newValue } else { height = newValue } }
    }
}

/// A box's size and the distances from its top edge to its baselines.
struct Metrics: BitwiseCopyable {
    let size: Extent
    let first: Double
    let last: Double
    @inline(always) init(_ size: Extent = Extent(), first: Double = .absent, last: Double = .absent)
    {
        self.size = size
        self.first = first.isFinite ? min(size.height, extent(first)) : .absent
        self.last = last.isFinite ? min(size.height, extent(last)) : .absent
    }
    @inline(always) var hasBaseline: Bool { first.present || last.present }
}

/// The space a parent offers on one axis, normalized so that equal offers
/// are equal values. Modes use negative numbers, outside every length.
struct OfferAxis: BitwiseCopyable, Equatable, Sendable {
    static let unbounded = -1.0
    static let minContent = -2.0
    static let maxContent = -3.0

    var minimum: Double
    /// An upper bound or one of the modes.
    var space: Double
    /// The only acceptable length, or -1.
    var fixed: Double

    /// Positive infinity means unbounded. An upper bound below the minimum
    /// collapses to it, and equal bounds imply a definite length.
    @inline(always) init(minimum: Double = 0, space: Double = unbounded, definite: Double = .absent)
    {
        let lower = extent(minimum)
        let target = definite.isFinite ? max(lower, definite) : -1
        self.minimum = lower
        if space >= 0, space != .infinity {
            let upper = max(lower, space)
            self.space = upper
            fixed = lower == upper ? lower : target >= 0 ? min(upper, target) : -1
        } else {
            self.space = space >= 0 ? Self.unbounded : space
            fixed = target
        }
    }

    @inline(always) var definite: Double { fixed >= 0 ? fixed : .absent }
    @inline(always) var limit: Double { fixed >= 0 ? fixed : space >= 0 ? space : .absent }

    @inline(always) func constrain(_ length: Double) -> Double {
        if fixed >= 0 { return fixed }
        let value = max(minimum, extent(length))
        return space >= 0 ? min(space, value) : value
    }

    /// A child's own preferred size and limits applied to this offer. A
    /// parent's definite size replaces a preferred one but not the limits.
    @inline(always)
    func resolving(
        _ length: LayoutLength, _ lower: LayoutDistance, _ upper: LayoutDistance, base: Double
    ) -> OfferAxis {
        let floor = lower.length(base).or(0)
        let ceiling = max(floor, upper.length(base).or(.greatestFiniteMagnitude))
        let limit = self.limit
        let low = min(limit.or(.greatestFiniteMagnitude), max(minimum, floor))
        var space = length.intrinsic ?? self.space
        if ceiling < .greatestFiniteMagnitude || limit.present {
            space = max(low, min(limit.or(.greatestFiniteMagnitude), ceiling))
        }
        let target = fixed >= 0 ? fixed : length.length(base)
        return OfferAxis(
            minimum: low, space: space,
            definite: target.present ? max(floor, min(ceiling, target)) : .absent)
    }

    @inline(always) func fixing(_ target: Double) -> OfferAxis {
        OfferAxis(minimum: minimum, space: space, definite: constrain(target))
    }

    @inline(always) func inset(_ amount: Double) -> OfferAxis {
        if amount == 0 { return self }
        return OfferAxis(
            minimum: minimum - amount, space: space >= 0 ? extent(space - amount) : space,
            definite: fixed >= 0 ? extent(fixed - amount) : .absent)
    }

    /// What a container passes on to a child before any sharing.
    @inline(always) func child(main: Bool, margin: Double, sized: Bool) -> OfferAxis {
        if space <= Self.minContent { return OfferAxis(space: space) }
        let limit = self.limit
        return !main && !sized && limit.present
            ? OfferAxis(space: max(0, limit - margin)) : OfferAxis()
    }

    /// Whether two offers put the same question. A definite length makes
    /// the bounds around it irrelevant, except in the intrinsic modes.
    @inline(always) func asks(_ other: OfferAxis) -> Bool {
        self == other
            || (fixed >= 0 && fixed == other.fixed && space >= Self.unbounded
                && other.space >= Self.unbounded)
    }
}

/// What a parent offers a child. Percentages are already resolved.
struct Offer: BitwiseCopyable, Equatable {
    var width = OfferAxis()
    var height = OfferAxis()
    @inline(always) subscript(horizontal: Bool) -> OfferAxis {
        get { horizontal ? width : height }
        set { if horizontal { width = newValue } else { height = newValue } }
    }
    @inline(always) func asks(_ other: Offer) -> Bool {
        width.asks(other.width) && height.asks(other.height)
    }
    @inline(always) func inset(_ amount: Extent) -> Offer {
        Offer(width: width.inset(amount.width), height: height.inset(amount.height))
    }
    @inline(always) func constrain(_ size: Extent) -> Extent {
        Extent(width: width.constrain(size.width), height: height.constrain(size.height))
    }
    @inline(always) var definite: Extent { Extent(width: width.definite, height: height.definite) }
}

extension LayoutLength {
    @inline(always) func length(_ base: Double) -> Double {
        switch self {
        case .points(let value): extent(value)
        case .percent(let fraction): base.present ? coordinate(base * extent(fraction)) : .absent
        case .auto, .minContent, .maxContent: .absent
        }
    }
    @inline(always) var intrinsic: Double? {
        switch self {
        case .minContent: OfferAxis.minContent
        case .maxContent: OfferAxis.maxContent
        default: nil
        }
    }
    @inline(always) var isPercent: Bool { if case .percent = self { true } else { false } }
    @inline(always) var isAuto: Bool { if case .auto = self { true } else { false } }
}

extension LayoutDistance {
    @inline(always) func length(_ base: Double) -> Double {
        switch self {
        case .auto: .absent
        case .points(let value): extent(value)
        case .percent(let fraction): base.present ? coordinate(base * extent(fraction)) : .absent
        }
    }
    /// A positioned edge, which unlike a length may be negative.
    @inline(always) func offset(_ base: Double) -> Double {
        switch self {
        case .auto: .absent
        case .points(let value): value.isFinite ? value : 0
        case .percent(let fraction):
            base.present ? coordinate(base * (fraction.isFinite ? fraction : 0)) : .absent
        }
    }
    @inline(always) var isPercent: Bool { if case .percent = self { true } else { false } }
}

extension LayoutInsets {
    @inline(always) var total: Extent { Extent(width: horizontal, height: vertical) }
    @inline(always) var start: Extent { Extent(width: left, height: top) }
}

extension LayoutAlignment {
    @inline(always) var isBaseline: Bool { self == .firstBaseline || self == .lastBaseline }
    @inline(always) func offset(_ free: Double) -> Double {
        switch self {
        case .center: free / 2
        case .end: free
        default: 0
        }
    }
}

extension LayoutDistribution {
    @inline(always) func place(_ free: Double, _ count: Int) -> (start: Double, spacing: Double) {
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

/// A published rectangle in the parent's coordinates.
struct Placed: BitwiseCopyable, Equatable {
    static var zero: Placed { Placed(x: 0, y: 0, width: 0, height: 0) }
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

/// The space that items aligned by their baselines need around them.
struct Baselines: BitwiseCopyable {
    private var first = 0.0
    private var last = 0.0
    private var afterFirst = 0.0
    private var afterLast = 0.0

    mutating func include(
        _ align: LayoutAlignment, _ answer: Metrics, _ margin: Extent, _ marginStart: Extent
    ) {
        let height = answer.size.height
        let end = margin.height - marginStart.height
        switch align {
        case .firstBaseline:
            let baseline = answer.first.or(height)
            first = max(first, sum(marginStart.height, baseline))
            afterFirst = max(afterFirst, sum(end, height - baseline))
        case .lastBaseline:
            let baseline = answer.last.or(height)
            last = max(last, sum(end, height - baseline))
            afterLast = max(afterLast, sum(marginStart.height, baseline))
        default: break
        }
    }
    var height: Double { max(sum(first, afterFirst), sum(last, afterLast)) }
    func offset(_ align: LayoutAlignment, _ answer: Metrics, _ height: Double) -> Double {
        let own = answer.size.height
        return align == .firstBaseline
            ? first - answer.first.or(own) : height - last - answer.last.or(own)
    }
}

/// The farthest edges of a container's children, in its coordinates.
struct Reach: BitwiseCopyable {
    private var left = -Double.infinity
    private var right = -Double.infinity
    private var top = -Double.infinity
    private var bottom = -Double.infinity

    @inline(always) mutating func include(_ frame: Placed, _ overflow: LayoutInsets) {
        left = max(left, overflow.left - frame.x)
        top = max(top, overflow.top - frame.y)
        right = max(right, frame.x + frame.width + overflow.right)
        bottom = max(bottom, frame.y + frame.height + overflow.bottom)
    }
    @inline(always) mutating func include(_ other: Reach) {
        left = max(left, other.left)
        right = max(right, other.right)
        top = max(top, other.top)
        bottom = max(bottom, other.bottom)
    }
    @inline(always) func overflow(_ size: Extent) -> LayoutInsets {
        LayoutInsets(
            top: max(0, top), right: max(0, right - size.width),
            bottom: max(0, bottom - size.height), left: max(0, left))
    }
}
