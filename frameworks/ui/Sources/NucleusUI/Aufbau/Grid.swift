// The cross-file scratch owner needs module-visible element metadata.
struct GridTrack {
    var size = 0.0
    var maximum = Double.greatestFiniteMagnitude
    var fraction = 0.0
    var stretch = false
    var offset = 0.0

    init(_ rule: LayoutTrack, definite: Double?) {
        switch rule {
        case .fixed(let value):
            size = extent(value)
            maximum = size
        case .percent(let fraction):
            if let definite {
                size = coordinate(definite * extent(fraction))
                maximum = size
            }
        case .fraction(let weight):
            fraction = extent(weight)
            if definite != nil { maximum = 0 }
        case .bounded(let minimum, let limit):
            size = extent(minimum)
            maximum = max(size, extent(limit))
        case .auto: stretch = true
        case .minContent, .maxContent: break
        }
    }
}

struct Tracks: ~Copyable {
    struct Mark {
        let base: Int
        let size: Double
        let gap: Double
        let uniform: Double?
    }
    private var uniform: Double?
    private var tracks = ScratchRange<GridTrack>()
    var bytes: Int { tracks.bytes }
    var size = 0.0
    var gap = 0.0

    // Before distribution, definite fractional tracks have zero size.
    // Only percentages can read the actual viewport at this stage.
    func bases() -> [Double]? {
        guard uniform == nil else { return nil }
        return tracks.indices.map { tracks[$0].size }
    }

    mutating func push(
        _ explicit: [LayoutTrack], implicit: LayoutTrack, count: Int, axis: LayoutAxis, gap: Double,
        distribution: LayoutDistribution, bases: [Double]? = nil
    ) -> Mark {
        let mark = Mark(base: tracks.push(), size: size, gap: self.gap, uniform: uniform)
        uniform = nil
        self.gap = gap
        // Integer products through 2^53 match the ordered additions
        // exactly. Other spans retain their original rounding order.
        if explicit.isEmpty, case .fixed(let unit) = implicit, gap == 0, distribution == .start,
            unit >= 0, unit.rounded() == unit, unit * Double(count) <= 0x1p53
        {
            uniform = unit
            size = axis.constrain(unit * Double(count))
            return mark
        }
        tracks.reserveCapacity(count)
        for i in 0..<count {
            tracks.append(
                GridTrack(i < explicit.count ? explicit[i] : implicit, definite: axis.definite))
            if let bases { tracks[i].size = bases[i] }
        }
        size = 0
        return mark
    }

    mutating func pop(_ mark: Mark) {
        tracks.pop(mark.base)
        size = mark.size
        gap = mark.gap
        uniform = mark.uniform
    }

    func origin(_ index: Int) -> Double {
        if let uniform { return uniform * Double(index) }
        return tracks[index].offset
    }

    // Fixed tracks, resolved percentages and fractions under a definite
    // offer have no capacity for intrinsic contributions.
    func needsContribution(_ start: Int, _ span: Int) -> Bool {
        uniform == nil && (start..<(start + span)).contains { tracks[$0].size < tracks[$0].maximum }
    }

    func length(_ start: Int, _ span: Int) -> Double {
        if let uniform { return uniform * Double(span) }
        let gaps = coordinate(Double(span - 1) * gap)
        return (start..<(start + span)).reduce(gaps) { sum($0, tracks[$1].size) }
    }

    // Distribute an unsatisfied spanning contribution only over tracks
    // that can still grow. A bounded track can freeze before its peers.
    mutating func contribute(_ value: Double, start: Int, span: Int) {
        if uniform != nil { return }
        let range = start..<(start + span)
        var remaining = value - length(start, span)
        while remaining > 0 {
            let count = range.count { tracks[$0].size < tracks[$0].maximum }
            if count == 0 { break }
            let amount = remaining / Double(count)
            var capped = false
            for index in range where tracks[index].size < tracks[index].maximum {
                let added = min(amount, tracks[index].maximum - tracks[index].size)
                tracks[index].size = sum(tracks[index].size, added)
                remaining -= added
                capped = capped || added < amount
            }
            if !capped { break }
        }
    }

