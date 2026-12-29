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
}

/// Space offered on one axis, including explicit intrinsic sizing queries.
enum LayoutSpace: Equatable, Sendable {
    /// No upper bound.
    case unbounded
    /// An upper bound in logical units.
    case limited(Double)
    /// Ask for the smallest intrinsic contribution.
    case minContent
    /// Ask for the preferred unwrapped contribution.
    case maxContent
}

/// A root's constraints on one axis and the reference for its percentages.
struct LayoutAxis: Equatable, Sendable {
    let offer: OfferAxis
    let percentageBase: Double?

    /// Normalizes a range. Positive infinity means unbounded space. Invalid
    /// maxima collapse to the minimum. Equal bounds imply a definite size.
    init(
        minimum: Double = 0, available: LayoutSpace = .unbounded,
        definite: Double? = nil, percentageBase: Double? = nil
    ) {
        let space =
            switch available {
            case .unbounded: OfferAxis.unbounded
            case .limited(let limit): limit == .infinity ? limit : extent(limit)
            case .minContent: OfferAxis.minContent
            case .maxContent: OfferAxis.maxContent
            }
        offer = OfferAxis(minimum: minimum, space: space, definite: definite ?? .absent)
        self.percentageBase = percentageBase.flatMap { $0.isFinite ? extent($0) : nil }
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
struct LayoutProposal: Equatable, Sendable {
    /// Horizontal constraints.
    var width: LayoutAxis
    /// Vertical constraints.
    var height: LayoutAxis
    /// Inline direction shared by the subtree.
    var direction: LayoutDirection
    /// Change this value when global measurement inputs such as fonts change.
    var environmentRevision: UInt64

    /// Offers unbounded space by default.
    init(
        width: LayoutAxis = .init(), height: LayoutAxis = .init(),
        direction: LayoutDirection = .leftToRight, environmentRevision: UInt64 = 0
    ) {
        self.width = width
        self.height = height
        self.direction = direction
        self.environmentRevision = environmentRevision
    }

    var offer: Offer { Offer(width: width.offer, height: height.offer) }
    var base: Extent {
        Extent(width: width.percentageBase ?? .absent, height: height.percentageBase ?? .absent)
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

/// Relative resistance to resizing an item along one axis of a flex line.
/// Lower values yield first. Equal priorities share by the flex weights.
/// In a flexible line, a zero weight prevents growth or compression.
/// A filling stack assigns unit weights. Both respect size limits.
public struct LayoutPriorities: Equatable, Sendable {
    /// Resistance to growing beyond the preferred size.
    public var hugging: UInt16
    /// Resistance to shrinking below the preferred size.
    public var compressionResistance: UInt16

    /// Creates the priorities for one axis. Only their relative order matters.
    public init(hugging: UInt16 = 250, compressionResistance: UInt16 = 750) {
        self.hugging = hugging
        self.compressionResistance = compressionResistance
    }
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
    /// Orders growth and compression when the parent shares space in a row.
    public var horizontalPriorities = LayoutPriorities()
    /// Orders growth and compression when the parent shares space in a column.
    public var verticalPriorities = LayoutPriorities()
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
