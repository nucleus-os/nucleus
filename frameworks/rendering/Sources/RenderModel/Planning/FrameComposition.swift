/// The passes that bring one output's retained composition up to a frame: the
/// operations its missing pixels need, the content those draw, and what each
/// backdrop reads.
///
/// It is a value, decided before a target is acquired, and names operations by
/// their place in the plan it was made from.
package struct FrameComposition: Sendable {
    /// Something an operation or a painting samples.
    package enum Content: Hashable, Sendable {
        case texture(PlanTextureReference)
        /// A decoded image that a painting's commands draw.
        case image(UInt64)
    }

    /// Whole pixels one operation draws, wherever the frame shows it. The
    /// pieces of an operation follow one another and share no pixel. All that
    /// decides what shows is settled here: an encoder draws each piece as it
    /// stands, and accounting and validation read the same list.
    package struct Piece: Sendable, Equatable {
        package let operation: Int
        /// Inside the output, and never empty. How the source lies is the
        /// operation's own, whatever is cut away.
        package let area: RegionRect
        /// All of `area` lies in the flat middle of a shadow, so it takes one
        /// color and none of the shadow's arithmetic.
        package var isFlat = false
        /// Draw a painting's commands directly instead of sampling a texture.
        package fileprivate(set) var inPlace = false
        /// Index in this composition's requests. Every visible fragment
        /// of a painting references its final, merged request.
        package fileprivate(set) var painting: Int32 = -1
        var location: PlanOperations.Location?

        package func command(in plan: FramePlan) -> PlanOp {
            location?.command ?? plan.ops[operation]
        }

        // Location is an acceleration of the same position. Cold and
        // retained plans with identical cuts have the same pieces.
        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.operation == rhs.operation && lhs.area == rhs.area
                && lhs.isFlat == rhs.isFlat && lhs.inPlace == rhs.inPlace
        }
    }

    /// Append what drawing `operation` takes inside `visible`, which
    /// lies inside the output.
    private static func append(
        _ operation: Int, command op: PlanOp, location: PlanOperations.Location?,
        visible: Region, inPlace: Bool,
        to pieces: inout [Piece]
    ) {
        guard let footprint = op.footprint else { return }
        // A window's shadow is one color but for a band along its edges, and
        // only the band needs its blur worked out. The whole shadow decides
        // where the two meet, so every repair draws a pixel the same way.
        if case .shadowQuad(let quad) = op, let flat = quad.flatMiddle {
            let band = Region(footprint).subtracting(Region(flat))
            for cut in visible.rectangles {
                for side in band.rectangles {
                    guard let area = side.intersection(cut) else { continue }
                    pieces.append(Piece(operation: operation, area: area, location: location))
                }
                if let middle = flat.intersection(cut) {
                    pieces.append(
                        Piece(operation: operation, area: middle, isFlat: true, location: location))
                }
            }
            return
        }
        for cut in visible.rectangles {
            guard let area = footprint.intersection(cut) else { continue }
            pieces.append(
                Piece(operation: operation, area: area, inPlace: inPlace, location: location))
        }
    }

    /// Whether the operation `piece` belongs to draws pixels of the output
    /// outside it, so that an encoder drawing all of it has to clip. Taken
    /// from where the two lie: a piece cannot claim otherwise.
    package func cuts(_ piece: Piece, in plan: FramePlan) -> Bool {
        piece.command(in: plan).footprint?.intersection(output) != piece.area
    }

    /// Identity of the lowered operations below a moving foreground. The
    /// renderer binds client revisions, those of decoded pictures and the
    /// target's generation separately.
    package struct Prefix: Equatable, Sendable {
        var layers: [LayerAppearance] = []
        var drawings: [UInt64] = []
        /// The paintings among them, in order.
        package internal(set) var paintings: [PaintContentHandle] = []
        /// The backdrops among them, each with what it samples. All of that is
        /// part of the prefix as well.
        var backdrops: [BackdropDependency] = []
        package internal(set) var clients: Set<UInt64> = []
        package internal(set) var end = 0
    }

    /// Reconstruct the bottom stack only where the next read lacks it.
    package struct Group: Sendable {
        /// The pixels of the repair that show the stack, or have it sampled.
        package let read: Region
        /// What is drawn into the image: what `read` finds missing there, and
        /// what filters sample for that.
        package let write: Region
        /// Where the image shows the stack before this frame writes it.
        package let held: Region
        /// Where it does once the frame has. What was drawn for filters alone
        /// shows no more than they sample.
        package let valid: Region
        package let materialize: FrameComposition
        package let foreground: FrameComposition

        /// Nil where the frame is to be drawn without the image: what it reads
        /// is in too many pieces, or the stack would filter over what the
        /// foreground counts on.
        package init?(
            _ prefix: Prefix, of plan: FramePlan, output: RegionRect,
            repair: Region, valid: Region, usable: [BackdropID: Region] = [:],
            paints: FramePaints
        ) {
            var backdrops = FrameComposition.backdrops(of: plan, on: output, usable: usable)
            let repair = repair.intersection(Region(output))
            var above = Walk(showing: repair, within: repair)
            above.visit(
                prefix.end..<plan.ops.count, of: plan, on: output, among: backdrops, paints: paints)
            let read = above.rest
            guard read.rectangleCount <= FrameDamage.maximumRectangles else { return nil }

            // A filter samples the stack as it is before the backdrop, which
            // the image does not hold once it is finished. What it samples is
            // drawn from the bottom again, and all of the stack over it where
            // the frame reads that.
            var missing = read.subtracting(valid)
            var write = missing
            var below: Walk
            while true {
                if missing.rectangleCount > FrameDamage.maximumRectangles {
                    // Bound fragmentation by replaying what is read. Never
                    // round validity outward across pixels the image lacks.
                    missing = read
                }
                write.formUnion(missing)
                below = Walk(showing: missing, within: write)
                below.visit(
                    0..<prefix.end, of: plan, on: output, among: backdrops, paints: paints)
                let spoiled = missing.union(below.sampled.intersection(read))
                let drawn = write.union(below.sampled)
                if spoiled == missing, drawn == write { break }
                missing = spoiled
                write = drawn
            }
            for filtering in below.filters {
                for (index, backdrop) in backdrops
                where index >= prefix.end && backdrop.filter.blur != nil {
                    guard backdrop.own.intersection(Region(filtering.writes)).isEmpty else {
                        return nil
                    }
                }
            }

            self.read = read
            self.write = write
            held = valid
            let combined = valid.subtracting(write).union(read)
            self.valid = combined.rectangleCount > FrameDamage.maximumRectangles ? read : combined
            materialize = FrameComposition(
                plan, output: output, repair: write, following: below, over: nil,
                among: &backdrops)
            foreground = FrameComposition(
                plan, output: output, repair: repair, following: above, over: read,
                among: &backdrops)
        }
    }

    /// How many pixels a device draws in the time that a pass takes it however
    /// little it draws.
    package static let passCost: UInt64 = 1 << 20

    /// What each frame like this one spends on the operations of `prefix`, in
    /// pixels drawn: every pixel as often as it is, in the images that filters
    /// go through too, and `passCost` for each step of a filter. A material
    /// that finds its samples in the next frame spends them only once, which
    /// is left out.
    package func repeatedCost(of prefix: Prefix) -> UInt64 {
        let filters = passes.compactMap {
            if case .filter(let filtering) = $0 { filtering } else { nil }
        }
        var filtered = 0
        func cost(_ writes: some Sequence<RegionRect>) -> UInt64 {
            writes.reduce(0) { $0 + $1.pixelCount + Self.passCost }
        }
        var pixels: UInt64 = 0
        for pass in passes {
            switch pass {
            case .clear, .restore: continue
            case .draw(let pieces):
                for piece in pieces {
                    guard piece.operation < prefix.end else { return pixels }
                    pixels += piece.area.pixelCount
                }
            case .filter(let filtering):
                guard filtering.material.operation < prefix.end else { return pixels }
                filtered += 1
                let isOverwritten = filters[filtered...].contains {
                    !$0.material.shares(with: filtering.material)
                        && $0.writes.intersection(filtering.writes) != nil
                }
                if isOverwritten { pixels += cost(filtering.pyramid.steps.lazy.map(\.writes)) }
            case .backdrop(let backdrop):
                guard backdrop.operation < prefix.end else { return pixels }
                pixels += backdrop.draws.pixelCount
                if let clear = backdrop.filter.clear {
                    let steps = clear.steps(drawing: backdrop.filter.writes, of: output)
                    pixels += cost(steps.lazy.map(\.writes))
                }
            }
        }
        return pixels
    }

    /// What brings the filtered half size of `output` up to date for a material,
    /// and with it for all that filter the same scene.
    package struct Filtering: Sendable, Equatable {
        package let material: BackdropDependency
        package let pyramid: DualKawase.Pyramid
        /// All the pixels of the output, whose half size the steps end in.
        package let output: RegionRect

        package init(
            _ material: BackdropDependency, by pyramid: DualKawase.Pyramid, on output: RegionRect
        ) {
            self.material = material
            self.pyramid = pyramid
            self.output = output
        }

        /// All that `material` shows; nil for a clear blur.
        package init?(whole material: BackdropDependency, on output: RegionRect) {
            guard let blur = material.blur else { return nil }
            let shown = blur.filtered(
                under: material.writes, width: output.width, height: output.height)
            self.init(
                material,
                by: blur.pyramid(filtering: shown, width: output.width, height: output.height),
                on: output)
        }

        /// The pixels of the composition that it samples.
        package var reads: RegionRect { pyramid.reads }

        /// The pixels of the filtered half size that it brings up to date.
        package var writes: RegionRect { pyramid.steps[pyramid.steps.count - 1].writes }
    }

    /// What a backdrop draws in a frame. A material shows the filtered half
    /// size, and a clear blur samples the composition itself.
    package struct Backdrop: Sendable, Equatable {
        package let filter: BackdropDependency
        /// The pixels it draws, inside what it writes.
        package let draws: Region
        /// All the pixels of the output, whose half size a material shows.
        package let output: RegionRect

        package init(_ filter: BackdropDependency, draws: Region, on output: RegionRect) {
            self.output = output
            self.filter = filter
            self.draws = draws
        }

        /// One that draws all of `filter`.
        package init(whole filter: BackdropDependency, on output: RegionRect) {
            self.init(filter, draws: Region(filter.writes), on: output)
        }

        package var operation: Int { filter.operation }

        /// The pixels it draws with nothing showing through.
        package var replaces: Region {
            filter.replaces.map { draws.intersection(Region($0)) } ?? Region()
        }

        /// The pixels of the filtered half size that it shows; none for a clear
        /// blur.
        package var shows: Region {
            guard let blur = filter.blur else { return Region() }
            return Region(
                rectangles: draws.rectangles.map {
                    blur.filtered(under: $0, width: output.width, height: output.height)
                })
        }
    }

    package enum Pass: Sendable, Equatable {
        /// Start these pixels again from the background.
        case clear(Region)
        /// Replace these pixels with the stationary stack below this pass.
        case restore(Region)
        /// Draw pieces of operations in order, all inside the repair.
        case draw([Piece])
        /// Filter for a material what the operations before its source drew.
        case filter(Filtering)
        /// Draw a material from the filtered half size, or a clear blur of what
        /// the operations before it drew.
        case backdrop(Backdrop)
    }

    package let output: RegionRect
    /// The pixels to draw again; nil for all of them, whatever is held.
    package let repair: Region?
    /// Content others made, in the order it is first drawn.
    package let imports: [PlanTextureReference]
    /// The decoded images its paintings draw, in place or into textures, each
    /// once and in the order they are first needed.
    package let images: [UInt64]
    /// Those that each painting drawn in place draws.
    private let imagesInPlace: [PaintContentHandle: [UInt64]]
    /// One entry per operation drawn directly, regardless of its repair cuts.
    /// The painter releases the previous texture for this layer and output.
    package let layersInPlace: [UInt64]
    /// The appearances actually read, before deduplicating their imports.
    package let clientOperations: Set<Int>
    /// The paintings it samples, which the frame draws for itself unless an
    /// earlier one left them.
    package let paintings: [FramePaintRequest]
    package let passes: [Pass]
    /// Operations tested against the pixels this composition needs.
    package private(set) var candidates = 0
    /// The materials of the plan, by operation, and what each can use of the
    /// filtered half size when its turn comes: what the frame finds of its own
    /// there, less what the materials before it write.
    package let usable: [Int: Region]
    /// What the filtered half size holds once the frame is drawn.
    package let filtered: FilteredSources
    /// The pixels no operation drew because an opaque one above covers them,
    /// counted once for each operation.
    private let coveredPixelCount: UInt64

    package init(
        output: RegionRect, repair: Region?, imports: [PlanTextureReference],
        paintings: [FramePaintRequest], passes: [Pass], images: [UInt64] = [],
        imagesInPlace: [PaintContentHandle: [UInt64]] = [:], layersInPlace: [UInt64] = [],
        clientOperations: Set<Int> = [],
        usable: [Int: Region] = [:], filtered: FilteredSources = FilteredSources(),
        coveredPixelCount: UInt64 = 0
    ) {
        self.usable = usable
        self.filtered = filtered
        self.output = output
        self.repair = repair
        self.imports = imports
        self.images = images
        self.imagesInPlace = imagesInPlace
        self.layersInPlace = layersInPlace
        self.clientOperations = clientOperations
        self.paintings = paintings
        self.passes = passes
        self.coveredPixelCount = coveredPixelCount
    }

    /// Every pixel the passes write.
    package var area: Region { repair ?? Region(output) }

    /// The decoded images that the painting `handle` draws where it is drawn
    /// in place.
    package func images(inPlace handle: PaintContentHandle) -> [UInt64] {
        imagesInPlace[handle] ?? []
    }

    /// Visit what drawing `piece` samples: what its operation shows, or for a
    /// painting drawn in place, the images its commands draw.
    func forEachContent(of piece: Piece, in plan: FramePlan, _ visit: (Content) -> Void) {
        if piece.inPlace && imagesInPlace.isEmpty { return }
        if let handle = piece.location?.texture {
            if piece.inPlace {
                for image in images(inPlace: PaintContentHandle(raw: handle.raw)) {
                    visit(.image(image))
                }
            } else {
                visit(.texture(.init(role: .paint, handle: handle)))
            }
            return
        }
        let op = piece.command(in: plan)
        guard piece.inPlace else { return op.forEachContent(visit) }
        guard case .textureQuad(let quad) = op, let handle = quad.texture else { return }
        for image in images(inPlace: PaintContentHandle(raw: handle.raw)) { visit(.image(image)) }
    }

    /// What `plan` must draw to show `output`, where the composition already
    /// shows it everywhere but in `repair`. `usable` is what each material finds
    /// of its own in the filtered half size, and `repair` holds all that the
    /// rest of it samples; see `BackdropRepair`. `paints` are the paintings the
    /// plan names; one not among them draws nothing.
    package init(
        _ plan: FramePlan, output: RegionRect, repair: Region?,
        usable: [BackdropID: Region] = [:],
        paints: FramePaints = [:]
    ) {
        let shown = repair.map { $0.intersection(Region(output)) }
        var backdrops = Self.backdrops(of: plan, on: output, usable: usable)
        let whole = shown ?? Region(output)
        var walk = Walk(showing: whole, within: whole)
        walk.visit(plan.ops.indices, of: plan, on: output, among: backdrops, paints: paints)
        self.init(
            plan, output: output, repair: shown, following: walk, over: nil, among: &backdrops)
    }

    /// The same frame over `repair`, which is all an image acquired since
    /// lacks. It takes what the frame was prepared from and nothing newer. A
    /// frame with backdrops is composed in an image of its output's instead.
    package func repairing(
        _ repair: Region?, of plan: FramePlan,
        paints: FramePaints
    ) -> FrameComposition {
        repair == self.repair
            ? self : FrameComposition(plan, output: output, repair: repair, paints: paints)
    }

    /// A backdrop of the plan, and if it is a material what it still has of the
    /// filtered half size.
    private struct KnownBackdrop {
        let filter: BackdropDependency
        let placed: PlacedBackdrop
        var own: Region
    }

    /// The backdrops of `plan`, by operation.
    private static func backdrops(
        of plan: FramePlan, on output: RegionRect, usable: [BackdropID: Region]
    ) -> [Int: KnownBackdrop] {
        guard plan.backdropDrawCount() > 0 else { return [:] }
        precondition(plan.bounds == output, "what backdrops filter follows from the output")
        return zip(plan.resourceSummary.backdrops, plan.placedBackdrops).reduce(into: [:]) {
            $0[$1.0.operation] = KnownBackdrop(
                filter: $1.0, placed: $1.1, own: usable[$1.1.id] ?? Region())
        }
    }

    /// Goes back through a plan's operations from the pixels to show. One that
    /// nothing above needs is left out, an opaque one ends the need for what
    /// lies under it, and a backdrop needs everything it samples below its
    /// source.
    private struct Walk {
        struct Reached {
            let operation: Int
            let location: PlanOperations.Location?
            let registration: PaintContentStore.Registration?
            var visible: Region
            var covered: UInt64 = 0
        }

        /// The pixels that are drawn, those that filters sample among them.
        let started: Region
        private var needed: Region
        /// What no material above replaces, though something opaque may hide it.
        private var open: Region
        /// What backdrops above sample, once the walk is below their source.
        private var pending: [(source: Int, reads: RegionRect)] = []
        /// The operations that draw, from the last on.
        private(set) var reached: [Reached] = []
        /// What the materials reached have to filter, from the last on.
        private(set) var filters: [Filtering] = []
        /// All that the backdrops reached sample of the scene, with what the
        /// clear blurs among them draw.
        private(set) var sampled = Region()
        private(set) var candidates = 0

        init(showing needed: Region, within started: Region) {
            self.started = started
            self.needed = needed
            open = needed
        }

        /// What still shows of the operations below, or is sampled of them.
        var rest: Region {
            pending.reduce(into: needed) { $0.formUnion($1.reads) }
        }

        mutating func visit(
            _ operations: Range<Int>, of plan: FramePlan, on output: RegionRect,
            among backdrops: [Int: KnownBackdrop],
            paints: FramePaints
        ) {
            let partial = started != Region(output)
            var end = operations.upperBound
            var run = PlanOperations.Run(start: end)
            while end > operations.lowerBound {
                if end == run.start {
                    run = plan.ops.run(
                        endingAt: end, touching: partial ? needed : nil,
                        pending: pending)
                }
                guard let index = run.previous(before: end) else {
                    end = run.start
                    continue
                }
                if index < operations.lowerBound { break }
                end = index
                if !pending.isEmpty {
                    pending.removeAll {
                        guard index < $0.source else { return false }
                        needed.formUnion($0.reads)
                        return true
                    }
                }
                if needed.isEmpty, pending.isEmpty { break }
                candidates += 1
                let command = run.geometry[index - run.start]
                let filter = backdrops[index]?.filter
                guard command.reaches(needed) else {
                    if let replaced = filter?.replaces { open.subtract(replaced) }
                    continue
                }
                let location = plan.ops.locate(index, in: run)
                let op = location?.command ?? command
                let registration: PaintContentStore.Registration?
                if case .textureQuad(let quad) = op, quad.role == .paint, let handle = quad.texture
                {
                    registration = paints.registration(for: .init(raw: handle.raw))
                } else {
                    registration = nil
                }
                var use = Reached(
                    operation: index, location: location, registration: registration,
                    visible: started)
                if case .backdrop = op, filter == nil { continue }
                if let filter, filter.blur == nil {
                    // Skia's blur draws all of its shape.
                    use.visible = Region(filter.writes)
                    pending.append((filter.source, filter.reads))
                    sampled.formUnion(filter.reads)
                    sampled.formUnion(filter.writes)
                } else {
                    // A material keeps what the frame draws again of it even
                    // where something opaque hides that, or what uncovers it
                    // would filter again. Where another material replaces it,
                    // the half size holds that one's, and it has nothing to
                    // show.
                    let kept = filter.map { needed.union(open).intersection(Region($0.writes)) }
                    if let kept { use.visible = kept }
                    // One hole takes at most four rectangles. Overlapping
                    // windows take more, and each has to save the pixels it
                    // costs a draw for. A stack so fragmented that they do not
                    // keeps the ordinary repair clip, never its bounding box.
                    if needed != started, let bounds = filter?.writes ?? op.footprint {
                        let original = started.intersection(Region(bounds))
                        let visible = original.intersection(needed)
                        let covered = original.pixelCount - visible.pixelCount
                        let added = max(visible.rectangleCount - original.rectangleCount, 0)
                        if covered > 0,
                            visible.rectangleCount <= 4
                                || covered >= UInt64(added) * RegionRect.leastWorthHiding
                        {
                            use.visible = visible
                            use.covered = covered
                        }
                    }
                    if let filter, let blur = filter.blur, let kept {
                        if let replaced = filter.replaces {
                            needed.subtract(replaced)
                            open.subtract(replaced)
                        }
                        // What is filtered for one above that samples the same
                        // scene is its own as well.
                        var own = backdrops[index]?.own ?? Region()
                        for other in filters where other.material.shares(with: filter) {
                            own.formUnion(other.writes)
                        }
                        if let lacking = blur.lacking(own, for: kept, in: output) {
                            let pyramid = blur.pyramid(
                                filtering: lacking, width: output.width, height: output.height)
                            filters.removeAll {
                                $0.material.shares(with: filter)
                                    && $0.writes.intersection(lacking) == $0.writes
                            }
                            filters.append(Filtering(filter, by: pyramid, on: output))
                            pending.append((filter.source, pyramid.reads))
                            sampled.formUnion(pyramid.reads)
                        }
                    } else if let opaque = op.opaqueArea(showing: registration) {
                        needed.subtract(opaque)
                    }
                }
                reached.append(use)
            }
        }
    }

    /// The passes that draw what `walk` reached. They go over the pixels
    /// `restored` of the stationary stack, or over nothing where that is nil.
    /// `backdrops` are left with what each has once all is drawn.
    private init(
        _ plan: FramePlan, output: RegionRect, repair: Region?, following walk: Walk,
        over restored: Region?, among backdrops: inout [Int: KnownBackdrop]
    ) {
        let started = walk.started
        var reached = walk.reached
        var filters = walk.filters
        let found = backdrops.filter { $0.value.filter.blur != nil }.mapValues(\.own)
        var imports: [PlanTextureReference] = []
        var clientOperations: Set<Int> = []
        var paintings: [FramePaintRequest] = []
        /// Where each is among `paintings`.
        var painted: [UInt64: Int] = [:]
        var passes: [Pass] = []
        if let restored {
            // The stack is read only where it shows. What hides it elsewhere
            // is drawn over the background.
            let hidden = started.subtracting(restored)
            if !hidden.isEmpty { passes.append(.clear(hidden)) }
            if !restored.isEmpty { passes.append(.restore(restored)) }
        } else if let bottom = reached.last,
            // What a filter samples has to be there before it.
            filters.last.map({ $0.material.source > bottom.operation }) ?? true,
            case let first = bottom.location?.command ?? plan.ops[bottom.operation],
            first.initializes(started, showing: bottom.registration)
        {
            // A single solid background replaces both the clear and the
            // pieces we would otherwise draw around the foreground.
            if bottom.covered != 0 || bottom.visible != started {
                reached[reached.count - 1].visible = started
                reached[reached.count - 1].covered = 0
            }
        } else if !started.isEmpty {
            passes.append(.clear(started))
        }
        var known: Set<Content> = []
        var images: [UInt64] = []
        var imagesInPlace: [PaintContentHandle: [UInt64]] = [:]
        var layersInPlace: [UInt64] = []
        /// The images `painting` draws, which the frame then needs.
        func needImages(of painting: PaintContentStore.Registration?) -> [UInt64] {
            let drawn = painting?.content.imageDependencies ?? []
            for image in drawn where known.insert(.image(image)).inserted { images.append(image) }
            return drawn
        }
        var covered: UInt64 = 0
        var run: [Piece] = []
        if backdrops.isEmpty { run.reserveCapacity(reached.count) }
        func endRun() {
            guard !run.isEmpty else { return }
            passes.append(.draw(run))
            run.removeAll()
        }
        for use in reached.reversed() {
            let op = use.location?.command ?? plan.ops[use.operation]
            covered += use.covered
            while let next = filters.last, next.material.source <= use.operation {
                filters.removeLast()
                endRun()
                passes.append(.filter(next))
                // The image is one for all materials, so what is filtered now
                // belongs to those that filter the same scene, and is no
                // other's any more.
                for index in backdrops.keys {
                    if backdrops[index]?.filter.shares(with: next.material) == true {
                        backdrops[index]?.own.formUnion(next.writes)
                    } else {
                        backdrops[index]?.own.subtract(next.writes)
                    }
                }
            }
            // Only a backdrop needs its dependency. The walk and this pass
            // share the same operation index, even when ownership changes.
            if case .backdrop = op, let filter = backdrops[use.operation]?.filter {
                endRun()
                passes.append(.backdrop(Backdrop(filter, draws: use.visible, on: output)))
                continue
            }
            let painting = use.registration
            if case .textureQuad(let quad) = op, let painting, let direct = painting.content.direct,
                let texture = quad.texture, quad.draws(direct)
            {
                let start = run.count
                Self.append(
                    use.operation, command: op, location: use.location,
                    visible: use.visible, inPlace: true, to: &run)
                if run.count > start { layersInPlace.append(quad.layerId) }
                if !painting.content.imageDependencies.isEmpty {
                    let handle = PaintContentHandle(raw: texture.raw)
                    if imagesInPlace[handle] == nil {
                        imagesInPlace[handle] = needImages(of: painting)
                    }
                }
                continue
            }
            let firstPiece = run.count
            Self.append(
                use.operation, command: op, location: use.location,
                visible: use.visible, inPlace: false, to: &run)
            switch op {
            case .textureQuad(let quad):
                guard let handle = quad.texture else { continue }
                if quad.role == .content { clientOperations.insert(use.operation) }
                let reference = PlanTextureReference(role: quad.role, handle: handle)
                if quad.role == .paint {
                    // Each cell places and clips the same ink. Cell
                    // fractions do not describe a subset of that image.
                    let anchor = painting?.content.anchor.map {
                        PlacedAnchor($0, scale: Float(plan.frame.scale))
                    }
                    let anchored = anchor != nil
                    let shown = anchored ? nil : quad.shownPainting(on: output)
                    let extent: PixelSize?
                    if anchored, let painting {
                        let scale = Double(plan.frame.scale)
                        extent = PixelSize(
                            width: UInt32(
                                PaintProduction.pixelExtent(Double(painting.content.width) * scale)),
                            height: UInt32(
                                PaintProduction.pixelExtent(Double(painting.content.height) * scale)
                            ))
                    } else {
                        extent = quad.paintExtent
                    }
                    let cell = quad.paintExtent
                    let standalone =
                        anchored
                        && cell.map {
                            !PaintProduction.fitsPage(
                                width: Int32(clamping: $0.width), height: Int32(clamping: $0.height)
                            )
                        } == true
                    let allowsGlyphs =
                        quad.allowsGlyphs && (!anchored || cell != nil) && !standalone
                    let existing = painted[handle.raw]
                    let index = Int32(existing ?? paintings.count)
                    for part in firstPiece..<run.count { run[part].painting = index }
                    if let place = existing {
                        var request = paintings[place]
                        if standalone { request.requiresRecording = true }
                        if request.glyphLayout != nil,
                            !allowsGlyphs
                                || !PaintPlacement.canShareGlyphs(
                                    request.extent, extent, of: painting,
                                    scale: Double(plan.frame.scale))
                        {
                            request.glyphLayout = nil
                        }
                        request.shown = request.shown.flatMap { a in shown.map { a.union($0) } }
                        if let extent {
                            let held = request.extent ?? extent
                            request.extent = PixelSize(
                                width: max(held.width, extent.width),
                                height: max(held.height, extent.height))
                        }
                        paintings[place] = request
                        continue
                    }
                    painted[handle.raw] = paintings.count
                    paintings.append(
                        FramePaintRequest(
                            layerID: quad.layerId, reference: reference,
                            localDamage: plan.resourceSummary.paintDamage[quad.layerId],
                            shown: shown,
                            extent: extent,
                            images: needImages(of: painting),
                            glyphLayout: allowsGlyphs ? painting?.content.glyphLayout : nil,
                            anchor: anchor, requiresRecording: standalone))
                } else if known.insert(.texture(reference)).inserted {
                    imports.append(reference)
                }
            case .fillQuad, .visualStyle, .shadowQuad, .backdrop: break
            }
        }
        endRun()
        var filtered = FilteredSources()
        for backdrop in backdrops.values {
            guard let blur = backdrop.filter.blur else { continue }
            let (placed, own) = (backdrop.placed, backdrop.own)
            // Where it is in many pieces, following them all costs more than
            // filtering again what the largest leaves out.
            let kept =
                own.rectangleCount <= FrameDamage.maximumRectangles
                ? own
                : own.rectangles.max { $0.pixelCount < $1.pixelCount }.map { Region($0) }
            filtered.held[placed.id] = .init(
                blur: blur, behind: placed.window, valid: kept ?? Region())
        }
        self.init(
            output: output, repair: repair, imports: imports, paintings: paintings, passes: passes,
            images: images, imagesInPlace: imagesInPlace, layersInPlace: layersInPlace,
            clientOperations: clientOperations,
            usable: found, filtered: filtered, coveredPixelCount: covered)
        candidates = walk.candidates
    }

    /// Whether any pass draws a material, which takes the filtered half size.
    package var drawsMaterials: Bool {
        passes.contains {
            if case .backdrop(let backdrop) = $0 { backdrop.filter.blur != nil } else { false }
        }
    }

    /// The client surfaces the frame samples, in the order it first draws them.
    package var clientSurfaceIDs: [UInt64] {
        imports.filter { $0.role == .content }.map(\.handle.raw)
    }

    package var drawnOperationCount: Int {
        passes.reduce(0) { count, pass in
            switch pass {
            case .clear, .restore, .filter: count
            case .draw(let pieces):
                pieces.indices.reduce(count) {
                    let continues = $1 > 0 && pieces[$1 - 1].operation == pieces[$1].operation
                    return continues ? $0 : $0 + 1
                }
            case .backdrop: count + 1
            }
        }
    }

    /// Sum the pieces drawn, counting overlaps once per operation. Masks,
    /// texture taps and the encoder's own culling are outside this count.
    package var coverage: (clear: UInt64, draw: UInt64, skipped: UInt64) {
        var clear: UInt64 = 0
        var draw: UInt64 = 0
        for pass in passes {
            switch pass {
            case .clear(let region): clear += region.pixelCount
            case .filter, .backdrop, .restore: continue
            case .draw(let pieces): for piece in pieces { draw += piece.area.pixelCount }
            }
        }
        return (clear, draw, coveredPixelCount)
    }

    /// The pixels among those drawn that work out a shadow's blur, which costs
    /// more than any other draw of `plan`. A shadow's flat middle takes none.
    package func blurredPixelCount(in plan: FramePlan) -> UInt64 {
        passes.reduce(0) { count, pass in
            guard case .draw(let pieces) = pass else { return count }
            return pieces.reduce(count) { count, piece in
                guard !piece.isFlat, case .shadowQuad = piece.command(in: plan) else {
                    return count
                }
                return count + piece.area.pixelCount
            }
        }
    }

    package enum Violation: Error, Equatable {
        /// Pixels in the repair lack a clear or an unconditional first write.
        case unclearedRepair
        /// An operation blends over pixels the frame has not started again.
        case unclearedDraw(Int)
        /// A pass draws an operation that belongs before one already drawn.
        case unorderedDraw(Int)
        /// A clear or a restore writes outside the repair.
        case misplacedClear
        /// A piece lies outside its operation or the repair, draws a pixel
        /// twice, or takes one color for pixels that show others.
        case misplacedPiece(Int)
        /// A filter names other pixels than the plan's backdrop, or draws
        /// outside of those or of the repair.
        case misplacedFilter(Int)
        /// A material shows filtered pixels that are not its own, or not of
        /// this frame.
        case staleFilter(Int)
        /// An operation samples content nothing makes or imports.
        case missingContent(Int, Content)
        /// Something is made from content nothing imports.
        case missingSource(of: Content, Content)
        /// Content is made or imported that nothing samples.
        case unusedContent(Content)
        /// A backdrop samples pixels that hold the last frame, finished,
        /// instead of what lies under it in this one.
        case finishedRead(Int)
    }

    /// The first rule the passes break, drawing the operations of `plan` and
    /// the paintings they name of `paints`.
    package func violation(
        in plan: FramePlan, paints: FramePaints = [:]
    ) -> Violation? {
        var cleared = Region()
        var last = -1
        /// Whether a filter has sampled the last operation, which ends it.
        var isSampled = false
        /// What the operation being drawn has covered.
        var drawn = Region()
        var available = Set(imports.map(Content.texture)).union(images.map(Content.image))
        var unused = available
        for painting in paintings {
            for source in painting.samples {
                guard available.contains(source) else {
                    return .missingSource(of: painting.content, source)
                }
                unused.remove(source)
            }
        }
        for painting in paintings {
            available.insert(painting.content)
            unused.insert(painting.content)
        }
        let area = area
        let backdrops = Dictionary(
            uniqueKeysWithValues: plan.resourceSummary.backdrops.map { ($0.operation, $0) })
        /// What each material has of the filtered half size.
        var fresh = usable
        for pass in passes {
            switch pass {
            case .clear(let region), .restore(let region):
                guard region.subtracting(area).isEmpty else { return .misplacedClear }
                cleared.formUnion(region)
            case .draw(let pieces):
                for piece in pieces {
                    let index = piece.operation
                    if index != last || isSampled {
                        guard index > last else { return .unorderedDraw(index) }
                        last = index
                        isSampled = false
                        drawn = Region()
                        var missing: Content?
                        forEachContent(of: piece, in: plan) { content in
                            if !available.contains(content) { missing = missing ?? content }
                            unused.remove(content)
                        }
                        if let missing { return .missingContent(index, missing) }
                    }
                    let part = Region(piece.area)
                    guard let footprint = plan.ops[index].footprint,
                        piece.area.intersection(footprint) == piece.area,
                        area.contains(piece.area), drawn.intersection(part).isEmpty
                    else { return .misplacedPiece(index) }
                    if piece.isFlat {
                        guard case .shadowQuad(let quad) = plan.ops[index],
                            quad.flatMiddle?.intersection(piece.area) == piece.area
                        else { return .misplacedPiece(index) }
                    }
                    drawn.formUnion(part)
                    let op = plan.ops[index]
                    if op.initializes(part, showing: op.painting(of: paints)) {
                        cleared.formUnion(part)
                    } else if !cleared.contains(piece.area) {
                        return .unclearedDraw(index)
                    }
                }
            case .filter(let filtering):
                let material = filtering.material
                let index = material.operation
                // What it samples is complete, and nothing after it is drawn.
                guard material.source > last, index > last else { return .unorderedDraw(index) }
                last = material.source - 1
                isSampled = true
                if !cleared.contains(filtering.reads) { return .finishedRead(index) }
                guard backdrops[index] == material, filtering.output == output,
                    let blur = material.blur,
                    filtering.pyramid
                        == blur.pyramid(
                            filtering: filtering.writes, width: output.width,
                            height: output.height)
                else { return .misplacedFilter(index) }
                for (other, backdrop) in backdrops {
                    if backdrop.shares(with: material) {
                        fresh[other, default: Region()].formUnion(filtering.writes)
                    } else {
                        fresh[other]?.subtract(filtering.writes)
                    }
                }
            case .backdrop(let backdrop):
                let index = backdrop.operation
                guard index > last else { return .unorderedDraw(index) }
                last = index
                let writes = Region(backdrop.filter.writes)
                guard backdrops[index] == backdrop.filter, backdrop.output == output,
                    backdrop.draws.subtracting(writes).isEmpty,
                    backdrop.draws.subtracting(area).isEmpty,
                    // An encoder clips a clear blur to its shape alone.
                    backdrop.filter.blur != nil || backdrop.draws == writes
                else { return .misplacedFilter(index) }
                if backdrop.filter.blur == nil, !cleared.contains(backdrop.filter.reads) {
                    return .finishedRead(index)
                }
                if !backdrop.shows.subtracting(fresh[index] ?? Region()).isEmpty {
                    return .staleFilter(index)
                }
            }
        }
        if !area.subtracting(cleared).isEmpty { return .unclearedRepair }
        return unused.first.map(Violation.unusedContent)
    }
}

