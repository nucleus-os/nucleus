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

// An absent dimension is NaN.
extension Double {
    @inline(always) static var absent: Double { .nan }
    @inline(always) var present: Bool { self == self }
    @inline(always) func or(_ other: Double) -> Double { self == self ? self : other }
    /// Identity, under which two absent dimensions are equal.
    @inline(always) func matches(_ other: Double) -> Bool { bitPattern == other.bitPattern }
}

/// A pair of dimensions. Subscripting with the flow's direction gives the
/// main dimension and with its negation the cross dimension.
public struct Extent: BitwiseCopyable, Equatable {
    public var width: Double
    public var height: Double
    public init(width: Double = 0, height: Double = 0) {
        self.width = width
        self.height = height
    }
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

package enum Length: BitwiseCopyable {
    case auto
    case points(Double)
    /// A fraction of the parent's content box.
    case fraction(Double)
    case minContent
    case maxContent

    @inline(always) func resolve(_ base: Double) -> Double {
        switch self {
        case .points(let value): extent(value)
        case .fraction(let value): base.present ? coordinate(base * extent(value)) : .absent
        case .auto, .minContent, .maxContent: .absent
        }
    }
    /// A positioned edge, which unlike a length may be negative.
    @inline(always) func offset(_ base: Double) -> Double {
        switch self {
        case .points(let value): value.isFinite ? value : 0
        case .fraction(let value):
            base.present ? coordinate(base * (value.isFinite ? value : 0)) : .absent
        case .auto, .minContent, .maxContent: .absent
        }
    }
    @inline(always) var intrinsic: Double? {
        switch self {
        case .minContent: Axis.minContent
        case .maxContent: Axis.maxContent
        default: nil
        }
    }
    @inline(always) var isFraction: Bool { if case .fraction = self { true } else { false } }
    @inline(always) var isAuto: Bool { if case .auto = self { true } else { false } }
}

/// The space a parent offers on one axis, normalized so that equal offers
/// are equal values. Modes use negative numbers, outside every length.
struct Axis: BitwiseCopyable, Equatable {
    static let unbounded = -1.0
    static let minContent = -2.0
    static let maxContent = -3.0

    var minimum: Double
    /// An upper bound or one of the modes.
    var space: Double
    /// The only acceptable length, or -1.
    var fixed: Double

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
    func resolving(_ length: Length, _ lower: Length, _ upper: Length, base: Double) -> Axis {
        let floor = lower.resolve(base).or(0)
        let ceiling = max(floor, upper.resolve(base).or(.greatestFiniteMagnitude))
        let limit = self.limit
        let low = min(limit.or(.greatestFiniteMagnitude), max(minimum, floor))
        var space = length.intrinsic ?? self.space
        if ceiling < .greatestFiniteMagnitude || limit.present {
            space = max(low, min(limit.or(.greatestFiniteMagnitude), ceiling))
        }
        let target = fixed >= 0 ? fixed : length.resolve(base)
        return Axis(
            minimum: low, space: space,
            definite: target.present ? max(floor, min(ceiling, target)) : .absent)
    }

    @inline(always) func fixing(_ target: Double) -> Axis {
        Axis(minimum: minimum, space: space, definite: constrain(target))
    }

    @inline(always) func inset(_ amount: Double) -> Axis {
        if amount == 0 { return self }
        return Axis(
            minimum: minimum - amount, space: space >= 0 ? extent(space - amount) : space,
            definite: fixed >= 0 ? extent(fixed - amount) : .absent)
    }

    /// What a container passes on to a child before any sharing.
    @inline(always) func child(main: Bool, margin: Double, sized: Bool) -> Axis {
        if space <= Self.minContent { return Axis(space: space) }
        let limit = self.limit
        return !main && !sized && limit.present ? Axis(space: max(0, limit - margin)) : Axis()
    }

    /// Whether two offers put the same question. A definite length makes
    /// the bounds around it irrelevant, except in the intrinsic modes.
    @inline(always) func asks(_ other: Axis) -> Bool {
        self == other
            || (fixed >= 0 && fixed == other.fixed && space >= Self.unbounded
                && other.space >= Self.unbounded)
    }
}

struct Offer: BitwiseCopyable, Equatable {
    var width = Axis()
    var height = Axis()
    @inline(always) subscript(horizontal: Bool) -> Axis {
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
}

/// The bounds a view's measurement sees.
public struct Bounds: BitwiseCopyable, Equatable {
    public let minWidth: Double
    public let maxWidth: Double
    public let minHeight: Double
    public let maxHeight: Double

