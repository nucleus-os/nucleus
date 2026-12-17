import Aufbau
import Testing

private func fixed(_ width: Double, _ height: Double) -> LayoutStyle {
    LayoutStyle(width: .points(width), height: .points(height))
}

private func add(
    _ tree: LayoutTree, _ parent: LayoutNode, _ style: LayoutStyle,
    measure: LayoutTree.Measure? = nil
) throws -> LayoutNode {
    let child = tree.create(style: style, measure: measure)
    try tree.insert(child, into: parent)
    return child
}

@Test func scaledShrinkLimitsAndFractionalGrowFreeze() throws {
    let tree = LayoutTree()
    let root = tree.create(style: LayoutStyle(flow: .row, gap: 5))
    var first = fixed(100, 20)
    first.minWidth = .points(84)
    first.maxWidth = .points(112)
    first.shrink = 1
    first.grow = 1
    let a = try add(tree, root, first)
    var sibling = fixed(50, 20)
    sibling.shrink = 1
    sibling.grow = 1
    let b = try add(tree, root, sibling)
    let c = try add(tree, root, sibling)
    try tree.layout(root, proposal: LayoutProposal(width: LayoutAxis(definite: 170)))
    #expect(try tree.result(of: a)?.frame.size.width == 84)
    #expect(try tree.result(of: b)?.frame.size.width == 38)
    #expect(try tree.result(of: c)?.frame.x == 132)
    try tree.layout(root, proposal: LayoutProposal(width: LayoutAxis(definite: 260)))
    #expect(try tree.result(of: a)?.frame.size.width == 112)
    #expect(try tree.result(of: b)?.frame.size.width == 69)
    first.minWidth = .auto
    try tree.setStyle(first, for: a)
    try tree.layout(root, proposal: LayoutProposal(width: LayoutAxis(definite: 170)))
    #expect(try tree.result(of: a)?.frame.size.width == 80)
    #expect(try tree.result(of: b)?.frame.size.width == 40)
}

@Test func opposingFlexBoundsCanReleaseTheSmallerViolation() throws {
    let tree = LayoutTree()
    let root = tree.create(style: LayoutStyle(flow: .row))
    var child = fixed(20, 10)
    child.grow = 1
    var lower = child
    lower.minWidth = .points(45)
    var upper = child
    upper.maxWidth = .points(32)
    let a = try add(tree, root, lower)
    let b = try add(tree, root, upper)
    let c = try add(tree, root, child)
    // Both limits bind at one third of 100. After the minimum freezes,
    // neither remaining child reaches the maximum.
    try tree.layout(root, proposal: LayoutProposal(width: LayoutAxis(definite: 100)))
    #expect(try tree.result(of: a)?.frame.size.width == 45)
    #expect(try tree.result(of: b)?.frame.size.width == 27.5)
    #expect(try tree.result(of: c)?.frame.x == 72.5)
    try tree.layout(root, proposal: LayoutProposal(width: LayoutAxis(definite: 160)))
    #expect(try tree.result(of: a)?.frame.size.width == 64)
    #expect(try tree.result(of: b)?.frame.size.width == 32)
    #expect(try tree.result(of: c)?.frame.size.width == 64)
}

@Test func intrinsicFlexBasisOverridesPreferredMainSize() throws {
    let tree = LayoutTree()
    let root = tree.create(style: LayoutStyle(flow: .row))
    var style = fixed(100, 16)
    style.basis = .minContent
    let child = try add(tree, root, style) { offer in
        let width = offer.width.available == .minContent ? 24.0 : 76
        return LayoutMetrics(size: LayoutSize(width: width, height: 16))
    }
    try tree.layout(root)
    #expect(try tree.result(of: child)?.frame.size.width == 24)
    style.basis = .maxContent
    try tree.setStyle(style, for: child)
    try tree.layout(root)
    #expect(try tree.result(of: child)?.frame.size.width == 76)
}