extension RegionRect {
    package var pixelCount: UInt64 { UInt64(width) * UInt64(height) }
}

extension Region {
    package var pixelCount: UInt64 { rectangles.reduce(0) { $0 + $1.pixelCount } }
}

extension PlanRect {
    fileprivate func union(_ other: PlanRect) -> PlanRect {
        let left = min(x, other.x)
        let top = min(y, other.y)
        return PlanRect(
            x: left, y: top, w: max(x + w, other.x + other.w) - left,
            h: max(y + h, other.y + other.h) - top)
    }
}

extension TextureQuad {
    /// Whether the quad shows `painting` by drawing its commands in place.
    /// Commands that cover one another are composed on their own where the
    /// quad fades them or a rounded edge cuts them, which takes a texture.
    func draws(_ painting: DirectPainting) -> Bool {
        guard blendMode == .srcOver, src == nil else { return false }
        if painting.fadesByCommand { return true }
        return alpha >= 1 && maskRRect?.cuts(dst) != true
    }
}

extension RRectMask {
    /// Whether the mask takes anything away from `area`.
    package func cuts(_ area: PlanRect) -> Bool {
        let right = area.x + area.w
        let bottom = area.y + area.h
        let maskRight = rect.x + rect.w
        let maskBottom = rect.y + rect.h
        if area.x < rect.x || area.y < rect.y || right > maskRight || bottom > maskBottom {
            return true
        }
        // Inside the mask's rectangle, only its corners take anything away,
        // and the area's own corner reaches farthest into each.
        func cuts(_ x: Float, _ y: Float, _ radius: Float) -> Bool {
            guard x < radius, y < radius else { return false }
            // The curve's antialiased edge begins a pixel inside it.
            let reach = max(radius - 1, 0)
            return (radius - x) * (radius - x) + (radius - y) * (radius - y) > reach * reach
        }
        let left = area.x - rect.x
        let top = area.y - rect.y
        return cuts(left, top, radii.0) || cuts(maskRight - right, top, radii.1)
            || cuts(maskRight - right, maskBottom - bottom, radii.2)
            || cuts(left, maskBottom - bottom, radii.3)
    }

