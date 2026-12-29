/// Whether a box contributes to the layout and should be displayed.
public enum LayoutVisibility: Sendable {
    /// Lay out and display the box.
    case visible
    /// Lay out the box but suppress display.
    case hidden
    /// Remove this subtree from flow and publish zero frames.
    case excluded
}

/// Overflow propagation. Views own clipping and scrolling.
public enum LayoutOverflow: Sendable {
    /// Include descendant overflow in the parent's extent.
    case visible
    /// Stop overflow propagation at this box.
    case clip
    /// Retain this box's overflow for scrolling and stop propagation.
    case scroll
}

/// How to position a box and its absolutely positioned descendants.
public enum LayoutPosition: Sendable {
    /// Participate in flow without establishing a containing block.
    case `static`
    /// Reserve the original space and offset this box after flow.
    case relative
    /// Position outside flow against the nearest positioned ancestor or root.
    case absolute
}

/// A size limit or positioned offset. An automatic value imposes no constraint.
public enum LayoutDistance: Equatable, Sendable {
    /// Leave the edge or size unconstrained.
    case auto
    /// A distance in logical units.
    case points(Double)
    /// A fraction of the containing length, automatic when indefinite.
    case percent(Double)
}

/// Offsets from physical edges. Automatic edges impose no constraint.
public struct LayoutOffsets: Equatable, Sendable {
    /// Distance from the top.
    public var top: LayoutDistance
    /// Distance from the right.
    public var right: LayoutDistance
    /// Distance from the bottom.
    public var bottom: LayoutDistance
    /// Distance from the left.
    public var left: LayoutDistance

    /// Positive offsets move inward. Negative offsets move outward.
    public init(
        top: LayoutDistance = .auto, right: LayoutDistance = .auto,
        bottom: LayoutDistance = .auto, left: LayoutDistance = .auto
    ) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }
}

/// The direction in which a stack places its arranged subviews.
public enum StackAxis: Sendable {
    /// From the leading edge toward the trailing edge.
    case horizontal
    /// From top to bottom.
    case vertical
}

/// How a Swift stack uses the space along its axis.
public enum StackDistribution: Sendable {
    /// Let priorities decide which children grow and shrink first.
    case fill
    /// Give each child the same share, subject to limits and compression resistance.
    case fillEqually
    /// Share in proportion to preferred sizes, subject to limits and compression resistance.
    case fillProportionally
    /// Keep the specified gap as a minimum. Children with below-default
    /// hugging expand first, then the gaps share any remaining surplus.
    case equalSpacing
}

/// How each flex line apportions the available main-axis extent.
public enum LayoutFlexSizing: Sendable {
    /// Distribute surplus and deficit using the individual flex factors.
    case flexible
    /// Fill the line in priority order. Give every member unit growth
    /// and shrink factors, respecting its minimum and maximum sizes.
    /// With `.spaceBetween`, gaps grow before members at or above
    /// the default hugging priority.
    case fill
    /// Assign equal shares before applying item limits.
    case equal
    /// Allocate space in proportion to the preferred sizes.
    case proportional
    /// Preserve preferred sizes by contracting gaps before shrinking items.
    case equalSpacing
}

/// Flex line formation.
public enum LayoutWrap: Sendable {
    /// Keep one line even when the children overflow.
    case noWrap
    /// Break before an item that would exceed the available main size.
    case wrap
    /// Break lines and reverse the cross axis.
    case wrapReverse
}

/// Distribution of remaining space between items or tracks.
public enum LayoutDistribution: Sendable {
    /// Pack toward the start edge.
    case start
    /// Pack toward the end edge.
    case end
    /// Center the group.
    case center
    /// Divide space between adjacent items.
    case spaceBetween
    /// Give each item equal space on either side.
    case spaceAround
    /// Give all spaces including the two outer spaces equal size.
    case spaceEvenly
    /// Expand automatic grid tracks or flex lines to consume extra space.
    case stretch
}

/// Alignment within a line or grid area.
public enum LayoutAlignment: Sendable {
    /// Align to the start edge.
    case start
    /// Align to the end edge.
    case end
    /// Center the item.
    case center
    /// Expand an automatic dimension to fill its area.
    case stretch
    /// Align first text baselines, falling back to the bottom edge.
    case firstBaseline
    /// Align last text baselines, falling back to the bottom edge.
    case lastBaseline
}

/// The sizing function for a grid track.
public enum LayoutTrack: Equatable, Sendable {
    /// Fixed logical length.
    case fixed(Double)
    /// Fraction of a definite grid size, otherwise content-sized.
    case percent(Double)
    /// Minimum intrinsic contribution of the items.
    case minContent
    /// Maximum intrinsic contribution of the items.
    case maxContent
    /// Content-sized track eligible for stretching.
    case auto
    /// Content-sized track bounded by two logical lengths.
    case bounded(minimum: Double, maximum: Double)
    /// Positive weight for sharing remaining space.
    case fraction(Double)
}

/// Zero-based grid placement. Each axis is limited to 1,024 tracks.
public struct LayoutPlacement: Equatable, Sendable {
    /// Starting track or nil for automatic placement.
    public let start: Int?
    /// Number of tracks occupied, including the starting track.
    public let span: Int

    /// Bounds the start and span before arithmetic. Automatic placement
    /// saturates at the final available area when the grid fills.
    public init(start: Int? = nil, span: Int = 1) {
        self.start = start.map { max(0, min($0, LayoutGrid.limit - 1)) }
        self.span = max(1, min(span, LayoutGrid.limit - (self.start ?? 0)))
    }
}

/// A row-major grid. Explicit and implicit tracks share the same bounds.
public struct LayoutGrid: Equatable, Sendable {
    /// Maximum number of tracks in each dimension.
    public static let limit = 1024
    /// Explicit column definitions in inline order.
    public let columns: [LayoutTrack]
    /// Explicit row definitions in block order.
    public let rows: [LayoutTrack]
    /// Sizing for columns outside the explicit grid.
    public let autoColumn: LayoutTrack
    /// Sizing for rows outside the explicit grid.
    public let autoRow: LayoutTrack

    /// Keeps up to the track limit on each axis.
    public init(
        columns: [LayoutTrack] = [], rows: [LayoutTrack] = [],
        autoColumn: LayoutTrack = .auto, autoRow: LayoutTrack = .auto
    ) {
        self.columns = Array(columns.prefix(Self.limit))
        self.rows = Array(rows.prefix(Self.limit))
        self.autoColumn = autoColumn
        self.autoRow = autoRow
    }
}