    mutating func finish(axis: LayoutAxis, distribution: LayoutDistribution) {
        if uniform != nil { return }
        if tracks.count == 0 {
            size = axis.constrain(0)
            return
        }
        // Under indefinite space, choose the smallest common fraction
        // satisfying every intrinsic contribution.
        if axis.definite == nil {
            var unit = 0.0
            for index in tracks.indices where tracks[index].fraction > 0 {
                let track = tracks[index]
                unit = max(unit, coordinate(track.size / track.fraction))
            }
            for i in tracks.indices where tracks[i].fraction > 0 {
                tracks[i].size = coordinate(unit * tracks[i].fraction)
            }
        }
        let used = length(0, tracks.count)
        size = axis.constrain(used)
        let free = max(0, size - used)
        let weights = tracks.indices.reduce(0.0) { sum($0, tracks[$1].fraction) }
        if weights > 0 {
            for i in tracks.indices where tracks[i].fraction > 0 {
                tracks[i].size = sum(tracks[i].size, free * (tracks[i].fraction / max(1, weights)))
            }
        } else if distribution == .stretch {
            let share = free / Double(max(1, tracks.indices.count { tracks[$0].stretch }))
            for i in tracks.indices where tracks[i].stretch {
                tracks[i].size = sum(tracks[i].size, share)
            }
        }
        let extra = size - length(0, tracks.count)
        let (start, spacing) = distribution.distribute(extra, tracks.count)
        gap = sum(gap, spacing)
        var cursor = start
        for i in tracks.indices {
            tracks[i].offset = cursor
            cursor = coordinate(cursor + tracks[i].size + gap)
        }
    }
}

// Only mixed placement needs occupancy. Grow by rows as areas are
// reserved, keeping a fixed pitch as implicit columns are discovered.
private struct Cells: ~Copyable {
    var occupied = UniqueArray<UInt64>()
    var row = 0
    var column = 0
    var columns: Int
    var rows: Int
    let limit = LayoutGrid.limit

    private var pitch: Int { (limit + 63) / 64 }

    // On a collision the entire run of occupied columns can be skipped.
    // Every intervening start would still overlap the first bit or land
    // inside that run. A run crossing a word boundary resumes there.
    private func nextColumn(_ x: Range<Int>, _ y: Range<Int>) -> Int? {
        let first = x.lowerBound / 64
        let last = (x.upperBound - 1) / 64
        for r in y {
            let start = r * pitch
            if start >= occupied.count { break }
            for word in first...last {
                var bits = occupied[start + word]
                if word == first { bits &= UInt64.max << (x.lowerBound % 64) }
                if bits == 0 { continue }
                let bit = bits.trailingZeroBitCount
                let column = word * 64 + bit
                if column < x.upperBound {
                    return column + (~(bits >> bit)).trailingZeroBitCount
                }
            }
        }
        return nil
    }

    private mutating func mark(_ x: Range<Int>, _ y: Range<Int>) {
        let extra = y.upperBound * pitch - occupied.count
        if extra > 0 {
            occupied.append(addingCount: extra) { $0.append(repeating: 0, count: extra) }
        }
        let first = x.lowerBound / 64
        let last = (x.upperBound - 1) / 64
        for word in first...last {
            var mask = UInt64.max
            if word == first { mask &= UInt64.max << (x.lowerBound % 64) }
            if word == last { mask &= UInt64.max >> (63 - (x.upperBound - 1) % 64) }
            for r in y { occupied[r * pitch + word] |= mask }
        }
    }

