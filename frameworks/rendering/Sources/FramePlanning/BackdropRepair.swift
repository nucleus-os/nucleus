package import RenderModel

/// One of the backdrops an output shows, from frame to frame.
package struct BackdropID: Hashable, Sendable {
    package let layer: LayerAppearance
    /// Its place among the backdrops of that appearance.
    package let index: Int

    package init(layer: LayerAppearance, index: Int = 0) {
        self.layer = layer
        self.index = index
    }
}

/// A backdrop of a frame, and where it stands among what the frame draws.
package struct PlacedBackdrop: Sendable, Equatable {
    package enum Filter: Sendable, Equatable {
        case material(DualKawase)
        /// A clear blur, which samples these pixels and keeps nothing.
        case clear(reads: RegionRect)
    }

    package let id: BackdropID
    /// The place of its layer in the drawing order.
    package let order: Int
    /// The window that it samples what lies behind; nil for one that samples
    /// all that is drawn before it.
    package let window: LayerAppearance?
    /// The place of the first layer it does not sample: its window's first, or
    /// its own.
    package let source: Int
    /// Whether its own layer drew something before it.
    package let coversOwnLayer: Bool
    package let filter: Filter
    /// The pixels it draws, inside the output.
    package let writes: RegionRect
    /// Those that it replaces; see `BackdropDependency`.
    package let replaces: RegionRect?

    package init(
        id: BackdropID, order: Int, behind window: (id: LayerAppearance, order: Int)? = nil,
        coversOwnLayer: Bool = false, filter: Filter, writes: RegionRect,
        replaces: RegionRect? = nil
    ) {
        self.id = id
        self.order = order
        self.window = window?.id
        self.source = window?.order ?? order
        self.coversOwnLayer = coversOwnLayer
        self.filter = filter
        self.writes = writes
        self.replaces = replaces
    }

    /// Whether it samples what its own layer drew before it.
    private var samplesOwnLayer: Bool { window == nil && coversOwnLayer }

    /// Whether `change` lies in what it samples.
    fileprivate func covers(_ change: PlacedChange) -> Bool {
        change.order < source || change.order == source && samplesOwnLayer && !change.isContent
    }

    /// Whether it samples what `other` draws, which comes before it.
    fileprivate func covers(_ other: PlacedBackdrop) -> Bool {
        other.order < source || other.order == source && samplesOwnLayer
    }

    /// Whether both filter the same scene alike, so either's samples are the
    /// other's as well.
    fileprivate func shares(with other: PlacedBackdrop) -> Bool {
        source == other.source && filter == other.filter && !samplesOwnLayer
            && !other.samplesOwnLayer
    }
}

/// Pixels that a frame changes, and the layer it changes them in.
package struct PlacedChange: Sendable, Equatable {
    package var area: RegionRect
    /// The place of the layer in the drawing order. One that is gone has that
    /// of the layer it lay right above, or -1 if it lay above none.
    package var order: Int
    /// Whether only the layer's content changed, which it draws last, above
    /// every backdrop of its own.
    package var isContent: Bool

    package init(_ area: RegionRect, order: Int, isContent: Bool = false) {
        self.area = area
        self.order = order
        self.isContent = isContent
    }
}

/// What an output keeps of its materials' blurs: the half size of the filtered
/// source, which the last step of each samples. One image holds that of every
/// material, each where it lies on the output, so a material that moves finds
/// what it still shows where it was.
package struct FilteredSources: Sendable, Equatable {
    package struct Held: Sendable, Equatable {
        package var blur: DualKawase
        /// The window behind which it was sampled; see `PlacedBackdrop`.
        package var window: LayerAppearance?
        /// Where the image holds the material's own, in pixels of the half
        /// size.
        package var valid: Region

        package init(blur: DualKawase, behind window: LayerAppearance? = nil, valid: Region) {
            self.blur = blur
            self.window = window
            self.valid = valid
        }
    }

    package var held: [BackdropID: Held]

    package init(_ held: [BackdropID: Held] = [:]) { self.held = held }
}

