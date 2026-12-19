struct GridTrack {
    var size = 0.0
    var maximum = Double.greatestFiniteMagnitude
    var fraction = 0.0
    var stretch = false
    var offset = 0.0

    init(_ rule: LayoutTrack, definite: Double) {
        switch rule {
        case .fixed(let value):
            size = extent(value)
            maximum = size
        case .percent(let fraction):
            if definite.present {
                size = coordinate(definite * extent(fraction))
                maximum = size
            }
        case .fraction(let weight):
            fraction = extent(weight)
            if definite.present { maximum = 0 }
        case .bounded(let minimum, let limit):
            size = extent(minimum)
            maximum = max(size, extent(limit))
        case .auto: stretch = true
        case .minContent, .maxContent: break
        }
    }
}

/// The columns or rows of one grid, sized from their rules and contents.
struct GridTracks: ~Copyable {
    private var tracks = UniqueArray<GridTrack>()
    private(set) var size = 0.0
    private var gap = 0.0
    /// Implicit tracks of one fixed length need no storage. This is their
    /// length, with their number and the first one's offset.
    private var uniform = Double.absent
    private var count = 0
    private var start = 0.0

    var bytes: Int { tracks.capacity * MemoryLayout<GridTrack>.stride }

    mutating func start(
        _ explicit: [LayoutTrack], implicit: LayoutTrack, count: Int, definite: Double, gap: Double
    ) {
        self.gap = gap
        self.count = count
        if explicit.isEmpty, case .fixed(let length) = implicit {
            if tracks.capacity > 0 { tracks = UniqueArray() }
            uniform = extent(length)
            return
        }
        uniform = .absent
        tracks.removeAll()
        tracks.reserveCapacity(count)
        for i in 0..<count {
            tracks.append(
                GridTrack(i < explicit.count ? explicit[i] : implicit, definite: definite))
        }
    }

    func origin(_ index: Int) -> Double {
        uniform.present
            ? coordinate(start + Double(index) * (uniform + gap)) : tracks[index].offset
    }

    /// Fixed tracks, resolved percentages and fractions under a definite
    /// offer have no capacity for intrinsic contributions.
    func needsContribution(_ start: Int, _ span: Int) -> Bool {
        if uniform.present { return false }
        for i in start..<(start + span) where tracks[i].size < tracks[i].maximum { return true }
        return false
    }

    func length(_ start: Int, _ span: Int) -> Double {
        if uniform.present { return coordinate(Double(span) * uniform + Double(span - 1) * gap) }
        var total = coordinate(Double(span - 1) * gap)
        for i in start..<(start + span) { total = sum(total, tracks[i].size) }
        return total
    }

    /// Distribute an unsatisfied spanning contribution only over tracks
    /// that can still grow. A bounded track can freeze before its peers.
    mutating func contribute(_ value: Double, _ start: Int, _ span: Int) {
        if uniform.present { return }
        let range = start..<(start + span)
        var remaining = value - length(start, span)
        while remaining > 0 {
            var count = 0
            for i in range where tracks[i].size < tracks[i].maximum { count += 1 }
            if count == 0 { break }
            let amount = remaining / Double(count)
            var capped = false
            for i in range where tracks[i].size < tracks[i].maximum {
                let added = min(amount, tracks[i].maximum - tracks[i].size)
                tracks[i].size = sum(tracks[i].size, added)
                remaining -= added
                capped = capped || added < amount
            }
            if !capped { break }
        }
    }