    mutating func reserve(_ item: inout Item, trackOccupancy: Bool) {
        let x = item.style.gridColumn
        let y = item.style.gridRow
        let lastRow = limit - y.span
        let lastColumn = (y.start == nil ? columns : limit) - x.span
        var r = y.start ?? min(row, lastRow)
        var c = x.start ?? (y.start == nil ? column : 0)
        if let fixed = x.start, y.start == nil, fixed < column { r = min(r + 1, lastRow) }
        if x.start == nil || y.start == nil {
            while true {
                if c > lastColumn {
                    if r >= lastRow || y.start != nil { c = lastColumn; break }
                    r += 1
                    c = 0
                }
                if !trackOccupancy { break }
                guard let next = nextColumn(c..<(c + x.span), r..<(r + y.span)) else { break }
                if x.start != nil {
                    if r == lastRow { break }
                    r += 1
                } else {
                    c = next
                }
            }
        }
        item.column = c
        item.row = r
        if trackOccupancy { mark(c..<(c + x.span), r..<(r + y.span)) }
        columns = max(columns, c + x.span)
        rows = max(rows, r + y.span)
        if y.start == nil {
            row = r
            column = c + x.span
        }
    }
}

struct GridInputs {
    let program: GridProgram
    let sameRowOffers: Bool
    var cells: [GridCell] { program.cells }
    let dirty: Bool
    let sameOrder: Bool
    let firstAffected: Int?
}

// Keep the ordering proof and operands separate from width-dependent
// contributions. A resize shares the immutable columns across passes.
final class GridProgram: Sendable {
    let cells: [GridCell]
    let topology: GridTopology
    let bases: [Double]?

    init(cells: [GridCell], topology: GridTopology, bases: [Double]?) {
        self.cells = cells
        self.topology = topology
        self.bases = bases
    }

    @MainActor
    func accepts(_ node: View, dirty: Bool, first: Int?) -> Bool {
        if !dirty { return true }
        guard var index = first else { return false }
        while index >= 0 {
            let (changed, next) = node.layoutChild(at: index).withLayoutState {
                ($0.changes.contains(.style), $0.nextAffected)
            }
            if changed { return false }
            index = next
        }
        return true
    }
}

private extension LayoutTrack {
    var readsViewport: Bool {
        if case .percent = self { return true }
        return false
    }
}

struct GridTopology: Sendable {
    let rules: [LayoutRules]
    let columns: [Int]?
    let rows: [Int]?
}

// Both intrinsic offers replace the viewport axes. The row probe also
// reads the resolved column area. Keep its baseline before row stretch.
struct GridCell: Sendable {
    let column: UInt16
    let row: UInt16
    var fixedLeaf = false
    let contribution: Double?
    var rowWidth: Double?
    var rowMetrics = LayoutMetrics()
}

struct GridMark {
    let columns: Tracks.Mark
    let rows: Tracks.Mark
    let baselines: Int
    let prior: [GridCell]?
    var cells: [GridCell]?
    var topology: GridTopology?
    var bases: [Double]?
    var unchanged: GridProgram?
}

extension SizingScratch {
    mutating func popGrid() {
        let mark = grids.removeLast()
        columns.pop(mark.columns)
        rows.pop(mark.rows)
        rowBaselines.pop(mark.baselines)
    }

    private mutating func placeCells(_ grid: LayoutGrid) -> (columns: Int, rows: Int) {
        var cells = Cells(columns: grid.columns.count, rows: grid.rows.count)
        swap(&cells.occupied, &occupancy)
        // With automatic placement and one-row spans, every occupied
        // cell is behind the cursor. Column spans still wrap normally.
        var trackOccupancy = false
        var allExplicit = true
        for i in items.indices {
            let x = items[i].style.gridColumn
            let y = items[i].style.gridRow
            if x.start == nil || y.start == nil { allExplicit = false }
            if x.start != nil || y.start != nil || y.span > 1 { trackOccupancy = true }
            cells.columns = max(cells.columns, (x.start ?? 0) + x.span)
        }
        // Reserve fully explicit areas before items locked to a row, then
        // place remaining items in source order using the sparse cursor.
        // Explicit areas may overlap. With no automatic items there is
        // no subsequent occupancy query, even for a full-grid span.
        let passes = allExplicit ? 0...0 : (trackOccupancy ? 0 : 2)...2
        for pass in passes {
            for i in items.indices {
                let child = items[i].style
                let priority =
                    child.gridRow.start == nil ? 2 : child.gridColumn.start == nil ? 1 : 0
                if pass == priority {
                    cells.reserve(&items[i], trackOccupancy: trackOccupancy && !allExplicit)
                }
            }
        }
        #if LAYOUT_DIAGNOSTICS
        var occupied = 0
        for word in cells.occupied { occupied += word.nonzeroBitCount }
        LayoutDiagnostics.record { $0.occupiedCells += occupied }
        #endif
        cells.occupied.removeAll()
        swap(&cells.occupied, &occupancy)
        return (cells.columns, cells.rows)
    }

