package import RenderModel

/// A rectangle of an output's pixels.
package struct FrameCopyRegion: Sendable, Equatable {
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
}

/// What a target lacks to show a frame, as disjoint rectangles of whole pixels.
package struct FrameDamage: Sendable {
    /// What its composition must draw again. A backdrop that must draw at all
    /// is in here with everything it samples, because the composition holds
    /// the finished frame there and not the prefix the backdrop reads.
    package var repair: Region
    /// What can differ once shown, including cursor movement and excluding
    /// pixels repaired only to supply a filter's input.
    package var presented: Region
    /// Whether the composition is drawn whole, whatever it holds.
    package var full: Bool

    package init(repair: Region, presented: Region, full: Bool) {
        self.repair = repair
        self.presented = presented
        self.full = full
    }

    /// More rectangles than this cost more to draw one by one than the pixels
    /// between them.
    package static let maximumRectangles = 16

    /// The box around everything presented.
    package var bounds: PhysicalRect? {
        presented.bounds.map {
            PhysicalRect(x: $0.x, y: $0.y, width: UInt32($0.width), height: UInt32($0.height))
        }
    }

    package static func plan(
        drawn: [LayerAppearance: DrawnAppearance],
        previous: [LayerAppearance: DrawnAppearance]?,
        backdrops: [BackdropDependency] = [], forceFull: Bool, width: UInt32, height: UInt32,
        cursorDamage: [FrameCopyRegion] = []
    ) -> FrameDamage {
        let bounds = RegionRect(
            x: 0, y: 0, width: Int32(clamping: width), height: Int32(clamping: height))
        let target = Region(bounds)
        let whole = FrameDamage(repair: target, presented: target, full: true)
        guard !forceFull, let previous else { return whole }

        var changed: [RegionRect] = []
        for (id, old) in previous where drawn[id] == nil { changed.append(old.coverage) }
        for (id, new) in drawn {
            guard let old = previous[id] else {
                changed.append(new.coverage)
                continue
            }
            // A client surface keeps one texture handle across its buffers,
            // so new pixels show only as a content change.
            if old.coverage == new.coverage, old.composition == new.composition {
                switch new.content {
                case .none where old.drawing == new.drawing: break
                case .within(let areas): changed += areas
                case .none, .all: changed.append(new.coverage)
                }
            } else {
                changed.append(old.coverage)
                changed.append(new.coverage)
            }
        }
        changed += reordered(drawn, previous)

        var repair = region(of: changed, within: target)
        // Growing the repair can reach another backdrop, and bounding it can
        // too, so both repeat until neither does. It only ever grows.
        var remaining = backdrops
        // Until a filter reads beyond its output, repair covers both.
        var filtered: Region?
        while true {
            repair = repair.bounded(to: maximumRectangles)
            let current = repair
            let count = remaining.count
            remaining.removeAll { backdrop in
                guard let input = backdrop.sampleRegion.outwardRect?.intersection(bounds),
                    current.rectangles.contains(where: { $0.intersection(input) != nil })
                else { return false }
                let output = backdrop.outputRegion.outwardRect?.intersection(bounds) ?? input
                if filtered == nil && output != input { filtered = repair }
                filtered?.formUnion(output)
                repair.formUnion(input)
                return true
            }
            if remaining.count == count { break }
        }
        if repair == target { return whole }
        // The cursor is above the composition, which stays as it is under it.
        var presented = filtered ?? repair
        presented.formUnion(
            region(
                of: cursorDamage.map {
                    RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                }, within: target))
        return FrameDamage(
            repair: repair, presented: presented.bounded(to: maximumRectangles), full: false)
    }

    /// The union of `rects` inside `target`.
    private static func region(of rects: [RegionRect], within target: Region) -> Region {
        rects.reduce(into: Region()) { result, rect in
            // One rectangle's clipping keeps the union of many off-screen or
            // overlapping ones small.
            let visible = Region(rect).intersection(target)
            if !visible.isEmpty { result.formUnion(visible) }
        }
    }

    /// Where drawing order changed: the coverage of the fewest appearances
    /// whose moves explain it. Two that swapped are never both left out.
    private static func reordered(
        _ drawn: [LayerAppearance: DrawnAppearance],
        _ previous: [LayerAppearance: DrawnAppearance]
    ) -> [RegionRect] {
        let common = drawn.compactMap { id, new in
            previous[id].map { (new: new, old: $0) }
        }.sorted { $0.new.order < $1.new.order }
        guard zip(common, common.dropFirst()).contains(where: { $0.old.order > $1.old.order })
        else { return [] }
        // The longest run still in its old order stays; the rest moved.
        var tails: [Int] = []
        var predecessors = [Int?](repeating: nil, count: common.count)
        for (index, entry) in common.enumerated() {
            var low = 0
            var high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if common[tails[middle]].old.order < entry.old.order {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            if low > 0 { predecessors[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var kept = Set<Int>()
        var next = tails.last
        while let index = next {
            kept.insert(index)
            next = predecessors[index]
        }
        return common.indices.filter { !kept.contains($0) }.flatMap {
            [common[$0].new.coverage, common[$0].old.coverage]
        }
    }
}