    mutating func finish(_ axis: OfferAxis, _ distribution: LayoutDistribution) {
        if count == 0 {
            size = axis.constrain(0)
            return
        }
        if uniform.present {
            let used = length(0, count)
            size = axis.constrain(used)
            let spacing: Double
            (start, spacing) = distribution.place(size - used, count)
            gap = sum(gap, spacing)
            return
        }
        // Under indefinite space, choose the smallest common fraction
        // satisfying every intrinsic contribution.
        if axis.fixed < 0 {
            var unit = 0.0
            for i in 0..<count where tracks[i].fraction > 0 {
                unit = max(unit, coordinate(tracks[i].size / tracks[i].fraction))
            }
            for i in 0..<count where tracks[i].fraction > 0 {
                tracks[i].size = coordinate(unit * tracks[i].fraction)
            }
        }
        let used = length(0, count)
        size = axis.constrain(used)
        let free = max(0, size - used)
        var weights = 0.0
        var stretching = 0
        for i in 0..<count {
            weights = sum(weights, tracks[i].fraction)
            if tracks[i].stretch { stretching += 1 }
        }
        if weights > 0 {
            for i in 0..<count where tracks[i].fraction > 0 {
                tracks[i].size = sum(tracks[i].size, free * (tracks[i].fraction / max(1, weights)))
            }
        } else if distribution == .stretch {
            let share = free / Double(max(1, stretching))
            for i in 0..<count where tracks[i].stretch {
                tracks[i].size = sum(tracks[i].size, share)
            }
        }
        let (start, spacing) = distribution.place(size - length(0, count), count)
        gap = sum(gap, spacing)
        var cursor = start
        for i in 0..<count {
            tracks[i].offset = cursor
            cursor = coordinate(cursor + tracks[i].size + gap)
        }
    }
}

/// A child's place in its grid and its contributions to the tracks. Like a
/// flex item it outlives the evaluation.
struct GridCell {
    let node: Int32
    /// The child or something below it changed since these were read.
    var stale = true
    /// The child may need placing for its current offer.
    var unplaced = true
    var isLeaf = false
    var isStatic = false
    var hasOffsets = false
    var propagates = true
    var fillsWidth = false
    var fillsHeight = false
    /// Whether the height of the cell's area can change the offer.
    var readsHeight = false
    /// The row needs nothing from this cell, so only its final offer counts.
    var deferred = false
    var visibility = LayoutVisibility.visible
    var align = LayoutAlignment.start
    var justify = LayoutAlignment.start
    var columns = LayoutPlacement()
    var rows = LayoutPlacement()
    var column = 0
    var row = 0
    var margin = Extent()
    var marginStart = Extent()
    /// The width wanted from the columns and the question it answers.
    var contribution = Double.absent
    var contributionSpace = 0.0
    /// The answer at the column area's width, before rows are sized.
    var rowOffer = Offer()
    var rowAnswer = Metrics()
    var hasRowAnswer = false
    /// The offer that placement commits.
    var offer = Offer()
    var answer = Metrics()
    var hasAnswer = false

    init(node: Int32) { self.node = node }
}

/// What a grid container remembers about its children.
struct GridState: ~Copyable {
    private(set) var definition: LayoutGrid
    var cells = UniqueArray<GridCell>()
    var asides = UniqueArray<Aside>()
    var columns = GridTracks()
    var rows = GridTracks()
    var rowBaselines = UniqueArray<Baselines>()
    var columnCount = 0
    var rowCount = 0
    /// Whether the cells match the container's children.
    var built = false
    /// Whether every cell has its tracks.
    var assigned = false
    var overflow = LayoutInsets()

    init(_ definition: LayoutGrid) { self.definition = definition }

    var bytes: Int {
        cells.capacity * MemoryLayout<GridCell>.stride
            + asides.capacity * MemoryLayout<Aside>.stride + columns.bytes + rows.bytes
            + rowBaselines.capacity * MemoryLayout<Baselines>.stride
    }

    mutating func redefine(_ definition: LayoutGrid) {
        if self.definition == definition { return }
        self.definition = definition
        reset()
    }

    /// Forget every cell, so that all are read and placed again.
    mutating func reset() {
        cells.removeAll()
        asides.removeAll()
        built = false
        assigned = false
    }

    mutating func invalidate(_ ordinal: Int32, _ node: Int32) {
        let i = Int(ordinal)
        guard i >= 0, i < cells.count, cells[i].node == node else { return }
        cells[i].stale = true
        cells[i].unplaced = true
    }

