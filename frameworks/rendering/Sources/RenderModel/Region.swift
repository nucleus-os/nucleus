/// An integer rectangle used by compositor coverage and damage regions.
/// Coordinates are half-open: `[x, x + width) × [y, y + height)`.
package struct RegionRect: Equatable, Hashable, Sendable {
    package var x: Int32
    package var y: Int32
    package var width: Int32
    package var height: Int32

    package init(x: Int32, y: Int32, width: Int32, height: Int32) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    package func intersection(_ other: RegionRect) -> RegionRect? {
        Self(
            minX: max(minX, other.minX), minY: max(minY, other.minY),
            maxX: min(maxX, other.maxX), maxY: min(maxY, other.maxY))
    }

    /// The box around both.
    package func union(_ other: RegionRect) -> RegionRect {
        Self(
            minX: min(minX, other.minX), minY: min(minY, other.minY),
            maxX: max(maxX, other.maxX), maxY: max(maxY, other.maxY)) ?? self
    }

    /// Nil when empty. A side longer than a rectangle can hold is cut there.
    private init?(minX: Int64, minY: Int64, maxX: Int64, maxY: Int64) {
        guard maxX > minX, maxY > minY else { return nil }
        self.init(
            x: Int32(clamping: minX), y: Int32(clamping: minY),
            width: Int32(clamping: maxX - minX), height: Int32(clamping: maxY - minY))
    }

    fileprivate var area: Int64 { Int64(width) * Int64(height) }
    fileprivate var minX: Int64 { Int64(x) }
    fileprivate var minY: Int64 { Int64(y) }
    fileprivate var maxX: Int64 { Int64(x) + Int64(width) }
    fileprivate var maxY: Int64 { Int64(y) + Int64(height) }
    package var isEmpty: Bool { width <= 0 || height <= 0 }
}