@Test func wrappingUsesFinalWidthsAndBothBaselines() throws {
    let tree = LayoutTree()
    var style = LayoutStyle(flow: .row, width: .points(90))
    style.alignItems = .lastBaseline
    let root = tree.create(style: style)
    var leaf = LayoutStyle()
    leaf.shrink = 1
    var widths: [Double] = []
    let a = try add(tree, root, leaf) { offer in
        let width = offer.width.constrain(100)
        widths.append(width)
        let height = width < 100 ? 32.0 : 16.0
        return LayoutMetrics(
            size: LayoutSize(width: width, height: height),
            firstBaseline: 10, lastBaseline: height - 6)
    }
    let b = try add(tree, root, fixed(30, 20)) { _ in
        LayoutMetrics(size: LayoutSize(width: 30, height: 20), firstBaseline: 12, lastBaseline: 12)
    }
    try tree.layout(root)
    #expect(widths == [100, 60])
    #expect(try tree.result(of: a)?.frame.size.height == 32)
    #expect(try tree.result(of: b)?.frame.y == 14)
    #expect(try tree.result(of: root)?.frame.size.height == 34)
    style.alignItems = .firstBaseline
    try tree.setStyle(style, for: root)
    try tree.layout(root)
    #expect(try tree.result(of: a)?.frame.y == 2)
    #expect(try tree.result(of: b)?.frame.y == 0)
    #expect(widths == [100, 60])
}

@Test func reverseWrapStretchDistributionAndVisibility() throws {
    let tree = LayoutTree()
    var style = LayoutStyle(flow: .row, width: .points(100), height: .points(84), gap: 4)
    style.reverse = true
    style.wrap = .wrapReverse
    style.justifyContent = .spaceBetween
    style.alignContent = .stretch
    style.alignItems = .stretch
    let root = tree.create(style: style)
    var item = LayoutStyle(width: .points(40))
    let first = try add(tree, root, item)
    item.visibility = .hidden
    let second = try add(tree, root, item)
    let last = try add(tree, root, LayoutStyle(width: .points(40)))
    let rtl = LayoutProposal(direction: .rightToLeft)
    try tree.layout(root, proposal: rtl)
    #expect(try tree.result(of: first)?.frame.x == 0)
    #expect(try tree.result(of: first)?.frame.y == 44)
    #expect(try tree.result(of: second)?.frame.x == 60)
    #expect(try tree.result(of: second)?.visibility == .hidden)
    #expect(try tree.result(of: last)?.frame.y == 0)
    #expect(try tree.result(of: last)?.frame.size.height == 40)
    item.visibility = .excluded
    try tree.setStyle(item, for: second)
    try tree.layout(root)
    #expect(try tree.result(of: first)?.frame.x == 60)
    #expect(try tree.result(of: last)?.frame.x == 0)
    #expect(try tree.result(of: last)?.frame.size.height == 84)
    #expect(try tree.result(of: second)?.frame.size == LayoutSize())
}

@Test func staticAncestorsForwardThePaddingBoxAndClipOverflow() throws {
    let tree = LayoutTree()
    var style = fixed(120, 80)
    style.border = LayoutInsets(top: 2, right: 4, bottom: 2, left: 4)
    style.padding = LayoutInsets(top: 6, left: 8)
    let root = tree.create(style: style)
    var middle = fixed(50, 20)
    middle.position = .static
    middle.margin = LayoutInsets(top: 2, left: 3)
    let box = try add(tree, root, middle)
    var floating = LayoutStyle(height: .points(12))
    floating.position = .absolute
    floating.offsets = LayoutOffsets(right: .points(-10), bottom: .points(0), left: .percent(0.25))
    let label = try add(tree, box, floating)
    try tree.layout(root)
    #expect(try tree.result(of: root)?.contentInsets.left == 12)
    #expect(try tree.result(of: box)?.frame.x == 15)
    #expect(try tree.result(of: label)?.frame.x == 17)
    #expect(try tree.result(of: label)?.frame.y == 56)
    #expect(try tree.result(of: label)?.frame.size.width == 94)
    #expect(try tree.result(of: root)?.overflow.right == 6)
    middle.overflow = .scroll
    middle.margin = LayoutInsets(top: 12, left: 9)
    try tree.setStyle(middle, for: box)
    try tree.layout(root)
    #expect(try tree.result(of: label)?.frame.x == 11)
    #expect(try tree.result(of: label)?.frame.y == 46)
    #expect(try tree.result(of: box)?.overflow.right == 55)
    #expect(try tree.result(of: root)?.overflow.right == 0)
    middle.position = .relative
    middle.offsets.left = .points(5)
    try tree.setStyle(middle, for: box)
    try tree.layout(root)
    #expect(try tree.result(of: box)?.frame.x == 26)
    #expect(try tree.result(of: label)?.frame.x == 12.5)
    #expect(try tree.result(of: label)?.frame.y == 8)
}