    mutating func forget(_ ordinal: Int32, _ node: Int32) {
        let i = Int(ordinal)
        if i >= 0, i < cells.count, cells[i].node == node { cells[i] = GridCell(node: node) }
    }

    @MainActor
    mutating func build(_ children: [View], _ tree: inout LayoutTree) {
        var old = UniqueArray<GridCell>()
        swap(&old, &cells)
        asides.removeAll()
        cells.reserveCapacity(old.count)
        for native in children.indices where children[native].childSlot.participates {
            let node = Int32(children[native].layoutAttachment!.token.slot)
            tree.links[Int(node)].native = Int32(native)
            guard tree.styles[Int(node)].inFlow else {
                tree.links[Int(node)].ordinal = -1
                asides.append(Aside(node: node, before: cells.count))
                continue
            }
            let ordinal = Int(tree.links[Int(node)].ordinal)
            let reuses = ordinal >= 0 && ordinal < old.count && old[ordinal].node == node
            tree.links[Int(node)].ordinal = Int32(cells.count)
            cells.append(reuses ? old[ordinal] : GridCell(node: node))
        }
        built = true
        assigned = false
    }

    /// Reserve fully explicit areas before cells locked to a row, then
    /// place the rest in source order using the sparse cursor. Explicit
    /// areas may overlap. With no automatic cells there is no later
    /// occupancy query, even for a full-grid span.
    @MainActor
    mutating func assignTracks() {
        // With automatic placement and one-row spans, every occupied
        // cell is behind the cursor. Column spans still wrap normally.
        var tracksOccupancy = false
        var allExplicit = true
        var columns = definition.columns.count
        for i in cells.indices {
            let x = cells[i].columns
            let y = cells[i].rows
            if x.start == nil || y.start == nil { allExplicit = false }
            if x.start != nil || y.start != nil || y.span > 1 { tracksOccupancy = true }
            columns = max(columns, (x.start ?? 0) + x.span)
        }
        var occupancy = GridOccupancy(columns: columns, rows: definition.rows.count)
        for pass in allExplicit ? 0...0 : (tracksOccupancy ? 0 : 2)...2 {
            for i in cells.indices {
                let priority =
                    cells[i].rows.start == nil ? 2 : cells[i].columns.start == nil ? 1 : 0
                if pass == priority {
                    occupancy.reserve(
                        &cells[i], trackOccupancy: tracksOccupancy && !allExplicit)
                }
            }
        }
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.current.occupiedCells += occupancy.occupiedCells
        #endif
        columnCount = occupancy.columns
        rowCount = occupancy.rows
        assigned = true
    }

    /// Visit cells with shorter spans first, and equal spans in order.
    func bySpan(_ span: (borrowing GridCell) -> Int) -> [Int]? {
        var previous = 0
        for i in cells.indices {
            let current = span(cells[i])
            if current < previous {
                return (0..<cells.count).sorted {
                    let (a, b) = (span(cells[$0]), span(cells[$1]))
                    return a == b ? $0 < $1 : a < b
                }
            }
            previous = current
        }
        return nil
    }
}

// Only mixed placement needs occupancy. Grow by rows as areas are
// reserved, keeping a fixed pitch as implicit columns are discovered.
struct GridOccupancy: ~Copyable {
    private var occupied = UniqueArray<UInt64>()
    private var row = 0
    private var column = 0
    var columns: Int
    var rows: Int
    private let limit = LayoutGrid.limit

    init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }
    #if LAYOUT_DIAGNOSTICS
    var occupiedCells: Int {
        var total = 0
        for i in occupied.indices { total += occupied[i].nonzeroBitCount }
        return total
    }
    #endif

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

    mutating func reserve(_ cell: inout GridCell, trackOccupancy: Bool) {
        let x = cell.columns
        let y = cell.rows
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
        cell.column = c
        cell.row = r
        if trackOccupancy { mark(c..<(c + x.span), r..<(r + y.span)) }
        columns = max(columns, c + x.span)
        rows = max(rows, r + y.span)
        if y.start == nil {
            row = r
            column = c + x.span
        }
    }
}