    /// A part of `area` the mask takes nothing from: a rounded window still
    /// hides its middle. It stays a pixel inside the antialiased edges, beyond
    /// the corner arcs on each side.
    package func middle(of area: PlanRect) -> PlanRect? {
        let left = max(area.x, rect.x + max(radii.0, radii.3) + 1)
        let right = min(area.x + area.w, rect.x + rect.w - max(radii.1, radii.2) - 1)
        let top = max(area.y, rect.y + 1)
        let bottom = min(area.y + area.h, rect.y + rect.h - 1)
        return right > left && bottom > top
            ? PlanRect(x: left, y: top, w: right - left, h: bottom - top) : nil
    }
}

extension PlanOp {
    /// Only solid draws can start a repair without a clear. Even an opaque
    /// client texture depends on resolving an external image successfully, and
    /// a painting's on drawing one. `painting` is the one shown.
    fileprivate func initializes(
        _ region: Region, showing painting: PaintContentStore.Registration?
    ) -> Bool {
        switch self {
        case .fillQuad, .visualStyle: break
        case .textureQuad(let quad):
            guard let direct = painting?.content.direct, quad.draws(direct) else { return false }
        case .shadowQuad, .backdrop: return false
        }
        guard let opaque = opaqueArea(showing: painting) else { return false }
        return region.rectangles.allSatisfy { opaque.intersection($0) == $0 }
    }

    /// The painting it shows, of `paints`.
    fileprivate func painting(
        of paints: FramePaints
    ) -> PaintContentStore.Registration? {
        guard case .textureQuad(let quad) = self, quad.role == .paint, let handle = quad.texture
        else { return nil }
        return paints.registration(for: PaintContentHandle(raw: handle.raw))
    }

    /// Visit what drawing the operation samples, without making a list of it.
    func forEachContent(_ visit: (FrameComposition.Content) -> Void) {
        switch self {
        case .textureQuad(let quad):
            if let handle = quad.texture {
                visit(.texture(PlanTextureReference(role: quad.role, handle: handle)))
            }
        case .fillQuad, .visualStyle, .shadowQuad, .backdrop: break
        }
    }
}
