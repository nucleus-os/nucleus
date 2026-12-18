// Compile only constants. Percentage bases, direction and the intrinsic
// sizing mode belong to the current offer, even on a retained child.
struct LayoutRules: Sendable {
    var width: LayoutLength
    var height: LayoutLength
    let basis: LayoutLength
    let grow: Double
    let shrink: Double
    let horizontalGap: Double
    let verticalGap: Double
    private let details: Details?
    let flow: LayoutFlow
    let reverse: Bool
    let wrap: LayoutWrap
    let flexSizing: LayoutFlexSizing
    let justifyContent: LayoutDistribution
    let alignContent: LayoutDistribution
    let alignItems: LayoutAlignment
    let alignSelf: LayoutAlignment?
    let justifyItems: LayoutAlignment
    let justifySelf: LayoutAlignment?
    let position: LayoutPosition
    let overflow: LayoutOverflow
    var visibility: LayoutVisibility
    let dependsOnWidth: Bool
    let dependsOnHeight: Bool
    let simple: Bool
    let forward: Bool
    let hasOffsets: Bool
    let isGrid: Bool
    // The parent still checks alignment, direction, visibility and the
    // actual proposal. A collapsed view can override visibility on read.
    enum LineRole: Sendable { case general, fixed, share, measured }
    let lineRole: LineRole

    init(_ style: borrowing LayoutStyle) {
        width = style.width
        height = style.height
        basis = style.basis
        grow = style.grow
        shrink = style.shrink
        horizontalGap = extent(style.columnGap ?? style.gap)
        verticalGap = extent(style.rowGap ?? style.gap)
        flow = style.flow
        reverse = style.reverse
        wrap = style.wrap
        flexSizing = style.flexSizing
        justifyContent = style.justifyContent
        alignContent = style.alignContent
        alignItems = style.alignItems
        alignSelf = style.alignSelf
        justifyItems = style.justifyItems
        justifySelf = style.justifySelf
        position = style.position
        overflow = style.overflow
        visibility = style.visibility
        dependsOnWidth = Self.usesBase(width, style.minWidth, style.maxWidth)
        dependsOnHeight = Self.usesBase(height, style.minHeight, style.maxHeight)
        hasOffsets = style.offsets != LayoutOffsets()
        isGrid = style.grid != nil
        let hasMargin = style.margin != LayoutInsets()
        let hasEdges = style.border != LayoutInsets() || style.padding != LayoutInsets()
        simple =
            position == .relative && grow == 0 && shrink == 0 && basis == .auto
            && !hasMargin && !hasOffsets
        forward =
            !isGrid && !reverse && flexSizing == .flexible && justifyContent == .start && !hasEdges
        if hasEdges || hasMargin || hasOffsets || isGrid || style.aspectRatio != nil
            || style.minWidth != .auto || style.maxWidth != .auto
            || style.minHeight != .auto || style.maxHeight != .auto
            || style.gridColumn != LayoutPlacement() || style.gridRow != LayoutPlacement()
        {
            details = Details(style)
        } else {
            details = nil
        }
        if details == nil, position == .relative, basis == .auto,
            case .points = width, case .points = height
        {
            if simple {
                lineRole = .fixed
            } else if grow == 1 && overflow == .visible {
                lineRole = .share
            } else {
                lineRole = .general
            }
        } else if simple, details == nil, width == .auto, height == .auto {
            lineRole = .measured
        } else {
            lineRole = .general
        }
    }

    private static func usesBase(
        _ length: LayoutLength, _ min: LayoutDistance, _ max: LayoutDistance
    ) -> Bool {
        switch (length, min, max) {
        case (.percent, _, _), (_, .percent, _), (_, _, .percent): true
        default: false
        }
    }

    // Share uncommon fields across the record and all active proposals.
    private final class Details: Sendable {
        let minWidth, maxWidth, minHeight, maxHeight: LayoutDistance
        let aspectRatio: Double?
        let margin, border, padding, insets: LayoutInsets
        let offsets: LayoutOffsets
        let grid: LayoutGrid?
        let gridColumn, gridRow: LayoutPlacement

        init(_ style: borrowing LayoutStyle) {
            minWidth = style.minWidth
            maxWidth = style.maxWidth
            minHeight = style.minHeight
            maxHeight = style.maxHeight
            aspectRatio = style.aspectRatio
            margin = style.margin
            border = style.border
            padding = style.padding
            insets = LayoutInsets(
                top: sum(border.top, padding.top), right: sum(border.right, padding.right),
                bottom: sum(border.bottom, padding.bottom), left: sum(border.left, padding.left))
            offsets = style.offsets
            grid = style.grid
            gridColumn = style.gridColumn
            gridRow = style.gridRow
        }
    }

    var minWidth: LayoutDistance { details?.minWidth ?? .auto }
    var maxWidth: LayoutDistance { details?.maxWidth ?? .auto }
    var minHeight: LayoutDistance { details?.minHeight ?? .auto }
    var maxHeight: LayoutDistance { details?.maxHeight ?? .auto }
    var aspectRatio: Double? { details?.aspectRatio }
    var margin: LayoutInsets { details?.margin ?? .init() }
    var border: LayoutInsets { details?.border ?? .init() }
    var insets: LayoutInsets { details?.insets ?? .init() }
    var offsets: LayoutOffsets { details?.offsets ?? .init() }
    var grid: LayoutGrid? { details?.grid }
    var gridColumn: LayoutPlacement { details?.gridColumn ?? .init() }
    var gridRow: LayoutPlacement { details?.gridRow ?? .init() }

    // Store authored values once. Preserve padding independently of
    // summed insets and the original gaps independently of resolution.
    struct Authored {
        let rules: LayoutRules
        private let gap: Double
        private let rowGap, columnGap: Double?

        static let initial = Authored(.viewDefault)

        init(_ style: borrowing LayoutStyle) {
            rules = LayoutRules(style)
            gap = style.gap
            rowGap = style.rowGap
            columnGap = style.columnGap
        }

        var style: LayoutStyle {
            var value = LayoutStyle(
                flow: rules.flow, width: rules.width, height: rules.height,
                padding: rules.details?.padding ?? .init(), gap: gap)
            value.rowGap = rowGap
            value.columnGap = columnGap
            value.minWidth = rules.minWidth
            value.maxWidth = rules.maxWidth
            value.minHeight = rules.minHeight
            value.maxHeight = rules.maxHeight
            value.aspectRatio = rules.aspectRatio
            value.margin = rules.margin
            value.border = rules.border
            value.basis = rules.basis
            value.grow = rules.grow
            value.shrink = rules.shrink
            value.reverse = rules.reverse
            value.wrap = rules.wrap
            value.flexSizing = rules.flexSizing
            value.justifyContent = rules.justifyContent
            value.alignContent = rules.alignContent
            value.alignItems = rules.alignItems
            value.alignSelf = rules.alignSelf
            value.justifyItems = rules.justifyItems
            value.justifySelf = rules.justifySelf
            value.grid = rules.grid
            value.gridColumn = rules.gridColumn
            value.gridRow = rules.gridRow
            value.position = rules.position
            value.offsets = rules.offsets
            value.visibility = rules.visibility
            value.overflow = rules.overflow
            return value
        }
    }
}