extension LayoutTree {
    mutating func grid(_ node: Int32, _ offer: Offer, _ pass: LayoutPass) -> Metrics {
        let arrangement = styles[Int(node)].arrangement
        let edges = edges(node)
        let inner = offer.inset(edges.total)
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.current.grids += 1
        #endif

        // As for a line, a nested query of this grid uses its own state.
        let slot = links[Int(node)].container
        var grid = GridState(grids[slot].definition)
        swap(&grid, &grids[slot])
        defer { swap(&grid, &grids[slot]) }
        if !grid.built {
            let view = views[Int(node)].view
            grid.build(view.childViews, &self)
        }
        for i in grid.cells.indices where grid.cells[i].stale {
            if read(&grid.cells[i], arrangement) { grid.assigned = false }
        }
        if !grid.assigned { grid.assignTracks() }

        sizeColumns(&grid, inner, arrangement, pass)
        sizeRows(&grid, inner, arrangement, pass)
        if deep.isPending {
            grid.reset()
            return Metrics()
        }

        let content = Extent(width: grid.columns.size, height: grid.rows.size)
        var first = Double.absent
        var last = Double.absent
        for i in grid.cells.indices where grid.cells[i].answer.hasBaseline {
            let y = top(grid.cells[i], grid)
            let answer = grid.cells[i].answer
            if !first.present, answer.first.present { first = coordinate(y + answer.first) }
            if answer.last.present { last = coordinate(y + answer.last) }
        }
        let metrics = outer(Metrics(content, first: first, last: last), edges, offer)
        if pass.places {
            place(node, &grid, content, metrics.size, edges.start, pass)
            if deep.isPending { grid.reset() }
        }
        return metrics
    }

    /// Read one child's style. Returns whether its area may have changed.
    private func read(_ cell: inout GridCell, _ arrangement: Arrangement) -> Bool {
        let i = Int(cell.node)
        let extra = styles[i].rare
        cell.stale = false
        cell.contribution = .absent
        cell.hasRowAnswer = false
        cell.hasAnswer = false
        cell.isLeaf = links[i].kind == .leaf
        cell.isStatic = styles[i].position == .static
        cell.propagates = styles[i].propagatesOverflow
        cell.visibility = styles[i].visibility
        cell.align = styles[i].alignSelf ?? arrangement.alignItems
        cell.justify = styles[i].justifySelf ?? arrangement.justifyItems
        cell.fillsWidth = cell.justify == .stretch && styles[i].width.isAuto
        cell.fillsHeight = cell.align == .stretch && styles[i].height.isAuto
        cell.readsHeight = styles[i].height.isPercent
        var columns = LayoutPlacement()
        var rows = LayoutPlacement()
        if extra >= 0 {
            columns = rare[extra].gridColumn
            rows = rare[extra].gridRow
            cell.margin = rare[extra].margin.total
            cell.marginStart = rare[extra].margin.start
            cell.hasOffsets = styles[i].position == .relative && rare[extra].hasOffsets
            if rare[extra].minHeight.isPercent || rare[extra].maxHeight.isPercent {
                cell.readsHeight = true
            }
        } else {
            cell.margin = Extent()
            cell.marginStart = Extent()
            cell.hasOffsets = false
        }
        if columns == cell.columns, rows == cell.rows { return false }
        cell.columns = columns
        cell.rows = rows
        return true
    }

