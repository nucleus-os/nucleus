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

    package init(rectangles: [RegionRect]) {
        self = rectangles.reduce(into: Region()) { result, rect in
            result.formUnion(rect)
        }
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
        return Region(rect).subtracting(self).isEmpty
    }

    package mutating func formUnion(_ rect: RegionRect) {
        guard !rect.isEmpty else { return }
        self = Self.combine(self, Region(rect), where: { $0 || $1 })
    }

    package mutating func formUnion(_ other: Region) {
        self = Self.combine(self, other, where: { $0 || $1 })
    }

    package func union(_ other: Region) -> Region {
        Self.combine(self, other, where: { $0 || $1 })
    }

    package mutating func subtract(_ rect: RegionRect) {
        guard !rect.isEmpty else { return }
        self = subtracting(Region(rect))
    }

    package func subtracting(_ other: Region) -> Region {
        Self.combine(self, other, where: { $0 && !$1 })
    }

    package func intersection(_ other: Region) -> Region {
        Self.combine(self, other, where: { $0 && $1 })
    }

    /// Returns exact coverage unless it exceeds the caller's storage budget, in
    /// which case the conservative bounding rectangle is returned. This is suitable
    /// for damage, where overdraw is valid; input and opaque regions stay exact.
    package func conservative(maxRectangles: Int) -> Region {
        guard rectangles.count > maxRectangles, let bounds else { return self }
        return Region(bounds)
    }

    /// Edit only when the entire exact result fits the caller's budget.
    /// Never replace input or opacity coverage with a bounding rectangle.
    package mutating func apply(_ rect: RegionRect, subtracting: Bool, maximum: Int) -> Bool {
        guard maximum >= 0, rectangles.count <= maximum else { return false }
        guard !rect.isEmpty else { return true }
        guard
            let result = Self.sweep(
                self, Region(rect), maximum: maximum,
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
        sweep(lhs, rhs, maximum: nil, where: include) ?? Region()
    }

    private static func sweep(
        _ lhs: Region, _ rhs: Region, maximum: Int?,
        where include: (Bool, Bool) -> Bool
    ) -> Region? {
        struct Edge {
            let x: Int64
            let rect: RegionRect
            let left: Bool
            let delta: Int
        }
        var edges: [Edge] = []
        var heights = Set<Int64>()
        for (region, left) in [(lhs, true), (rhs, false)] {
            for rect in region.rectangles {
                heights.insert(rect.minY)
                heights.insert(rect.maxY)
                edges.append(Edge(x: rect.minX, rect: rect, left: left, delta: 1))
                edges.append(Edge(x: rect.maxX, rect: rect, left: left, delta: -1))
            }
        }
        guard !edges.isEmpty else { return Region() }
        let ys = heights.sorted()
        edges.sort { $0.x < $1.x }
        struct Span: Hashable {
            var minX: Int64
            var maxX: Int64
        }
        var output: [RegionRect] = []
        var active: [Span: Int] = [:]

        for yIndex in 0..<(ys.count - 1) {
            let minY = ys[yIndex]
            let maxY = ys[yIndex + 1]
            var spans: [Span] = []
            var spanStart: Int64?

            // Each horizontal band visits each sorted edge once. Edges at
            // the same x take effect together, including touching intervals.
            var left = 0
            var right = 0
            var index = 0
            while index < edges.count {
                let x = edges[index].x
                repeat {
                    let edge = edges[index]
                    index += 1
                    guard edge.rect.minY <= minY, minY < edge.rect.maxY else { continue }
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

            var nextActive: [Span: Int] = [:]
            for span in spans {
                if let index = active[span], output[index].maxY == minY,
                    let extended = rect(
                        minX: span.minX, minY: output[index].minY, maxX: span.maxX, maxY: maxY)
                {
                    output[index] = extended
                    nextActive[span] = index
                } else if let newRect = rect(
                    minX: span.minX, minY: minY, maxX: span.maxX, maxY: maxY)
                {
                    if let maximum, output.count >= maximum { return nil }
                    output.append(newRect)
                    nextActive[span] = output.count - 1
                } else if maximum != nil {
                    return nil
                }
            }
            active = nextActive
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