@Test func gridPlacementSpansFractionalTracksAndConstrainedRows() throws {
    let tree = LayoutTree()
    var style = LayoutStyle(width: .points(203), gap: 3)
    style.grid = LayoutGrid(
        columns: [.bounded(minimum: 10, maximum: 40), .fraction(1), .fraction(2)],
        rows: [.auto], autoRow: .fixed(13))
    let root = tree.create(style: style)
    let left = try add(tree, root, fixed(61, 11))
    var span = LayoutStyle(flow: .row)
    span.gridColumn = LayoutPlacement(start: 1, span: 2)
    span.gridRow = LayoutPlacement(start: 0)
    let group = try add(tree, root, span)
    var text = LayoutStyle()
    text.shrink = 1
    let label = try add(tree, group, text) { offer in
        let width = offer.width.constrain(230)
        return LayoutMetrics(size: LayoutSize(width: width, height: width < 230 ? 36 : 18))
    }
    let next = try add(tree, root, LayoutStyle())
    let fraction = try add(tree, root, LayoutStyle())
    try tree.layout(root)
    #expect(try tree.result(of: left)?.frame.x == 0)
    #expect(try tree.result(of: group)?.frame.x == 43)
    #expect(try tree.result(of: label)?.frame.size == LayoutSize(width: 160, height: 36))
    #expect(try tree.result(of: next)?.frame.y == 39)
    #expect(try tree.result(of: root)?.frame.size.height == 52)
    let w = try tree.result(of: fraction)!.frame.size.width
    #expect(abs(w - 157.0 / 3) < 1e-10)
    try tree.layout(root, proposal: LayoutProposal(direction: .rightToLeft))
    #expect(try tree.result(of: group)?.frame.x == 0)
}

@Test func automaticGridWrapsSpansAndReservesCellsAcrossRows() throws {
    let tree = LayoutTree()
    var style = LayoutStyle(gap: 2)
    style.grid = LayoutGrid(columns: [.fixed(10), .fixed(10), .fixed(10)], autoRow: .fixed(8))
    let root = tree.create(style: style)
    var two = LayoutStyle()
    two.gridColumn = LayoutPlacement(span: 2)
    let first = try add(tree, root, two)
    let second = try add(tree, root, two)
    let third = try add(tree, root, LayoutStyle())
    try tree.layout(root)
    #expect(try tree.result(of: first)?.frame.size.width == 22)
    #expect(try tree.result(of: second)?.frame.y == 10)
    #expect(try tree.result(of: third)?.frame.x == 24)
    #expect(try tree.result(of: third)?.frame.y == 10)

    two.gridRow = LayoutPlacement(span: 2)
    try tree.setStyle(two, for: first)
    try tree.layout(root)
    #expect(try tree.result(of: second)?.frame.y == 20)
    #expect(try tree.result(of: third)?.frame.y == 20)
    try tree.remove(first)
    try tree.layout(root)
    #expect(try tree.result(of: second)?.frame.y == 0)
    #expect(try tree.result(of: third)?.frame.y == 0)
}

