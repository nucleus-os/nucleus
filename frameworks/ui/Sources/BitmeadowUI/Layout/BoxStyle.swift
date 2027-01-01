/// The authored values a view keeps. Few views set the uncommon fields, so
/// those share one allocation that exists only when some field differs
/// from its default.
struct AuthoredStyle {
    let width, height, basis: LayoutLength
    let grow, shrink: Double
    private let gap: Double
    private let rowGap, columnGap: Double?
    let flow: LayoutFlow
    let reverse: Bool
    let wrap: LayoutWrap
    let flexSizing: LayoutFlexSizing
    let justifyContent, alignContent: LayoutDistribution
    let alignItems, justifyItems: LayoutAlignment
    let alignSelf, justifySelf: LayoutAlignment?
    let position: LayoutPosition
    let visibility: LayoutVisibility
    let overflow: LayoutOverflow
    fileprivate let uncommon: Uncommon?

    static let initial = AuthoredStyle(.viewDefault)

    fileprivate final class Uncommon: Sendable {
        let horizontalPriorities, verticalPriorities: LayoutPriorities
        let minWidth, maxWidth, minHeight, maxHeight: LayoutDistance
        let aspectRatio: Double?
        let margin, border, padding: LayoutInsets
        let offsets: LayoutOffsets
        let grid: LayoutGrid?
        let gridColumn, gridRow: LayoutPlacement

        init(_ style: borrowing LayoutStyle) {
            horizontalPriorities = style.horizontalPriorities
            verticalPriorities = style.verticalPriorities
            minWidth = style.minWidth
            maxWidth = style.maxWidth
            minHeight = style.minHeight
            maxHeight = style.maxHeight
            aspectRatio = style.aspectRatio
            margin = style.margin
            border = style.border
            padding = style.padding
            offsets = style.offsets
            grid = style.grid
            gridColumn = style.gridColumn
            gridRow = style.gridRow
        }
    }

    init(_ style: borrowing LayoutStyle) {
        width = style.width
        height = style.height
        basis = style.basis
        grow = style.grow
        shrink = style.shrink
        gap = style.gap
        rowGap = style.rowGap
        columnGap = style.columnGap
        flow = style.flow
        reverse = style.reverse
        wrap = style.wrap
        flexSizing = style.flexSizing
        justifyContent = style.justifyContent
        alignContent = style.alignContent
        alignItems = style.alignItems
        justifyItems = style.justifyItems
        alignSelf = style.alignSelf
        justifySelf = style.justifySelf
        position = style.position
        visibility = style.visibility
        overflow = style.overflow
        let plain =
            style.horizontalPriorities == LayoutPriorities()
            && style.verticalPriorities == LayoutPriorities()
            && style.minWidth == .auto && style.maxWidth == .auto && style.minHeight == .auto
            && style.maxHeight == .auto && style.aspectRatio == nil
            && style.margin == LayoutInsets() && style.border == LayoutInsets()
            && style.padding == LayoutInsets() && style.offsets == LayoutOffsets()
            && style.grid == nil && style.gridColumn == LayoutPlacement()
            && style.gridRow == LayoutPlacement()
        uncommon = plain ? nil : Uncommon(style)
    }

    var grid: LayoutGrid? { uncommon?.grid }
    var horizontalGap: Double { extent(columnGap ?? gap) }
    var verticalGap: Double { extent(rowGap ?? gap) }

    var style: LayoutStyle {
        var value = LayoutStyle(flow: flow, width: width, height: height, gap: gap)
        value.rowGap = rowGap
        value.columnGap = columnGap
        value.basis = basis
        value.grow = grow
        value.shrink = shrink
        value.reverse = reverse
        value.wrap = wrap
        value.flexSizing = flexSizing
        value.justifyContent = justifyContent
        value.alignContent = alignContent
        value.alignItems = alignItems
        value.justifyItems = justifyItems
        value.alignSelf = alignSelf
        value.justifySelf = justifySelf
        value.position = position
        value.visibility = visibility
        value.overflow = overflow
        guard let uncommon else { return value }
        value.horizontalPriorities = uncommon.horizontalPriorities
        value.verticalPriorities = uncommon.verticalPriorities
        value.minWidth = uncommon.minWidth
        value.maxWidth = uncommon.maxWidth
        value.minHeight = uncommon.minHeight
        value.maxHeight = uncommon.maxHeight
        value.aspectRatio = uncommon.aspectRatio
        value.margin = uncommon.margin
        value.border = uncommon.border
        value.padding = uncommon.padding
        value.offsets = uncommon.offsets
        value.grid = uncommon.grid
        value.gridColumn = uncommon.gridColumn
        value.gridRow = uncommon.gridRow
        return value
    }
}

/// How a container arranges its items. A change reads every item again.
struct Arrangement: Equatable {
    let rowGap, columnGap: Double
    let row: Bool
    let reverse: Bool
    let wrap: LayoutWrap
    let sharing: LayoutFlexSizing
    let justifyContent, alignContent: LayoutDistribution
    let alignItems, justifyItems: LayoutAlignment
}

/// The fields layout reads for every node, stored in node order.
struct BoxStyle {
    let width, height, basis: LayoutLength
    let grow, shrink: Double
    let arrangement: Arrangement
    /// Index of this node's uncommon fields, or -1 while all are default.
    var rare: Int32 = -1
    let alignSelf, justifySelf: LayoutAlignment?
    let position: LayoutPosition
    let visibility: LayoutVisibility
    /// Whether what overflows this box counts as its parent's overflow.
    let propagatesOverflow: Bool

    init(_ style: borrowing AuthoredStyle, collapsed: Bool) {
        width = style.width
        height = style.height
        basis = style.basis
        grow = style.grow
        shrink = style.shrink
        arrangement = Arrangement(
            rowGap: style.verticalGap, columnGap: style.horizontalGap, row: style.flow == .row,
            reverse: style.reverse, wrap: style.wrap, sharing: style.flexSizing,
            justifyContent: style.justifyContent, alignContent: style.alignContent,
            alignItems: style.alignItems, justifyItems: style.justifyItems)
        alignSelf = style.alignSelf
        justifySelf = style.justifySelf
        position = style.position
        visibility = collapsed ? .excluded : style.visibility
        propagatesOverflow = style.overflow == .visible
    }

    @inline(always) var inFlow: Bool { visibility != .excluded && position != .absolute }
}

/// The fields few nodes set, pooled for those that do.
struct RareStyle {
    let horizontalPriorities, verticalPriorities: LayoutPriorities
    let minWidth, maxWidth, minHeight, maxHeight: LayoutDistance
    let aspectRatio: Double
    let margin, border, edges: LayoutInsets
    let offsets: LayoutOffsets
    let hasOffsets: Bool
    let gridColumn, gridRow: LayoutPlacement

    init?(_ authored: borrowing AuthoredStyle) {
        guard let style = authored.uncommon else { return nil }
        horizontalPriorities = style.horizontalPriorities
        verticalPriorities = style.verticalPriorities
        minWidth = style.minWidth
        maxWidth = style.maxWidth
        minHeight = style.minHeight
        maxHeight = style.maxHeight
        aspectRatio = style.aspectRatio.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? .absent
        margin = style.margin
        border = style.border
        edges = LayoutInsets(
            top: sum(border.top, style.padding.top), right: sum(border.right, style.padding.right),
            bottom: sum(border.bottom, style.padding.bottom),
            left: sum(border.left, style.padding.left))
        offsets = style.offsets
        hasOffsets = offsets != LayoutOffsets()
        gridColumn = style.gridColumn
        gridRow = style.gridRow
    }
}
