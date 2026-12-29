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
    /// Appearances on both sides of the comparison, including removals.
    package private(set) var compared = 0
    /// What its composition must draw again. All that a backdrop has to sample
    /// is in here, because the composition holds the finished frame there and
    /// not the prefix the backdrop reads.
    package var repair: Region
    /// What can differ once shown, including cursor movement and excluding
    /// pixels repaired only to supply a filter's input.
    package var presented: Region
    /// Whether the composition is drawn whole, whatever it holds.
    package var full: Bool
    /// What each material can still use of what the output kept of its blur;
    /// see `BackdropRepair`.
    package var usable: [BackdropID: Region]

    package init(
        repair: Region, presented: Region, full: Bool, usable: [BackdropID: Region] = [:]
    ) {
        self.repair = repair
        self.presented = presented
        self.full = full
        self.usable = usable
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
        backdrops: [PlacedBackdrop] = [], kept: FilteredSources = FilteredSources(),
        forceFull: Bool, width: UInt32, height: UInt32, cursorDamage: [FrameCopyRegion] = []
    ) -> FrameDamage {
        let bounds = RegionRect(
            x: 0, y: 0, width: Int32(clamping: width), height: Int32(clamping: height))
        let target = Region(bounds)
        /// The union of `rects` inside the target.
        func region(of rects: [RegionRect]) -> Region {
            Region(rectangles: rects.compactMap { $0.intersection(bounds) })
        }
        var whole = FrameDamage(repair: target, presented: target, full: true)
        guard !forceFull, let previous else { return whole }
        whole.compared = drawn.count + previous.count

        var changes: [PlacedChange] = []
        func change(_ area: RegionRect, order: Int, isContent: Bool = false) {
            guard let area = area.intersection(bounds) else { return }
            changes.append(PlacedChange(area, order: order, isContent: isContent))
        }
        for (id, old) in previous where drawn[id] == nil {
            // It lay right below the first layer above it that is left.
            let above = previous.lazy.filter { $0.value.order > old.order }
                .compactMap { drawn[$0.key]?.order }.min()
            change(old.coverage, order: (above ?? drawn.count) - 1)
        }
        for (id, new) in drawn {
            guard let old = previous[id] else {
                change(new.coverage, order: new.order)
                continue
            }
            // A client surface keeps one texture handle across its buffers,
            // so new pixels show only as a content change.
            if old.coverage == new.coverage, old.composition == new.composition {
                switch new.content {
                case .none where old.drawing == new.drawing: break
                case .within(let areas):
                    for area in areas { change(area, order: new.order, isContent: true) }
                // The shadow stays as it is, and is worked out for every pixel.
                case .none, .all:
                    change(
                        new.contentArea ?? new.coverage, order: new.order,
                        isContent: new.contentArea != nil)
                }
            } else {
                change(old.coverage, order: new.order)
                change(new.coverage, order: new.order)
            }
        }
        // What lies beneath a backdrop can be other layers than before, though
        // none of them changed: in another order, or now part of its window or
        // no longer. Then nothing that was kept holds.
        var moved = reordered(drawn, previous)
        for (id, new) in drawn {
            guard let old = previous[id], old.window != new.window else { continue }
            moved += [old.coverage, new.coverage]
        }
        for area in moved { change(area, order: -1) }
        let filtered = BackdropRepair(
            changes: changes, backdrops: backdrops,
            kept: moved.isEmpty ? kept : FilteredSources(), output: bounds)
        let repair = filtered.repair
        if repair == target { return whole }
        // The cursor is above the composition, which stays as it is under it.
        var presented = filtered.presented
        presented.formUnion(
            region(
                of: cursorDamage.map {
                    RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                }))
        var damage = FrameDamage(
            repair: repair, presented: presented.bounded(to: maximumRectangles), full: false,
            usable: filtered.usable)
        damage.compared = whole.compared
        return damage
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