@Test func gridFindsGapsAcrossOverlappingSpansAndWordBoundaries() throws {
    let tree = LayoutTree()
    var style = LayoutStyle()
    style.grid = LayoutGrid(columns: Array(repeating: .fixed(1), count: 134), autoRow: .fixed(1))
    let root = tree.create(style: style)
    var pair = LayoutStyle()
    pair.gridColumn = LayoutPlacement(span: 2)
    pair.gridRow = LayoutPlacement(start: 0)
    let wide = try add(tree, root, pair)
    let single = try add(tree, root, LayoutStyle())
    // Explicit areas reserve both rows even when they follow automatic
    // children in source order. Only column 63 is free before column 131.
    for range in [0..<63, 64..<129, 127..<131] {
        var area = LayoutStyle()
        area.gridColumn = LayoutPlacement(start: range.lowerBound, span: range.count)
        area.gridRow = LayoutPlacement(start: 0, span: 2)
        _ = try add(tree, root, area)
    }
    var locked = LayoutStyle()
    locked.gridColumn = LayoutPlacement(start: 128)
    let below = try add(tree, root, locked)
    try tree.layout(root)
    #expect(try tree.result(of: wide)?.frame.x == 131)
    #expect(try tree.result(of: single)?.frame.x == 63)
    #expect(try tree.result(of: below)?.frame.y == 2)
}

@Test func mixedGridSkipsFullRowsAtTheTrackLimit() throws {
    let tree = LayoutTree()
    var style = LayoutStyle()
    style.grid = LayoutGrid(autoColumn: .fixed(1), autoRow: .fixed(1))
    let root = tree.create(style: style)
    var area = LayoutStyle()
    area.gridColumn = LayoutPlacement(start: 0, span: LayoutGrid.limit)
    area.gridRow = LayoutPlacement(start: 0, span: LayoutGrid.limit - 1)
    _ = try add(tree, root, area)
    let last = try add(tree, root, LayoutStyle())
    try tree.layout(root)
    #expect(try tree.result(of: last)?.frame.x == 0)
    #expect(try tree.result(of: last)?.frame.y == Double(LayoutGrid.limit - 1))
}

@Test func percentageHeightLimitsUseResolvedGridAreaWithoutStretch() throws {
    let tree = LayoutTree()
    var style = LayoutStyle()
    style.grid = LayoutGrid(columns: [.fixed(40), .fixed(40)], rows: [.fixed(80)])
    let root = tree.create(style: style)
    var short = fixed(10, 10)
    short.minHeight = .percent(0.5)
    var tall = fixed(10, 90)
    tall.maxHeight = .percent(0.75)
    let a = try add(tree, root, short)
    let b = try add(tree, root, tall)
    try tree.layout(root)
    #expect(try tree.result(of: a)?.frame.size.height == 40)
    #expect(try tree.result(of: b)?.frame.size.height == 60)
}

@Test func intrinsicQueriesIndefinitePercentagesAndBoundedImplicitPlacement() throws {
    let tree = LayoutTree()
    let root = tree.create(style: LayoutStyle(flow: .row))
    var child = LayoutStyle(width: .percent(0.5))
    let leaf = try add(tree, root, child) { offer in
        let width = offer.width.available == .minContent ? 24.0 : 96
        return LayoutMetrics(size: LayoutSize(width: width, height: 20))
    }
    #expect(try tree.measure(root).size.width == 96)
    child.width = .minContent
    try tree.setStyle(child, for: leaf)
    #expect(try tree.measure(root).size.width == 24)
    child.width = .maxContent
    try tree.setStyle(child, for: leaf)
    #expect(try tree.measure(root).size.width == 96)
    var grid = LayoutStyle()
    grid.grid = LayoutGrid(autoColumn: .fixed(2), autoRow: .fixed(3))
    try tree.setStyle(grid, for: root)
    child.width = .points(10)
    child.aspectRatio = 2
    child.gridColumn = LayoutPlacement(start: Int.max, span: Int.max)
    child.gridRow = LayoutPlacement(start: Int.max, span: Int.min)
    try tree.setStyle(child, for: leaf)
    try tree.layout(root)
    #expect(try tree.result(of: leaf)?.frame.size.height == 5)
    #expect(try tree.result(of: leaf)?.frame.x == 2046)
    #expect(try tree.result(of: leaf)?.frame.y == 3069)
}
