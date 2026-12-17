// Logical lengths are finite and nonnegative. Only positions can be negative.
func extent(_ value: Double) -> Double {
    value.isFinite ? max(0, value) : 0
}

func sum(_ a: Double, _ b: Double) -> Double {
    min(a + b, .greatestFiniteMagnitude)
}

/// A measured extent in logical units.
public struct LayoutSize: Equatable, Sendable {
    /// Horizontal extent.
    public let width: Double
    /// Vertical extent.
    public let height: Double

    /// Replaces negative and nonfinite dimensions with zero.
    public init(width: Double = 0, height: Double = 0) {
        self.width = extent(width)
        self.height = extent(height)
    }
}

/// Physical distances from the four edges of a box.
public struct LayoutInsets: Equatable, Sendable {
    /// Distance at the top edge.
    public let top: Double
    /// Distance at the right edge.
    public let right: Double
    /// Distance at the bottom edge.
    public let bottom: Double
    /// Distance at the left edge.
    public let left: Double

    /// Replaces negative and nonfinite distances with zero.
    public init(top: Double = 0, right: Double = 0, bottom: Double = 0, left: Double = 0) {
        self.top = extent(top)
        self.right = extent(right)
        self.bottom = extent(bottom)
        self.left = extent(left)
    }

    var horizontal: Double { sum(left, right) }
    var vertical: Double { sum(top, bottom) }
}

/// The size and optional text baselines of one box.
public struct LayoutMetrics: Equatable, Sendable {
    /// Extent of the box.
    public let size: LayoutSize
    /// Distance from the top edge to the first baseline.
    public let firstBaseline: Double?
    /// Distance from the top edge to the last baseline.
    public let lastBaseline: Double?

    /// Discards nonfinite baselines and bounds the remaining offsets by the height.
    public init(
        size: LayoutSize = .init(), firstBaseline: Double? = nil, lastBaseline: Double? = nil
    ) {
        self.size = size
        self.firstBaseline = firstBaseline.flatMap {
            $0.isFinite ? min(size.height, extent($0)) : nil
        }
        self.lastBaseline = lastBaseline.flatMap {
            $0.isFinite ? min(size.height, extent($0)) : nil
        }
    }
}

/// A rectangle relative to the parent's top left corner.
public struct LayoutFrame: Equatable, Sendable {
    /// Horizontal position, increasing to the right.
    public let x: Double
    /// Vertical position, increasing downward.
    public let y: Double
    /// Outer extent including padding.
    public let size: LayoutSize
}

/// Geometry published by a placement pass.
public struct LayoutResult: Equatable, Sendable {
    /// Participation and visibility of this box after ancestor exclusion.
    public let visibility: LayoutVisibility
    /// Parent-local box. A root starts at the origin.
    public let frame: LayoutFrame
    /// Insets from the frame to the content area.
    public let contentInsets: LayoutInsets
    /// Distances that descendants extend beyond each edge of the frame.
    public let overflow: LayoutInsets
    /// First baseline relative to the frame's top edge.
    public let firstBaseline: Double?
    /// Last baseline relative to the frame's top edge.
    public let lastBaseline: Double?

    func at(x: Double, y: Double) -> LayoutResult {
        LayoutResult(
            visibility: visibility, frame: LayoutFrame(x: x, y: y, size: frame.size),
            contentInsets: contentInsets,
            overflow: overflow, firstBaseline: firstBaseline, lastBaseline: lastBaseline)
    }
}

/// Space offered on one axis, including explicit intrinsic sizing queries.
public enum LayoutSpace: Equatable, Sendable {
    /// No upper bound.
    case unbounded
    /// An upper bound in logical units.
    case limited(Double)
    /// Ask for the smallest intrinsic contribution.
    case minContent
    /// Ask for the preferred unwrapped contribution.
    case maxContent
}

/// Independent constraints and percentage reference for a single axis.
public struct LayoutAxis: Equatable, Sendable {
    /// Lower bound in logical units.
    public let minimum: Double
    /// The available space or intrinsic query.
    public let available: LayoutSpace
    /// A required size, if known, clamped to the offered range.
    public let definite: Double?
    /// The reference length for a percentage, or nil while indefinite.
    public let percentageBase: Double?

    /// Normalizes a range. Positive infinity means unbounded space. Invalid
    /// maxima collapse to the minimum. Equal bounds imply a definite size.
    public init(
        minimum: Double = 0, available: LayoutSpace = .unbounded,
        definite: Double? = nil, percentageBase: Double? = nil
    ) {
        let lower = extent(minimum)
        self.minimum = lower
        self.percentageBase = percentageBase.flatMap { $0.isFinite ? extent($0) : nil }
        let fixed = definite.flatMap { $0.isFinite ? max(lower, $0) : nil }
        if case .limited(let limit) = available {
            if limit == .infinity {
                self.available = .unbounded
                self.definite = fixed
            } else {
                let upper = max(lower, extent(limit))
                self.available = .limited(upper)
                self.definite = lower == upper ? lower : fixed.map { min(upper, $0) }
            }
        } else {
            self.available = available
            self.definite = fixed
        }
    }