    private mutating func sizeColumns(
        _ grid: inout GridState, _ inner: Offer, _ arrangement: Arrangement, _ pass: LayoutPass
    ) {
        let rule = grid.definition
        grid.columns.start(
            rule.columns, implicit: rule.autoColumn, count: grid.columnCount,
            definite: inner.width.definite, gap: arrangement.columnGap)
        var contributes = false
        for i in grid.cells.indices {
            let column = grid.cells[i].column
            guard grid.columns.needsContribution(column, grid.cells[i].columns.span) else {
                grid.cells[i].deferred = true
                continue
            }
            grid.cells[i].deferred = false
            contributes = true
            let track = column < rule.columns.count ? rule.columns[column] : rule.autoColumn
            let space = track == .minContent ? OfferAxis.minContent : OfferAxis.maxContent
            if grid.cells[i].contribution.present, grid.cells[i].contributionSpace == space {
                continue
            }
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.current.columnProbes += 1
            #endif
            let child = grid.cells[i].node
            let offer = resolve(child, Offer(width: OfferAxis(space: space)), base: .absent)
            let answer = ask(child, offer, pass, final: false)
            grid.cells[i].contribution = sum(answer.size.width, grid.cells[i].margin.width)
            grid.cells[i].contributionSpace = space
        }
        if contributes {
            let order = grid.bySpan { $0.columns.span }
            for index in grid.cells.indices {
                let i = order?[index] ?? index
                if grid.cells[i].deferred { continue }
                grid.columns.contribute(
                    grid.cells[i].contribution, grid.cells[i].column, grid.cells[i].columns.span)
            }
        }
        grid.columns.finish(inner.width, arrangement.justifyContent)
    }

    private mutating func sizeRows(
        _ grid: inout GridState, _ inner: Offer, _ arrangement: Arrangement, _ pass: LayoutPass
    ) {
        let rule = grid.definition
        grid.rows.start(
            rule.rows, implicit: rule.autoRow, count: grid.rowCount,
            definite: inner.height.definite, gap: arrangement.rowGap)
        var alignsBaselines = false
        for i in grid.cells.indices {
            let cell = grid.cells[i]
            if cell.align.isBaseline { alignsBaselines = true }
            let area = grid.columns.length(cell.column, cell.columns.span)
            let available = max(0, area - cell.margin.width)
            let track = cell.row < rule.rows.count ? rule.rows[cell.row] : rule.autoRow
            let offer = resolve(
                cell.node,
                Offer(
                    width: OfferAxis(
                        space: styles[Int(cell.node)].width.isAuto
                            ? available : OfferAxis.unbounded,
                        definite: cell.fillsWidth ? available : .absent),
                    height: OfferAxis(
                        space: track == .minContent ? OfferAxis.minContent : OfferAxis.maxContent)),
                base: Extent(width: area, height: .absent))
            // A cell that fills its area has no baseline to align, so its
            // answer matters only to a row that can grow.
            let deferred =
                cell.fillsHeight && !grid.rows.needsContribution(cell.row, cell.rows.span)
            grid.cells[i].deferred = deferred
            if cell.hasRowAnswer, offer == cell.rowOffer { continue }
            grid.cells[i].rowOffer = offer
            grid.cells[i].hasRowAnswer = false
            if deferred { continue }
            if cell.hasAnswer, cell.isLeaf, !cell.readsHeight, offer.width.fixed >= 0,
                offer.height.fixed >= 0, !styles[Int(cell.node)].height.isAuto,
                edges(cell.node) == LayoutInsets(),
                views[Int(cell.node)].view.layoutBaselineProvider == nil
            {
                // The content was read since it changed, and contributes
                // nothing more to a cell whose size is given.
                grid.cells[i].rowAnswer = Metrics(
                    Extent(width: offer.width.fixed, height: offer.height.fixed))
                grid.cells[i].hasRowAnswer = true
                continue
            }
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.current.rowProbes += 1
            #endif
            grid.cells[i].rowAnswer = ask(
                cell.node, offer, pass, final: !cell.fillsHeight && !cell.readsHeight)
            grid.cells[i].hasRowAnswer = true
        }

        grid.rowBaselines.removeAll()
        if alignsBaselines {
            grid.rowBaselines.reserveCapacity(grid.rowCount)
            for _ in 0..<grid.rowCount { grid.rowBaselines.append(Baselines()) }
        }
        let order = grid.bySpan { $0.rows.span }
        for index in grid.cells.indices {
            let i = order?[index] ?? index
            let cell = grid.cells[i]
            if cell.deferred { continue }
            var height = sum(cell.rowAnswer.size.height, cell.margin.height)
            if cell.rows.span == 1, alignsBaselines {
                grid.rowBaselines[cell.row].include(
                    cell.align, cell.rowAnswer, cell.margin, cell.marginStart)
                height = max(height, grid.rowBaselines[cell.row].height)
            }
            grid.rows.contribute(height, cell.row, cell.rows.span)
        }
        grid.rows.finish(inner.height, arrangement.alignContent)

        for i in grid.cells.indices {
            let cell = grid.cells[i]
            var offer = cell.rowOffer
            // Percentage limits read the final row, also for a cell that
            // does not fill it.
            if cell.fillsHeight || cell.readsHeight {
                let area = grid.rows.length(cell.row, cell.rows.span)
                offer.height = OfferAxis(
                    definite: cell.fillsHeight ? extent(area - cell.margin.height) : .absent)
                offer = resolve(cell.node, offer, base: Extent(width: .absent, height: area))
            }
            if cell.hasAnswer, offer == cell.offer { continue }
            if !offer.asks(cell.offer) { grid.cells[i].unplaced = true }
            grid.cells[i].offer = offer
            grid.cells[i].hasAnswer = true
            grid.cells[i].answer =
                cell.hasRowAnswer && offer == cell.rowOffer
                ? cell.rowAnswer : ask(cell.node, offer, pass, final: true)
        }
    }