    @MainActor
    mutating func prepareGrid(
        _ grid: LayoutGrid, node: View, prior: GridInputs?, topology: GridTopology?
    ) {
        var cells = (columns: grid.columns.count, rows: grid.rows.count)
        var placed = prior?.sameOrder == true && prior?.cells.count == items.count
        // Only contributors can invalidate intrinsic column bases.
        var bases = topology == nil ? nil : prior?.program.bases
        if let prior, placed, let first = prior.firstAffected,
            node.layoutChildCount == items.count
        {
            // Dense, unchanged membership gives the dirty list and the
            // contribution table the same index space. A changed span
            // can still invalidate placement for every following cell.
            for i in items.indices { items[i].priorCell = Int32(i) }
            var index = first
            while index >= 0 {
                let (next, changes) = node.layoutChild(at: index).withLayoutState {
                    ($0.nextAffected, $0.changes)
                }
                if changes.contains(.style) { placed = false }
                if prior.cells[index].contribution != nil { bases = nil }
                items[index].priorCell = -1
                index = next
            }
        } else if let prior, prior.dirty {
            bases = nil
            for i in items.indices {
                let child = node.layoutChild(at: items[i].plan.index)
                let (ordinal, changes) = child.withLayoutState { ($0.ordinal, $0.changes) }
                if ordinal != i || changes.contains(.style) { placed = false }
                if changes.isEmpty && ordinal >= 0 && ordinal < prior.cells.count {
                    items[i].priorCell = ordinal
                }
            }
        }
        if let prior, placed {
            for i in items.indices {
                let cell = prior.cells[i]
                if !prior.dirty { items[i].priorCell = Int32(i) }
                items[i].column = Int(cell.column)
                items[i].row = Int(cell.row)
                cells.columns = max(
                    cells.columns, Int(cell.column) + items[i].style.gridColumn.span)
                cells.rows = max(cells.rows, Int(cell.row) + items[i].style.gridRow.span)
            }
        } else {
            cells = placeCells(grid)
        }
        let unchanged =
            bases != nil && prior?.sameRowOffers == true ? prior?.program : nil
        let columnMark = columns.push(
            grid.columns, implicit: grid.autoColumn, count: cells.columns,
            axis: inner.width, gap: style.horizontalGap, distribution: style.justifyContent,
            bases: bases)
        let rowMark = rows.push(
            grid.rows, implicit: grid.autoRow, count: cells.rows,
            axis: inner.height, gap: style.verticalGap, distribution: style.alignContent)
        grids.append(
            GridMark(
                columns: columnMark, rows: rowMark, baselines: rowBaselines.push(),
                prior: prior?.cells, topology: topology, bases: bases, unchanged: unchanged))
        for i in items.indices {
            let item = items[i]
            let align = item.style.alignSelf ?? style.alignItems
            if rowBaselines.count == 0 && (align == .firstBaseline || align == .lastBaseline) {
                rowBaselines.reserveCapacity(cells.rows)
                for _ in 0..<cells.rows { rowBaselines.append(Baselines()) }
            }
            if bases != nil {
                items[i].needsSize = false
                continue
            }
            if !columns.needsContribution(item.column, item.style.gridColumn.span) {
                items[i].deferred = true
                items[i].needsSize = false
                continue
            }
            if let cell = priorCell(item), cell.column == item.column, cell.contribution != nil {
                items[i].needsSize = false
                continue
            }
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.record { $0.columnProbes += 1 }
            #endif
            let rule =
                item.column < grid.columns.count ? grid.columns[item.column] : grid.autoColumn
            var offer = inner
            offer.width = LayoutAxis(available: rule == .minContent ? .minContent : .maxContent)
            offer.height = LayoutAxis()
            items[i].request(item.style.resolve(offer))
        }
    }

