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

    mutating func push(
        _ explicit: [LayoutTrack], implicit: LayoutTrack, count: Int, axis: LayoutAxis, gap: Double,
        distribution: LayoutDistribution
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

// Valid only while the grid and its descendants are clean. Intrinsic
// column offers replace both axes, so viewport changes cannot affect them.
struct GridCell: Sendable {
    let column: UInt16
    let row: UInt16
    let contribution: Double
}

struct GridMark {
    let columns: Tracks.Mark
    let rows: Tracks.Mark
    let baselines: Int
    var cells: [GridCell]?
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

    mutating func prepareGrid(_ grid: LayoutGrid, prior: [GridCell]?) {
        var cells = (columns: grid.columns.count, rows: grid.rows.count)
        if let prior {
            for i in items.indices {
                let cell = prior[i]
                items[i].column = Int(cell.column)
                items[i].row = Int(cell.row)
                cells.columns = max(
                    cells.columns, Int(cell.column) + items[i].style.gridColumn.span)
                cells.rows = max(cells.rows, Int(cell.row) + items[i].style.gridRow.span)
            }
        } else {
            cells = placeCells(grid)
        }
        let columnMark = columns.push(
            grid.columns, implicit: grid.autoColumn, count: cells.columns,
            axis: inner.width, gap: style.horizontalGap, distribution: style.justifyContent)
        let rowMark = rows.push(
            grid.rows, implicit: grid.autoRow, count: cells.rows,
            axis: inner.height, gap: style.verticalGap, distribution: style.alignContent)
        grids.append(
            GridMark(
                columns: columnMark, rows: rowMark, baselines: rowBaselines.push(), cells: prior))
        for i in items.indices {
            let item = items[i]
            let align = item.style.alignSelf ?? style.alignItems
            if rowBaselines.count == 0 && (align == .firstBaseline || align == .lastBaseline) {
                rowBaselines.reserveCapacity(cells.rows)
                for _ in 0..<cells.rows { rowBaselines.append(Baselines()) }
            }
            if prior != nil {
                items[i].needsSize = false
                continue
            }
            if !columns.needsContribution(item.column, item.style.gridColumn.span) {
                items[i].deferred = true
                items[i].needsSize = false
                continue
            }
            let rule =
                item.column < grid.columns.count ? grid.columns[item.column] : grid.autoColumn
            var offer = inner
            offer.width = LayoutAxis(available: rule == .minContent ? .minContent : .maxContent)
            offer.height = LayoutAxis()
            items[i].request(item.style.resolve(offer))
        }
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

    mutating func sizeColumns() {
        let prior = grids[grids.count - 1].cells
        let order = contributionOrder { $0.style.gridColumn.span }
        var intrinsic = false
        for index in items.indices {
            let i = order?[index] ?? index
            let item = items[i]
            if item.deferred { continue }
            intrinsic = true
            columns.contribute(
                prior?[i].contribution ?? item.outerWidth, start: item.column,
                span: item.style.gridColumn.span)
        }
        if intrinsic, prior == nil, frame.intent == .assignment, inner.width.definite != nil {
            grids[grids.count - 1].cells = items.indices.map { i in
                GridCell(
                    column: UInt16(items[i].column), row: UInt16(items[i].row),
                    contribution: items[i].deferred ? 0 : items[i].outerWidth)
            }
        }
        columns.finish(axis: inner.width, distribution: style.justifyContent)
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
            if item.deferred || prior != nil { items[i].needsSize = true }
            if deferRow { items[i].needsSize = false }
            items[i].deferred = deferRow
        }
    }

    mutating func sizeRows() {
        let order = contributionOrder { $0.style.gridRow.span }
        for index in items.indices {
            let i = order?[index] ?? index
            let item = items[i]
            if item.deferred { continue }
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