    /// Resolves a content contribution against this axis.
    public func constrain(_ length: Double) -> Double {
        if let definite { return definite }
        let value = max(minimum, extent(length))
        if case .limited(let upper) = available { return min(upper, value) }
        return value
    }
}

/// Order of inline placement.
public enum LayoutDirection: Sendable {
    /// Begin at the left edge.
    case leftToRight
    /// Begin at the right edge.
    case rightToLeft
}

/// All external sizing and placement inputs for a box.
public struct LayoutProposal: Equatable, Sendable {
    /// Horizontal constraints.
    public var width: LayoutAxis
    /// Vertical constraints.
    public var height: LayoutAxis
    /// Inline direction shared by the subtree.
    public var direction: LayoutDirection
    /// Change this value when global measurement inputs such as fonts change.
    public var environmentRevision: UInt64

    /// Offers unbounded space by default.
    public init(
        width: LayoutAxis = .init(), height: LayoutAxis = .init(),
        direction: LayoutDirection = .leftToRight, environmentRevision: UInt64 = 0
    ) {
        self.width = width
        self.height = height
        self.direction = direction
        self.environmentRevision = environmentRevision
    }
}

/// A requested length including padding.
public enum LayoutLength: Equatable, Sendable {
    /// Use the size of the content.
    case auto
    /// A length in logical units.
    case points(Double)
    /// A fraction of a definite reference length. One represents 100%.
    /// Without a reference this resolves like an automatic length.
    case percent(Double)
    /// Request the minimum intrinsic contribution.
    case minContent
    /// Request the preferred unwrapped contribution.
    case maxContent
}

/// An ordered sequence of children on one axis.
public enum LayoutFlow: Sendable {
    /// Arrange along the inline direction.
    case row
    /// Arrange from top to bottom.
    case column
}

/// Box dimensions and the placement of immediate children.
public struct LayoutStyle: Equatable, Sendable {
    /// Main axis for child placement.
    public var flow: LayoutFlow
    /// Preferred outer width.
    public var width: LayoutLength
    /// Preferred outer height.
    public var height: LayoutLength
    /// Space reserved inside the box.
    public var padding: LayoutInsets
    /// Distance between consecutive children. Invalid distances resolve to zero.
    public var gap: Double
    /// Space between rows, overriding the common gap.
    public var rowGap: Double?
    /// Space between columns, overriding the common gap.
    public var columnGap: Double?
    /// Lower bound on outer width.
    public var minWidth: LayoutDistance = .auto
    /// Upper bound on outer width.
    public var maxWidth: LayoutDistance = .auto
    /// Lower bound on outer height.
    public var minHeight: LayoutDistance = .auto
    /// Upper bound on outer height.
    public var maxHeight: LayoutDistance = .auto
    /// Preferred outer width divided by height when one dimension is automatic.
    public var aspectRatio: Double?
    /// Space reserved outside the box.
    public var margin = LayoutInsets()
    /// Border thickness inside the outer dimensions and outside padding.
    public var border = LayoutInsets()
    /// Main-axis contribution before distributing free space.
    public var basis: LayoutLength = .auto
    /// Weight for distributing positive free space.
    public var grow: Double = 0
    /// Weight for shrinking, scaled by the item's basis.
    public var shrink: Double = 0
    /// Reverse the main axis without changing sibling identities.
    public var reverse = false
    /// Flex line breaking and stacking direction.
    public var wrap: LayoutWrap = .noWrap
    /// Policy for allocating a flex line's main-axis extent.
    public var flexSizing: LayoutFlexSizing = .flexible
    /// Main-axis distribution in flex or column distribution in grid.
    public var justifyContent: LayoutDistribution = .start
    /// Cross-axis distribution of flex lines or grid rows.
    public var alignContent: LayoutDistribution = .start
    /// Default cross-axis alignment of children.
    public var alignItems: LayoutAlignment = .start
    /// Override the parent's cross-axis alignment for this item.
    public var alignSelf: LayoutAlignment?
    /// Default inline alignment inside grid areas.
    public var justifyItems: LayoutAlignment = .stretch
    /// Override grid inline alignment for this item.
    public var justifySelf: LayoutAlignment?
    /// A grid definition selects grid layout. A nil definition selects flex.
    public var grid: LayoutGrid?
    /// Placement in the parent's grid columns.
    public var gridColumn = LayoutPlacement()
    /// Placement in the parent's grid rows.
    public var gridRow = LayoutPlacement()
    /// Participation in flow and selection of the containing block.
    public var position: LayoutPosition = .relative
    /// Physical offsets for positioned boxes.
    public var offsets = LayoutOffsets()
    /// Whether to reserve space and expose visible results.
    public var visibility: LayoutVisibility = .visible
    /// How descendant overflow contributes to ancestors.
    public var overflow: LayoutOverflow = .visible

    /// Creates a content-sized column by default.
    public init(
        flow: LayoutFlow = .column, width: LayoutLength = .auto, height: LayoutLength = .auto,
        padding: LayoutInsets = .init(), gap: Double = 0
    ) {
        self.flow = flow
        self.width = width
        self.height = height
        self.padding = padding
        self.gap = gap
    }
}