/// What a frame draws again because of its backdrops.
///
/// The composition holds the finished frame, so a filter can sample only what
/// the frame first draws again beneath it. A material therefore filters just
/// what it lacks of what is drawn again, and the rest comes from what the
/// output kept. Two that overlap cannot both keep what they share. The upper
/// one does, and the lower one is not drawn where that replaces it.
package struct BackdropRepair: Sendable, Equatable {
    /// What the composition must draw again, with all that is filtered.
    package private(set) var repair: Region
    /// What can differ once shown: the changes, and where backdrops show them.
    package private(set) var presented: Region
    /// What each material can use of the kept image when its turn comes, in
    /// pixels of the half size. One that the repair does not reach is here too:
    /// it keeps no more than this, whatever it held before.
    package private(set) var usable: [BackdropID: Region] = [:]

    /// `backdrops` come in the order they are drawn in, and every area lies
    /// inside `output`. No region has more rectangles than `limit`.
    package init(
        changes: [PlacedChange], backdrops: [PlacedBackdrop], kept: FilteredSources,
        output: RegionRect, limit: Int = FrameDamage.maximumRectangles
    ) {
        let (width, height) = (output.width, output.height)
        let changed = Region(rectangles: changes.map(\.area))
        presented = changed.bounded(to: limit)

        /// What each backdrop changes of what it shows.
        var shown: [Region] = []
        var valid: [BackdropID: Region] = [:]
        for backdrop in backdrops {
            // A material above the entire edit samples the same union.
            // Bound only after including the lower backdrops it sees.
            var beneath =
                changes.allSatisfy { backdrop.covers($0) }
                ? changed
                : Region(rectangles: changes.compactMap { backdrop.covers($0) ? $0.area : nil })
            for (other, changed) in zip(backdrops, shown)
            where !changed.isEmpty && backdrop.covers(other) {
                beneath.formUnion(changed)
            }
            beneath = beneath.bounded(to: limit)
            var own = Region()
            switch backdrop.filter {
            case .clear(let reads):
                if beneath.rectangles.contains(where: { $0.intersection(reads) != nil }) {
                    own.formUnion(backdrop.writes)
                }
            case .material(let blur):
                let stale = Region(
                    rectangles: beneath.rectangles.map {
                        blur.filtered(from: $0, width: width, height: height)
                    })
                for area in stale.rectangles {
                    let result = blur.result(from: area, width: width, height: height)
                    if let seen = result.intersection(backdrop.writes) { own.formUnion(seen) }
                }
                if let held = kept.held[backdrop.id], held.blur == blur,
                    held.window == backdrop.window
                {
                    valid[backdrop.id] = held.valid.subtracting(stale)
                }
            }
            shown.append(own)
            presented.formUnion(own)
        }
        presented = presented.bounded(to: limit)

        // What a filter samples is drawn again up to it, which can reach other
        // backdrops, and what one filters is no other's any more. So this
        // repeats until neither changes. Both only ever grow.
        repair = presented
        /// What each material filters.
        var refiltered = [RegionRect?](repeating: nil, count: backdrops.count)
        while true {
            let current = (repair: repair, refiltered: refiltered)
            for (index, backdrop) in backdrops.enumerated() {
                guard case .material = backdrop.filter else { continue }
                var own = valid[backdrop.id] ?? Region()
                for (other, overwritten) in zip(backdrops[..<index], refiltered) {
                    guard let overwritten, !backdrop.shares(with: other) else { continue }
                    own.subtract(overwritten)
                }
                usable[backdrop.id] = own
            }
            // From the top down, as `FrameComposition` leaves out what a
            // material replaces unless a filter samples it.
            var needed = repair
            /// What filters above sample, which nothing drawn since the scene
            /// they sample was finished has to show.
            var pending: [(filter: Int, reads: RegionRect)] = []
            for (index, backdrop) in backdrops.enumerated().reversed() {
                pending.removeAll {
                    guard backdrops[$0.filter].covers(backdrop) else { return false }
                    needed.formUnion($0.reads)
                    return true
                }
                let drawn = needed.intersection(Region(backdrop.writes))
                if drawn.isEmpty { continue }
                let reads: RegionRect
                switch backdrop.filter {
                case .clear(let sampled): reads = sampled
                case .material(let blur):
                    if let replaced = backdrop.replaces { needed.subtract(replaced) }
                    let own = usable[backdrop.id] ?? Region()
                    guard let lacking = blur.lacking(own, for: drawn, in: output) else { continue }
                    let all = refiltered[index]?.union(lacking) ?? lacking
                    refiltered[index] = all
                    reads = blur.pyramid(filtering: all, width: width, height: height).reads
                }
                pending.append((index, reads))
                repair.formUnion(reads)
            }
            repair = repair.bounded(to: limit)
            if repair == current.repair, refiltered == current.refiltered { break }
        }
    }
}

extension DualKawase {
    /// What drawing `area` samples of the filtered half size beyond `held`, as
    /// one rectangle; nil when that has it all.
    package func lacking(
        _ held: Region, for area: Region, in output: RegionRect
    ) -> RegionRect? {
        Region(
            rectangles: area.rectangles.map {
                filtered(under: $0, width: output.width, height: output.height)
            }
        ).subtracting(held).bounds
    }
}