    private func priorCell(_ item: borrowing Item) -> GridCell? {
        guard item.priorCell >= 0 else { return nil }
        return grids[grids.count - 1].prior?[Int(item.priorCell)]
    }

    private func columnContribution(_ item: borrowing Item) -> Double {
        if let cell = priorCell(item), cell.column == item.column,
            let width = cell.contribution
        {
            return width
        }
        return item.outerWidth
    }

    // Equal spans contribute in source order. Allocate a permutation only
    // when a shorter span actually follows a longer one.
    private func contributionOrder(_ span: (Item) -> Int) -> [Int]? {
        var previous = 0
        for i in items.indices {
            let current = span(items[i])
            if current < previous {
                return items.indices.sorted { span(items[$0]) < span(items[$1]) }
            }
            previous = current
        }
        return nil
    }

    @MainActor
    mutating func sizeColumns() {
        let current = grids.count - 1
        if grids[current].bases != nil {
            // A bounded track may have filled to its maximum. Restore
            // the original contributions too, for the next dirty pass.
            let cells = grids[current].prior
            if grids[current].unchanged == nil { grids[current].cells = cells }
        } else {
            contributeColumns()
        }
        columns.finish(axis: inner.width, distribution: style.justifyContent)
        requestRows()
    }

    private mutating func contributeColumns() {
        let current = grids.count - 1
        let topology = grids[current].topology
        let order =
            topology == nil ? contributionOrder { $0.style.gridColumn.span } : topology?.columns
        var intrinsic = false
        for index in items.indices {
            let i = order?[index] ?? index
            let item = items[i]
            if item.deferred { continue }
            intrinsic = true
            columns.contribute(
                columnContribution(item), start: item.column,
                span: item.style.gridColumn.span)
        }
        if intrinsic || items.count > 1, frame.intent == .assignment, inner.width.definite != nil,
            items.indices.allSatisfy({ items[$0].plan.index == $0 })
        {
            if topology == nil {
                let input = GridTopology(
                    rules: items.indices.map { items[$0].style }, columns: order,
                    rows: contributionOrder { $0.style.gridRow.span })
                grids[current].topology = input
            }
            if let grid = style.grid,
                !grid.autoColumn.readsViewport, !grid.columns.contains(where: \.readsViewport)
            {
                grids[current].bases = columns.bases()
            }
            grids[grids.count - 1].cells = items.indices.map { i in
                GridCell(
                    column: UInt16(items[i].column), row: UInt16(items[i].row),
                    contribution: items[i].deferred ? nil : columnContribution(items[i]))
            }
        }
    }

