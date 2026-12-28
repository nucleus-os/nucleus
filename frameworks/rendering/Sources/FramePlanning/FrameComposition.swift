package import RenderModel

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
        /// The shadow drawn for a layer.
        case shadow(layer: UInt64)
        /// A decoded image that a painting's commands draw.
        case image(UInt64)
    }

    /// Content the frame draws for itself, unless an earlier one left it.
    package enum Producer: Sendable {
        case paint(FramePaintRequest)
        case shadow(ShadowMaterial)

        package var content: Content {
            switch self {
            case .paint(let request): .texture(request.reference)
            case .shadow(let material): .shadow(layer: material.layerId)
            }
        }

        /// What drawing it samples in turn.
        package var samples: [Content] {
            switch self {
            case .paint(let request): request.images.map(Content.image)
            case .shadow: []
            }
        }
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
        /// The one texel of its source that all of `area` shows; nil where the
        /// source lies as the operation maps it.
        package var texel: PlanRect? = nil
        /// Draw a painting's commands directly instead of sampling a texture.
        package fileprivate(set) var inPlace = false
    }

    /// Append what drawing `operation` of `plan` takes inside `visible`, which
    /// lies inside the output.
    private static func append(
        _ operation: Int, of plan: FramePlan, visible: Region, inPlace: Bool,
        to pieces: inout [Piece]
    ) {
        let op = plan.ops[operation]
        guard let footprint = op.footprint else { return }
        // A window's shadow is one color but for a band along its edges.
        // Reading the band alone, and one texel for the rest, spares reading
        // an image as large as the window. The whole shadow decides where the
        // two meet, so every repair draws a pixel the same way.
        if case .shadowQuad(let quad) = op, let flat = quad.flatMiddle {
            let band = Region(footprint).subtracting(Region(flat.pixels))
            for cut in visible.rectangles {
                for side in band.rectangles {
                    guard let area = side.intersection(cut) else { continue }
                    pieces.append(Piece(operation: operation, area: area))
                }
                if let middle = flat.pixels.intersection(cut) {
                    pieces.append(Piece(operation: operation, area: middle, texel: flat.texel))
                }
            }
            return
        }
        for cut in visible.rectangles {
            guard let area = footprint.intersection(cut) else { continue }
            pieces.append(Piece(operation: operation, area: area, inPlace: inPlace))
        }
    }

    /// Whether the operation `piece` belongs to draws pixels of the output
    /// outside it, so that an encoder drawing all of it has to clip. Taken
    /// from where the two lie: a piece cannot claim otherwise.
    package func cuts(_ piece: Piece, in plan: FramePlan) -> Bool {
        plan.ops[piece.operation].footprint?.intersection(output) != piece.area
    }

    /// Identity of the lowered operations below a moving foreground. The
    /// renderer binds client revisions and the target's generation separately.
    package struct Prefix: Equatable, Sendable {
        var layers: [LayerAppearance] = []
        var drawings: [UInt64] = []
        package internal(set) var clients: Set<UInt64> = []
        var shadows: [UInt64] = []
        package internal(set) var end = 0
    }

    /// Reconstruct the bottom stack only where the next read lacks it.
    package struct Group: Sendable {
        package let read: Region
        package let write: Region
        /// Where the image shows the stack before this frame writes it.
        package let held: Region
        /// Where it does once the frame has.
        package let valid: Region
        package let materialize: FrameComposition
        package let foreground: FrameComposition

        package init(
            _ prefix: Prefix, of plan: FramePlan, output: RegionRect,
            repair: Region, valid: Region,
            paints: [PaintContentHandle: PaintContentStore.Content]
        ) {
            read = repair
            held = valid
            let missing = repair.subtracting(valid)
            // Bound fragmentation by replaying the repair. Never round
            // validity outward across pixels the cache hasn't written.
            write = missing.rectangleCount > FrameDamage.maximumRectangles ? repair : missing
            let combined = valid.union(repair)
            self.valid = combined.rectangleCount > FrameDamage.maximumRectangles ? repair : combined
            // No painting is part of a stationary prefix.
            materialize = FrameComposition(
                plan, output: output, repair: write, paints: [:], operations: 0..<prefix.end)
            foreground = FrameComposition(
                plan, output: output, repair: read, paints: paints,
                operations: prefix.end..<plan.ops.count)
        }
    }

    /// How many pixels the operations of `prefix` draw, each as often as they
    /// draw it.
    package func pixelsDrawn(by prefix: Prefix) -> UInt64 {
        var pixels: UInt64 = 0
        for case .draw(let pieces) in passes {
            for piece in pieces {
                guard piece.operation < prefix.end else { return pixels }
                pixels += piece.area.pixelCount
            }
        }
        return pixels
    }

    package enum Pass: Sendable, Equatable {
        /// Start these pixels again from the background.
        case clear(Region)
        /// Replace these pixels with the stationary stack below this pass.
        case restore(Region)
        /// Draw pieces of operations in order, all inside the repair.
        case draw([Piece])
        /// Filter what the operations before this one drew in its reads.
        case backdrop(BackdropDependency)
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
    /// The appearances actually read, before deduplicating their imports.
    package let clientOperations: Set<Int>
    package let producers: [Producer]
    package let passes: [Pass]
    /// The pixels no operation drew because an opaque one above covers them,
    /// counted once for each operation.
    private let coveredPixelCount: UInt64

    package init(
        output: RegionRect, repair: Region?, imports: [PlanTextureReference],
        producers: [Producer], passes: [Pass], images: [UInt64] = [],
        imagesInPlace: [PaintContentHandle: [UInt64]] = [:], clientOperations: Set<Int> = [],
        coveredPixelCount: UInt64 = 0
    ) {
        self.output = output
        self.repair = repair
        self.imports = imports
        self.images = images
        self.imagesInPlace = imagesInPlace
        self.clientOperations = clientOperations
        self.producers = producers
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
        let op = plan.ops[piece.operation]
        guard piece.inPlace else { return op.forEachContent(visit) }
        guard case .textureQuad(let quad) = op, let handle = quad.texture else { return }
        for image in images(inPlace: PaintContentHandle(raw: handle.raw)) { visit(.image(image)) }
    }

    /// What `plan` must draw to show `output`, where the composition already
    /// shows it everywhere but in `repair`. `paints` are the paintings the plan
    /// names; one not among them draws nothing.
    package init(
        _ plan: FramePlan, output: RegionRect, repair: Region?,
        paints: [PaintContentHandle: PaintContentStore.Content] = [:]
    ) {
        self.init(
            plan, output: output, repair: repair, paints: paints, operations: plan.ops.indices)
    }

    /// The same frame over `repair`, which is all an image acquired since
    /// lacks. It takes what the frame was prepared from and nothing newer.
    package func repairing(
        _ repair: Region?, of plan: FramePlan,
        paints: [PaintContentHandle: PaintContentStore.Content]
    ) -> FrameComposition {
        repair == self.repair
            ? self : FrameComposition(plan, output: output, repair: repair, paints: paints)
    }

    private init(
        _ plan: FramePlan, output: RegionRect, repair: Region?,
        paints: [PaintContentHandle: PaintContentStore.Content], operations: Range<Int>
    ) {
        let whole = Region(output)
        let repair = repair.map { $0.intersection(whole) }
        let started = repair ?? whole

        // Walk back from the pixels to show. An operation nothing above needs
        // is left out, an opaque one ends the need for what lies under it, and
        // a backdrop needs everything it samples.
        struct Reached {
            let operation: Int
            var visible: Region
            var covered: UInt64 = 0
            var filter: BackdropDependency?
        }
        var needed = started
        var reached: [Reached] = []
        var filters = plan.resourceSummary.backdrops[...]
        for index in operations.reversed() {
            if needed.isEmpty { break }
            let op = plan.ops[index]
            guard op.reaches(needed) else { continue }
            var use = Reached(operation: index, visible: started)
            if case .backdrop = op {
                while let last = filters.last, last.operation > index { filters.removeLast() }
                guard let filter = filters.last, filter.operation == index,
                    let shown = filter.inside(output)
                else { continue }
                use.filter = shown
                needed.formUnion(shown.reads)
            } else {
                // One hole takes at most four rectangles. A fragmented
                // stack can cost more draws than it saves. In that case
                // retain the ordinary repair clip, never its bounding box.
                if needed != started, let bounds = op.footprint {
                    let original = started.intersection(Region(bounds))
                    let visible = original.intersection(needed)
                    if visible != original && visible.rectangleCount <= 4 {
                        use.visible = visible
                        use.covered = original.pixelCount - visible.pixelCount
                    }
                }
                if let opaque = op.opaqueArea(showing: op.painting(of: paints)) {
                    needed.subtract(opaque)
                }
            }
            reached.append(use)
        }

        var imports: [PlanTextureReference] = []
        var clientOperations: Set<Int> = []
        var producers: [Producer] = []
        /// Where each painting's producer is.
        var painted: [PlanTextureReference: Int] = [:]
        var passes: [Pass] = []
        if operations.lowerBound > 0 {
            passes.append(.restore(started))
        } else if let first = reached.last.map({ plan.ops[$0.operation] }),
            first.initializes(started, showing: first.painting(of: paints))
        {
            // A single solid background replaces both the clear and the
            // pieces we would otherwise draw around the foreground.
            reached[reached.count - 1].visible = started
            reached[reached.count - 1].covered = 0
        } else if !started.isEmpty {
            passes.append(.clear(started))
        }
        var known: Set<Content> = []
        var images: [UInt64] = []
        var imagesInPlace: [PaintContentHandle: [UInt64]] = [:]
        /// The images `painting` draws, which the frame then needs.
        func needImages(of painting: PaintContentHandle) -> [UInt64] {
            let drawn = paints[painting]?.imageDependencies ?? []
            for image in drawn where known.insert(.image(image)).inserted { images.append(image) }
            return drawn
        }
        var covered: UInt64 = 0
        var run: [Piece] = []
        func endRun() {
            guard !run.isEmpty else { return }
            passes.append(.draw(run))
            run.removeAll()
        }
        for use in reached.reversed() {
            let op = plan.ops[use.operation]
            if let filter = use.filter {
                endRun()
                passes.append(.backdrop(filter))
                continue
            }
            covered += use.covered
            var inPlace = false
            if case .textureQuad(let quad) = op, let painting = op.painting(of: paints)?.direct,
                let handle = quad.texture.map({ PaintContentHandle(raw: $0.raw) }),
                quad.draws(painting)
            {
                inPlace = true
                if imagesInPlace[handle] == nil {
                    imagesInPlace[handle] = needImages(of: handle)
                }
            }
            Self.append(
                use.operation, of: plan, visible: use.visible, inPlace: inPlace, to: &run)
            if inPlace { continue }
            switch op {
            case .textureQuad(let quad):
                guard let handle = quad.texture else { continue }
                if quad.role == .content { clientOperations.insert(use.operation) }
                let reference = PlanTextureReference(role: quad.role, handle: handle)
                let shown = quad.role == .paint ? quad.shownPainting(on: output) : nil
                guard known.insert(.texture(reference)).inserted else {
                    if let place = painted[reference], case .paint(var request) = producers[place] {
                        request.shown = request.shown.flatMap { a in shown.map { a.union($0) } }
                        if let extent = quad.paintExtent {
                            let held = request.extent ?? extent
                            request.extent = PixelSize(
                                width: max(held.width, extent.width),
                                height: max(held.height, extent.height))
                        }
                        producers[place] = .paint(request)
                    }
                    continue
                }
                if quad.role == .paint {
                    painted[reference] = producers.count
                    producers.append(
                        .paint(
                            FramePaintRequest(
                                layerID: quad.layerId, reference: reference,
                                localDamage: quad.localPaintDamage, shown: shown,
                                extent: quad.paintExtent,
                                images: needImages(of: PaintContentHandle(raw: handle.raw)))))
                } else {
                    imports.append(reference)
                }
            case .shadowQuad(let quad):
                if let handle = quad.texture {
                    let reference = PlanTextureReference(role: .shadow, handle: handle)
                    if known.insert(.texture(reference)).inserted { imports.append(reference) }
                }
                if let material = quad.material,
                    known.insert(.shadow(layer: material.layerId)).inserted
                {
                    producers.append(.shadow(material))
                }
            case .fillQuad, .visualStyle, .backdrop: break
            }
        }
        endRun()
        self.init(
            output: output, repair: repair, imports: imports, producers: producers, passes: passes,
            images: images, imagesInPlace: imagesInPlace, clientOperations: clientOperations,
            coveredPixelCount: covered)
    }

    /// The client surfaces the frame samples, in the order it first draws them.
    package var clientSurfaceIDs: [UInt64] {
        imports.filter { $0.role == .content }.map(\.handle.raw)
    }

    package var drawnOperationCount: Int {
        passes.reduce(0) { count, pass in
            switch pass {
            case .clear, .restore: count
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
            case .backdrop, .restore: continue
            case .draw(let pieces): for piece in pieces { draw += piece.area.pixelCount }
            }
        }
        return (clear, draw, coveredPixelCount)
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
        /// twice, or stretches a texel over pixels that show others.
        case misplacedPiece(Int)
        /// A filter names other pixels than the plan's backdrop, or writes
        /// outside the repair.
        case misplacedFilter(Int)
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
        in plan: FramePlan, paints: [PaintContentHandle: PaintContentStore.Content] = [:]
    ) -> Violation? {
        var cleared = Region()
        var last = -1
        /// What the operation being drawn has covered.
        var drawn = Region()
        var available = Set(imports.map(Content.texture)).union(images.map(Content.image))
        var unused = available
        for producer in producers {
            for source in producer.samples {
                guard available.contains(source) else {
                    return .missingSource(of: producer.content, source)
                }
                unused.remove(source)
            }
        }
        for producer in producers {
            available.insert(producer.content)
            unused.insert(producer.content)
        }
        let area = area
        for pass in passes {
            switch pass {
            case .clear(let region), .restore(let region):
                guard region.subtracting(area).isEmpty else { return .misplacedClear }
                cleared.formUnion(region)
            case .draw(let pieces):
                for piece in pieces {
                    let index = piece.operation
                    if index != last {
                        guard index > last else { return .unorderedDraw(index) }
                        last = index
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
                    if let texel = piece.texel {
                        guard case .shadowQuad(let quad) = plan.ops[index],
                            let flat = quad.flatMiddle, flat.texel == texel,
                            flat.pixels.intersection(piece.area) == piece.area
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
            case .backdrop(let filter):
                guard filter.operation > last else { return .unorderedDraw(filter.operation) }
                last = filter.operation
                if !cleared.contains(filter.reads) { return .finishedRead(filter.operation) }
                // An encoder clips the filter to its shape alone.
                guard case .backdrop(let spec) = plan.ops[filter.operation],
                    BackdropDependency(spec, at: filter.operation)?.inside(output) == filter,
                    area.contains(filter.writes)
                else { return .misplacedFilter(filter.operation) }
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
        _ region: Region, showing painting: PaintContentStore.Content?
    ) -> Bool {
        switch self {
        case .fillQuad, .visualStyle: break
        case .textureQuad(let quad):
            guard let direct = painting?.direct, quad.draws(direct) else { return false }
        case .shadowQuad, .backdrop: return false
        }
        guard let opaque = opaqueArea(showing: painting) else { return false }
        return region.rectangles.allSatisfy { opaque.intersection($0) == $0 }
    }

    /// The painting it shows, of `paints`.
    fileprivate func painting(
        of paints: [PaintContentHandle: PaintContentStore.Content]
    ) -> PaintContentStore.Content? {
        guard case .textureQuad(let quad) = self, quad.role == .paint, let handle = quad.texture
        else { return nil }
        return paints[PaintContentHandle(raw: handle.raw)]
    }

    /// Visit what drawing the operation samples, without making a list of it.
    func forEachContent(_ visit: (FrameComposition.Content) -> Void) {
        switch self {
        case .textureQuad(let quad):
            if let handle = quad.texture {
                visit(.texture(PlanTextureReference(role: quad.role, handle: handle)))
            }
        case .shadowQuad(let quad):
            if let handle = quad.texture {
                visit(.texture(PlanTextureReference(role: .shadow, handle: handle)))
            }
            if let material = quad.material { visit(.shadow(layer: material.layerId)) }
        case .fillQuad, .visualStyle, .backdrop: break
        }
    }
}