    /// A cell's top edge in the content box.
    private func top(_ cell: GridCell, _ grid: borrowing GridState) -> Double {
        let height = grid.rows.length(cell.row, cell.rows.span)
        let offset =
            cell.align.isBaseline
            ? grid.rowBaselines[cell.row].offset(cell.align, cell.answer, height)
            : cell.marginStart.height
                + cell.align.offset(height - sum(cell.answer.size.height, cell.margin.height))
        return coordinate(grid.rows.origin(cell.row) + offset)
    }

    private mutating func place(
        _ node: Int32, _ grid: inout GridState, _ content: Extent, _ size: Extent,
        _ start: Extent, _ pass: LayoutPass
    ) {
        let block = containingBlock(node, size)
        var reach = Reach()
        var aside = 0
        for i in grid.cells.indices {
            while aside < grid.asides.count, grid.asides[aside].before == i {
                placeAside(grid.asides[aside].node, block, &reach, pass)
                aside += 1
            }
            let cell = grid.cells[i]
            let child = cell.node
            let width = grid.columns.length(cell.column, cell.columns.span)
            let outer = sum(cell.answer.size.width, cell.margin.width)
            let inline = grid.columns.origin(cell.column) + cell.justify.offset(width - outer)
            let x = rightToLeft ? content.width - inline - outer : inline
            var origin = Extent(
                width: coordinate(coordinate(x + cell.marginStart.width) + start.width),
                height: coordinate(top(cell, grid) + start.height))
            if cell.hasOffsets { shift(&origin, child, content) }
            let frame = Placed(
                x: origin.width, y: origin.height, width: cell.answer.size.width,
                height: cell.answer.size.height)
            let visibility = pass.visibility(cell.visibility)
            if cell.isLeaf {
                if cell.unplaced {
                    store(child, cell.offer, cell.answer, placed: true, query: false)
                }
            } else {
                if cell.isStatic { inherit(child, block, frame) }
                if prepare(child, visibility) || cell.isStatic || cell.unplaced {
                    _ = evaluate(child, cell.offer, pass.inside(visibility))
                    if deep.isPending { return }
                }
            }
            grid.cells[i].unplaced = false
            let overflow = publish(child, frame, cell.answer, visibility)
            reach.include(frame, cell.propagates ? overflow : LayoutInsets())
        }
        while aside < grid.asides.count {
            placeAside(grid.asides[aside].node, block, &reach, pass)
            aside += 1
        }
        grid.overflow = reach.overflow(size)
    }
}