/// Exact canonical coverage represented by disjoint, maximally coalesced integer
/// rectangles. All boolean operations normalize their result, so consumers never
/// need to replay or reinterpret a mutation history.
package struct Region: Equatable, Sendable {
    package private(set) var rectangles: [RegionRect]

    package init() {
        rectangles = []
    }

    package init(_ rect: RegionRect) {
        rectangles = rect.isEmpty ? [] : [rect]
    }

    /// The union of `rectangles`, which may overlap. It costs far less than
    /// adding them one after another.
    package init(rectangles: [RegionRect]) {
        if rectangles.count == 1 {
            self = Region(rectangles[0])
            return
        }
        self = Self.sweep(rectangles, [], maximum: nil, where: { either, _ in either }) ?? Region()
    }

    package var isEmpty: Bool { rectangles.isEmpty }
    package var rectangleCount: Int { rectangles.count }

    package var bounds: RegionRect? {
        guard let first = rectangles.first else { return nil }
        var minX = first.minX
        var minY = first.minY
        var maxX = first.maxX
        var maxY = first.maxY
        for rect in rectangles.dropFirst() {
            minX = Swift.min(minX, rect.minX)
            minY = Swift.min(minY, rect.minY)
            maxX = Swift.max(maxX, rect.maxX)
            maxY = Swift.max(maxY, rect.maxY)
        }
        return Self.rect(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }

    package func contains(x: Double, y: Double) -> Bool {
        rectangles.contains { rect in
            x >= Double(rect.minX) && x < Double(rect.maxX)
                && y >= Double(rect.minY) && y < Double(rect.maxY)
        }
    }

    package func contains(_ rect: RegionRect) -> Bool {
        guard !rect.isEmpty else { return true }
        if rectangles.count <= 1 { return rectangles.first?.intersection(rect) == rect }
        return Region(rect).subtracting(self).isEmpty
    }

    package mutating func formUnion(_ rect: RegionRect) {
        guard !rect.isEmpty else { return }
        self = union(Region(rect))
    }

    package mutating func formUnion(_ other: Region) {
        self = union(other)
    }

    package func union(_ other: Region) -> Region {
        // The usual repair clips, expands and reunites a single box. Let
        // the general sweep handle fragmentation and oversized unions.
        if rectangles.count <= 1 && other.rectangles.count <= 1 {
            guard let a = rectangles.first else { return other }
            guard let b = other.rectangles.first else { return self }
            let overlap = a.intersection(b)
            if overlap == a { return other }
            if overlap == b { return self }
            if let joined = Self.rect(
                minX: min(a.minX, b.minX), minY: min(a.minY, b.minY),
                maxX: max(a.maxX, b.maxX), maxY: max(a.maxY, b.maxY)),
                joined.area == a.area + b.area - (overlap?.area ?? 0)
            {
                return Region(joined)
            }
        }
        return Self.combine(self, other, where: { $0 || $1 })
    }

    package mutating func subtract(_ rect: RegionRect) {
        guard !rect.isEmpty else { return }
        self = subtracting(Region(rect))
    }

    package func subtracting(_ other: Region) -> Region {
        if isEmpty || (other.isEmpty && rectangles.count == 1) { return self }
        if rectangles.count == 1, other.rectangles.count == 1 {
            let box = rectangles[0]
            guard let cut = box.intersection(other.rectangles[0]) else { return self }
            if cut == box { return Region() }
            // Emit the sweep's three bands directly. As in an unbounded
            // sweep, omit fragments whose origin cannot be represented.
            var result = Region()
            func append(_ x: Int64, _ y: Int64, _ endX: Int64, _ endY: Int64) {
                if let part = Self.rect(minX: x, minY: y, maxX: endX, maxY: endY) {
                    result.rectangles.append(part)
                }
            }
            append(box.minX, box.minY, box.maxX, cut.minY)
            append(box.minX, cut.minY, cut.minX, cut.maxY)
            append(cut.maxX, cut.minY, box.maxX, cut.maxY)
            append(box.minX, cut.maxY, box.maxX, box.maxY)
            return result
        }
        return Self.combine(self, other, where: { $0 && !$1 })
    }

    package func intersection(_ other: Region) -> Region {
        if isEmpty || other.isEmpty { return Region() }
        if rectangles.count == 1, other.rectangles.count == 1 {
            guard let overlap = rectangles[0].intersection(other.rectangles[0]) else {
                return Region()
            }
            if overlap == rectangles[0] { return self }
            if overlap == other.rectangles[0] { return other }
            return Region(overlap)
        }
        if rectangles.count == 1 { return other.clipped(to: rectangles[0]) }
        if other.rectangles.count == 1 { return clipped(to: other.rectangles[0]) }
        return Self.combine(self, other, where: { $0 && $1 })
    }

    /// Most individual draws touch at most one of the repair rectangles.
    /// Multiple clipped spans can coalesce, so normalize them together.
    private func clipped(to box: RegionRect) -> Region {
        var first: RegionRect?
        for rect in rectangles {
            guard let hit = rect.intersection(box) else { continue }
            if first != nil {
                return Region(rectangles: rectangles.compactMap { $0.intersection(box) })
            }
            first = hit
        }
        return first.map(Region.init) ?? Region()
    }

    package func translated(x: Int32, y: Int32) -> Region {
        var moved = self
        for index in moved.rectangles.indices {
            moved.rectangles[index].x += x
            moved.rectangles[index].y += y
        }
        return moved
    }

    /// Coverage of at most `count` disjoint rectangles that holds this one,
    /// joining neighbors where that adds the fewest pixels. For damage, where
    /// drawing more than changed is valid.
    package func bounded(to count: Int) -> Region {
        guard rectangles.count > count, count > 0, let bounds else { return self }
        var result = joiningNeighbors(to: count, within: bounds)
        // Neighbors in sweep order often cross a wide gap between
        // columns. Try joining repeated spans along either axis. Keep
        // only a cheaper cover that fits after resolving overlaps.
        if count > 1 {
            for vertical in [true, false] {
                if let bands = bands(vertical: vertical, limit: count),
                    bands.area < result.area
                {
                    result = bands
                }
            }
        }
        return result
    }

    // The caller has already proved that the bounds fit one RegionRect.
    private var area: Int64 { rectangles.reduce(0) { $0 + $1.area } }

    private func bands(vertical: Bool, limit: Int) -> Region? {
        var spans: [Range<Int64>: RegionRect] = [:]
        for rect in rectangles {
            let span = vertical ? rect.minX..<rect.maxX : rect.minY..<rect.maxY
            if let previous = spans[span] {
                spans[span] = previous.union(rect)
            } else {
                guard spans.count < limit else { return nil }
                spans[span] = rect
            }
        }
        return Self.sweep(Array(spans.values), [], maximum: limit, where: { either, _ in either })
    }

    private func joiningNeighbors(to count: Int, within bounds: RegionRect) -> Region {
        // Past this many, finding the best join costs more than it saves.
        guard rectangles.count <= 256 else { return Region(bounds) }
        var boxes = rectangles
        /// The pixels that joining a box and the one after it adds.
        func cost(of index: Int) -> Int64 {
            let joined = boxes[index].union(boxes[index + 1])
            return joined.area - boxes[index].area - boxes[index + 1].area
        }
        var costs = (0..<(boxes.count - 1)).map(cost)
        while boxes.count > count {
            var best = 0
            for index in costs.indices where costs[index] < costs[best] { best = index }
            boxes[best] = boxes[best].union(boxes.remove(at: best + 1))
            // Only the joins with the box before and after it changed.
            costs.remove(at: best)
            if best < costs.count { costs[best] = cost(of: best) }
            if best > 0 { costs[best - 1] = cost(of: best - 1) }
        }
        // A join can cover part of another box. Overlaps join too, so each
        // pixel is in one rectangle.
        var index = 0
        while index < boxes.count {
            if let other = boxes.indices.first(where: {
                $0 > index && boxes[$0].intersection(boxes[index]) != nil
            }) {
                boxes[index] = boxes[index].union(boxes.remove(at: other))
                index = 0
            } else {
                index += 1
            }
        }
        var result = Region()
        result.rectangles = boxes.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
        return result
    }

    /// Edit only when the entire exact result fits the caller's budget.
    /// Never replace input or opacity coverage with a bounding rectangle.
    package mutating func apply(_ rect: RegionRect, subtracting: Bool, maximum: Int) -> Bool {
        guard maximum >= 0, rectangles.count <= maximum else { return false }
        guard !rect.isEmpty else { return true }
        guard
            let result = Self.sweep(
                rectangles, [rect], maximum: maximum,
                where: {
                    subtracting ? ($0 && !$1) : ($0 || $1)
                })
        else { return false }
        self = result
        return true
    }

    private static func combine(
        _ lhs: Region,
        _ rhs: Region,
        where include: (Bool, Bool) -> Bool
    ) -> Region {
        // No fragment limit. The bounded edit also rejects unrepresentable
        // origins instead of admitting a partial protocol update.
        sweep(lhs.rectangles, rhs.rectangles, maximum: nil, where: include) ?? Region()
    }

    /// The pixels that `include` takes, given whether a rectangle of `lhs` and
    /// one of `rhs` cover them. Those of either may overlap.
    private static func sweep(
        _ lhs: [RegionRect], _ rhs: [RegionRect], maximum: Int?,
        where include: (Bool, Bool) -> Bool
    ) -> Region? {
        struct Edge {
            let x: Int64
            let maxY: Int64
            let left: Bool
            let delta: Int
        }
        struct Span: Equatable {
            var minX: Int64
            var maxX: Int64
        }
        var rects =
            lhs.lazy.filter { !$0.isEmpty }.map { (rect: $0, left: true) }
            + rhs.lazy.filter { !$0.isEmpty }.map { (rect: $0, left: false) }
        guard !rects.isEmpty else { return Region() }
        rects.sort { $0.rect.minY < $1.rect.minY }
        var ys: [Int64] = []
        ys.reserveCapacity(rects.count * 2)
        for (rect, _) in rects {
            ys.append(rect.minY)
            ys.append(rect.maxY)
        }
        ys.sort()
        var output: [RegionRect] = []
        // The edges of the rectangles that cross a band, from left to right,
        // and the first rectangle that starts below it.
        var edges: [Edge] = []
        var next = 0
        // The spans of the band above and the output they went to, from left
        // to right.
        var above: [(span: Span, output: Int)] = []
        var here: [(span: Span, output: Int)] = []
        var spans: [Span] = []

        for yIndex in 0..<(ys.count - 1) {
            let minY = ys[yIndex]
            let maxY = ys[yIndex + 1]
            guard maxY > minY else { continue }
            spans.removeAll(keepingCapacity: true)
            var spanStart: Int64?

            edges.removeAll { $0.maxY <= minY }
            let first = next
            while next < rects.count, rects[next].rect.minY == minY {
                let (rect, left) = rects[next]
                edges.append(Edge(x: rect.minX, maxY: rect.maxY, left: left, delta: 1))
                edges.append(Edge(x: rect.maxX, maxY: rect.maxY, left: left, delta: -1))
                next += 1
            }
            if next > first { edges.sort { $0.x < $1.x } }

            // A band visits only the edges that cross it. Edges at the same x
            // take effect together, including touching intervals.
            var left = 0
            var right = 0
            var index = 0
            while index < edges.count {
                let x = edges[index].x
                repeat {
                    let edge = edges[index]
                    index += 1
                    if edge.left { left += edge.delta } else { right += edge.delta }
                } while index < edges.count && edges[index].x == x
                if include(left > 0, right > 0) {
                    if spanStart == nil { spanStart = x }
                } else if var start = spanStart {
                    // Two adjacent valid rectangles can exceed the size
                    // of a single wire rectangle. Split before narrowing.
                    let longest = Int64(Int32.max)
                    while x - start > longest {
                        let cut = min(start + longest, longest)
                        spans.append(Span(minX: start, maxX: cut))
                        start = cut
                    }
                    spans.append(Span(minX: start, maxX: x))
                    spanStart = nil
                }
            }

            here.removeAll(keepingCapacity: true)
            here.reserveCapacity(spans.count)
            var candidate = 0
            for span in spans {
                while candidate < above.count, above[candidate].span.minX < span.minX {
                    candidate += 1
                }
                if candidate < above.count, above[candidate].span == span,
                    let extended = rect(
                        minX: span.minX, minY: output[above[candidate].output].minY,
                        maxX: span.maxX, maxY: maxY)
                {
                    output[above[candidate].output] = extended
                    here.append((span, above[candidate].output))
                } else if let newRect = rect(
                    minX: span.minX, minY: minY, maxX: span.maxX, maxY: maxY)
                {
                    if let maximum, output.count >= maximum { return nil }
                    output.append(newRect)
                    here.append((span, output.count - 1))
                } else if maximum != nil {
                    return nil
                }
            }
            swap(&above, &here)
        }
        var result = Region()
        result.rectangles = output
        return result
    }

    private static func rect(minX: Int64, minY: Int64, maxX: Int64, maxY: Int64) -> RegionRect? {
        let width = maxX - minX
        let height = maxY - minY
        guard width > 0, height > 0,
            minX >= Int64(Int32.min), minX <= Int64(Int32.max),
            minY >= Int64(Int32.min), minY <= Int64(Int32.max),
            width <= Int64(Int32.max), height <= Int64(Int32.max)
        else { return nil }
        return RegionRect(
            x: Int32(minX), y: Int32(minY), width: Int32(width), height: Int32(height))
    }
}
