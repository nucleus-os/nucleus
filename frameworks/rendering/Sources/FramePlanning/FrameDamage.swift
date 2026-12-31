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
        var changes = Changes(bounds: bounds)
        guard !forceFull, let previous else { return changes.whole }
        changes.compared = drawn.count + previous.count
        let common = drawn.compactMap { id, new in
            previous[id].map { (new: new, old: $0) }
        }.sorted { $0.new.order < $1.new.order }
        if previous.count > common.count {
            var removed: [(order: Int, area: RegionRect)] = []
            for (id, old) in previous where drawn[id] == nil {
                if backdrops.isEmpty {
                    changes.add(old.coverage, order: -1)
                } else {
                    removed.append((old.order, old.coverage))
                }
            }
            // Place each removal just below the first surviving layer in
            // new order that used to be above it. As old orders increase,
            // a skipped survivor can never qualify for a later removal.
            removed.sort { $0.order < $1.order }
            var above = common[...]
            for old in removed {
                while let first = above.first, first.old.order <= old.order {
                    above.removeFirst()
                }
                changes.add(old.area, order: (above.first?.new.order ?? .max) - 1)
            }
        }
        // Moving between windows or changing order can change the input
        // to a material even when none of the individual drawings changed.
        var moved = reordered(common)
        for (id, new) in drawn {
            guard let old = previous[id] else {
                changes.add(new.coverage, order: new.order)
                continue
            }
            changes.compare(old, new)
            if old.window != new.window { moved += [old.coverage, new.coverage] }
        }
        for area in moved { changes.add(area, order: -1) }
        return changes.finish(
            backdrops: backdrops, kept: moved.isEmpty ? kept : FilteredSources(),
            cursorDamage: cursorDamage)
    }

    /// Both a full comparison and edits in stable slots feed the same
    /// damage and filter propagation. Only a full comparison needs to
    /// reconstruct order or look for removed layers.
    struct Changes {
        let bounds: RegionRect
        var compared = 0
        var areas: [PlacedChange] = []

        var whole: FrameDamage {
            let target = Region(bounds)
            var result = FrameDamage(repair: target, presented: target, full: true)
            result.compared = compared
            return result
        }

        mutating func add(_ area: RegionRect, order: Int, isContent: Bool = false) {
            guard let area = area.intersection(bounds) else { return }
            areas.append(PlacedChange(area, order: order, isContent: isContent))
        }

        mutating func compare(_ old: DrawnAppearance, _ new: DrawnAppearance) {
            // A client surface keeps one texture handle across its buffers,
            // so new pixels show only as a content change.
            if old.coverage == new.coverage, old.composition == new.composition {
                switch new.content {
                case .none where old.drawing == new.drawing: break
                case .within(let areas):
                    for area in areas { add(area, order: new.order, isContent: true) }
                // The shadow stays as it is, and is worked out for every pixel.
                case .none, .all:
                    add(
                        new.contentArea ?? new.coverage, order: new.order,
                        isContent: new.contentArea != nil)
                }
            } else {
                add(old.coverage, order: new.order)
                add(new.coverage, order: new.order)
            }
        }

        func finish(
            backdrops: [PlacedBackdrop], kept: FilteredSources,
            cursorDamage: [FrameCopyRegion]
        ) -> FrameDamage {
            let filtered = BackdropRepair(
                changes: areas, backdrops: backdrops, kept: kept,
                output: bounds)
            if filtered.repair == Region(bounds) { return whole }
            // The cursor is above the composition, which stays as it is under it.
            var presented = filtered.presented
            for rect in cursorDamage {
                if let area = RegionRect(
                    x: rect.x, y: rect.y, width: rect.width,
                    height: rect.height
                ).intersection(bounds) {
                    presented.formUnion(area)
                }
            }
            var damage = FrameDamage(
                repair: filtered.repair, presented: presented.bounded(to: maximumRectangles),
                full: false, usable: filtered.usable)
            damage.compared = compared
            return damage
        }
    }

    /// Where drawing order changed: the coverage of the fewest appearances
    /// whose moves explain it. Two that swapped are never both left out.
    private static func reordered(
        _ common: [(new: DrawnAppearance, old: DrawnAppearance)]
    ) -> [RegionRect] {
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