    @MainActor
    private mutating func requestRows() {
        for i in items.indices {
            let item = items[i]
            let area = columns.length(item.column, item.style.gridColumn.span)
            let available = max(0, area - item.style.margin.horizontal)
            let stretch =
                (item.style.justifySelf ?? style.justifyItems) == .stretch
                && item.style.width == .auto
            var offer = inner
            offer.width = LayoutAxis(
                available: item.style.width == .auto ? .limited(available) : .unbounded,
                definite: stretch ? available : nil, percentageBase: area)
            let grid = style.grid!
            let rule = item.row < grid.rows.count ? grid.rows[item.row] : grid.autoRow
            offer.height = LayoutAxis(available: rule == .minContent ? .minContent : .maxContent)
            // Only a stretched item is guaranteed a final row assignment
            // and cannot contribute to a baseline group.
            let deferRow =
                (item.style.alignSelf ?? style.alignItems) == .stretch
                && item.style.height == .auto
                && !rows.needsContribution(item.row, item.style.gridRow.span)
            items[i].request(item.style.resolve(offer))
            if deferRow {
                items[i].needsSize = false
            } else {
                let prior = priorCell(item)
                let fixed: Bool
                if let prior {
                    fixed = prior.fixedLeaf
                } else if grids[grids.count - 1].cells != nil, !item.style.dependsOnHeight,
                    item.style.height != .auto, !item.style.isGrid,
                    item.style.insets == LayoutInsets()
                {
                    let child = frame.node.layoutChild(at: item.plan.index)
                    fixed = child.layoutChildCount == 0 && !(child is any LayoutBaselineProviding)
                } else {
                    fixed = false
                }
                grids[grids.count - 1].cells?[i].rowWidth = area
                grids[grids.count - 1].cells?[i].fixedLeaf = fixed
                if let cell = prior, cell.row == item.row, cell.rowWidth == area {
                    items[i].metrics = cell.rowMetrics
                    items[i].needsSize = false
                } else if fixed, prior != nil,
                    let width = items[i].plan.key.width.definite,
                    let height = items[i].plan.key.height.definite
                {
                    // Neither content nor baselines contribute to this
                    // final assignment. Install it during placement.
                    items[i].metrics = LayoutMetrics(size: LayoutSize(width: width, height: height))
                    items[i].plan.measurement = .fixedLeaf
                    items[i].needsSize = false
                } else {
                    items[i].needsSize = true
                    #if LAYOUT_DIAGNOSTICS
                    LayoutDiagnostics.record { $0.rowProbes += 1 }
                    #endif
                }
            }
            items[i].deferred = deferRow
        }
    }

    mutating func sizeRows() {
        let topology = grids[grids.count - 1].topology
        let order = topology == nil ? contributionOrder { $0.style.gridRow.span } : topology?.rows
        for index in items.indices {
            let i = order?[index] ?? index
            let item = items[i]
            if item.deferred { continue }
            grids[grids.count - 1].cells?[i].rowMetrics = item.metrics
            let span = item.style.gridRow.span
            var height = item.outerHeight
            if span == 1, rowBaselines.count > 0 {
                rowBaselines[item.row].include(
                    item, alignment: item.style.alignSelf ?? style.alignItems)
                height = max(height, rowBaselines[item.row].height)
            }
            rows.contribute(height, start: item.row, span: span)
        }
        rows.finish(axis: inner.height, distribution: style.alignContent)
        for i in items.indices {
            let item = items[i]
            let area = rows.length(item.row, item.style.gridRow.span)
            let stretch =
                (item.style.alignSelf ?? style.alignItems) == .stretch && item.style.height == .auto
            // Resolve percentage limits only after intrinsic contributions
            // have fixed the row area, including for non-stretched items.
            if !stretch && !item.style.dependsOnHeight { continue }
            var offer = item.plan.key
            offer.height = LayoutAxis(
                definite: stretch ? area - item.style.margin.vertical : nil, percentageBase: area)
            items[i].request(item.style.resolve(offer))
            if item.deferred { items[i].needsSize = true }
        }
    }

    mutating func placeGrid(assigning: Bool) -> LayoutSize {
        for i in items.indices {
            let item = items[i]
            if !assigning && !item.metrics.hasBaseline { continue }
            let h = rows.length(item.row, item.style.gridRow.span)
            let align = item.style.alignSelf ?? style.alignItems
            if assigning {
                let w = columns.length(item.column, item.style.gridColumn.span)
                let justify = item.style.justifySelf ?? style.justifyItems
                let inline = columns.origin(item.column) + justify.offset(w - item.outerWidth)
                let x =
                    inner.direction == .leftToRight
                    ? inline : columns.size - inline - item.outerWidth
                items[i].plan.x = coordinate(x + item.style.margin.left)
            }
            let group = rowBaselines.count == 0 ? Baselines() : rowBaselines[item.row]
            let dy = group.offset(item, alignment: align, height: h)
            items[i].plan.y = coordinate(rows.origin(item.row) + dy)
        }
        return LayoutSize(width: columns.size, height: rows.size)
    }
}