    init(_ offer: Offer) {
        func upper(_ axis: Axis) -> Double {
            if axis.fixed >= 0 { return axis.fixed }
            if axis.space >= 0 { return axis.space }
            return axis.space == Axis.minContent ? axis.minimum : .infinity
        }
        minWidth = offer.width.definite.or(offer.width.minimum)
        minHeight = offer.height.definite.or(offer.height.minimum)
        maxWidth = max(minWidth, upper(offer.width))
        maxHeight = max(minHeight, upper(offer.height))
    }
    func constrain(_ size: Extent) -> Extent {
        Extent(
            width: max(minWidth, min(maxWidth, extent(size.width))),
            height: max(minHeight, min(maxHeight, extent(size.height))))
    }
}

package struct Insets: BitwiseCopyable, Equatable {
    package var left = 0.0
    package var right = 0.0
    package var top = 0.0
    package var bottom = 0.0
    package init(left: Double = 0, right: Double = 0, top: Double = 0, bottom: Double = 0) {
        self.left = left
        self.right = right
        self.top = top
        self.bottom = bottom
    }
    @inline(always) var total: Extent { Extent(width: sum(left, right), height: sum(top, bottom)) }
    @inline(always) var start: Extent { Extent(width: left, height: top) }
}

package enum Alignment: UInt8, BitwiseCopyable {
    case start, end, center, stretch, firstBaseline, lastBaseline
    @inline(always) var isBaseline: Bool { self == .firstBaseline || self == .lastBaseline }
    @inline(always) func offset(_ free: Double) -> Double {
        switch self {
        case .center: free / 2
        case .end: free
        default: 0
        }
    }
}
package enum Wrap: UInt8, BitwiseCopyable { case none, forward, reverse }
package enum Sharing: UInt8, BitwiseCopyable { case flexible, equal, proportional, equalSpacing }
package enum Visibility: UInt8, BitwiseCopyable { case visible, hidden, excluded }
package enum Position: UInt8, BitwiseCopyable { case `static`, relative, absolute }
package struct Offsets: BitwiseCopyable {
    package var left = Length.auto
    package var right = Length.auto
    package var top = Length.auto
    package var bottom = Length.auto
    package init() {}
    var isEmpty: Bool { left.isAuto && right.isAuto && top.isAuto && bottom.isAuto }
}
package enum Distribution: UInt8, BitwiseCopyable {
    case start, end, center, spaceBetween, spaceAround, spaceEvenly, stretch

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

package struct FlexStyle: BitwiseCopyable {
    package var row = true
    package var alignItems = Alignment.start
    package var alignSelf: Alignment?
    package var justify = Distribution.start
    package var width = Length.auto
    package var height = Length.auto
    package var minWidth = Length.auto
    package var minHeight = Length.auto
    package var maxWidth = Length.auto
    package var maxHeight = Length.auto
    package var basis = Length.auto
    package var grow = 0.0
    package var shrink = 0.0
    /// The lowest compression priority on a line gives up space first and
    /// the lowest hugging priority takes spare space first. Equal
    /// priorities share by `shrink` and `grow`.
    package var compression: Int16 = 0
    package var hugging: Int16 = 0
    package var rowGap = 0.0
    package var columnGap = 0.0
    package var reverse = false
    package var wrap = Wrap.none
    package var alignContent = Distribution.start
    package var sharing = Sharing.flexible
    package var aspectRatio: Double?
    package var position = Position.relative
    package var offsets = Offsets()
    package var visibility = Visibility.visible
    /// Whether what overflows this box counts as its parent's overflow.
    package var propagatesOverflow = true
    package var margin = Insets()
    package var padding = Insets()
    package var border = Insets()
    package init() {}

    @inline(always) var hasEdges: Bool { padding != Insets() || border != Insets() }
    var inFlow: Bool { visibility != .excluded && position != .absolute }

    /// This box's own size and limits applied to an offer.
    @inline(always)
    func resolve(_ offer: Offer, base: Extent, width: Length, height: Length) -> Offer {
        var result = Offer(
            width: offer.width.resolving(width, minWidth, maxWidth, base: base.width),
            height: offer.height.resolving(height, minHeight, maxHeight, base: base.height))
        if let aspectRatio, aspectRatio.isFinite, aspectRatio > 0 {
            if result.width.fixed >= 0, result.height.fixed < 0, height.isAuto {
                result.height = result.height.fixing(coordinate(result.width.fixed / aspectRatio))
            } else if result.height.fixed >= 0, result.width.fixed < 0, width.isAuto {
                result.width = result.width.fixing(coordinate(result.height.fixed * aspectRatio))
            }
        }
        return result
    }
    @inline(always) func resolve(_ offer: Offer, base: Extent) -> Offer {
        resolve(offer, base: base, width: width, height: height)
    }
    @inline(always) var edges: Insets {
        Insets(
            left: sum(border.left, padding.left), right: sum(border.right, padding.right),
            top: sum(border.top, padding.top), bottom: sum(border.bottom, padding.bottom))
    }
}

package struct Frame: BitwiseCopyable, Equatable {
    static let zero = Frame(x: 0, y: 0, width: 0, height: 0)
    package var x: Double
    package var y: Double
    package var width: Double
    package var height: Double
}

/// What a node publishes beyond its frame. Most nodes publish nothing more.
package struct Details: BitwiseCopyable {
    package var visibility = Visibility.visible
    package var contentInsets = Insets()
    /// How far descendants extend beyond each edge.
    package var overflow = Insets()
    package var firstBaseline = Double.absent
    package var lastBaseline = Double.absent

    func matches(_ other: Details) -> Bool {
        visibility == other.visibility && contentInsets == other.contentInsets
            && overflow == other.overflow && firstBaseline.matches(other.firstBaseline)
            && lastBaseline.matches(other.lastBaseline)
    }
}

/// The farthest edges of a container's children, in its coordinates.
struct Reach: BitwiseCopyable {
    var left = -Double.infinity
    var right = -Double.infinity
    var top = -Double.infinity
    var bottom = -Double.infinity

    @inline(always) mutating func include(_ frame: Frame, _ overflow: Insets) {
        left = max(left, overflow.left - frame.x)
        top = max(top, overflow.top - frame.y)
        right = max(right, frame.x + frame.width + overflow.right)
        bottom = max(bottom, frame.y + frame.height + overflow.bottom)
    }
    @inline(always) func overflow(_ size: Extent) -> Insets {
        Insets(
            left: max(0, left), right: max(0, right - size.width),
            top: max(0, top), bottom: max(0, bottom - size.height))
    }
}
