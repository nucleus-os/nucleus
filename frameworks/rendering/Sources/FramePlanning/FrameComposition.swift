package import RenderModel

/// The passes that bring one output's retained composition up to a frame: the
/// operations its missing pixels need, the content those draw, and what each
/// backdrop reads.
///
/// It is a value, decided before a target is acquired, and names operations by
/// their place in the plan it was made from.
package struct FrameComposition: Sendable {
    /// Something an operation samples.
    package enum Content: Hashable, Sendable {
        case texture(PlanTextureReference)
        /// The shadow drawn for a layer.
        case shadow(layer: UInt64)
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
    }

    /// One use of a plan operation. Clipping and how to paint belong to
    /// the use, so the encoder and accounting see the same work.
    package struct Draw: Sendable, Equatable {
        package let operation: Int
        /// A tighter clip replaces the pass repair without remapping the source.
        package fileprivate(set) var clip: Region?
        /// Draw a painting's commands directly instead of sampling a texture.
        package fileprivate(set) var inPlace = false

        package init(_ operation: Int, clip: Region? = nil) {
            self.operation = operation
            self.clip = clip
        }
    }

    /// Identity of the lowered operations below a moving foreground. The
    /// renderer binds client revisions and the target's generation separately.
    package struct Prefix: Equatable, Sendable {
        var layers: [LayerAppearance] = []
        var drawings: [UInt64] = []
        package internal(set) var clients: Set<UInt64> = []
        var shadows: [UInt64] = []
        package internal(set) var end = 0

        var candidate: Self? { end >= 2 ? self : nil }
    }

    /// Reconstruct the bottom stack only where the next read lacks it.
    package struct Group: Sendable {
        package let read: Region
        package let write: Region
        package let valid: Region
        package let materialize: FrameComposition
        package let foreground: FrameComposition

        package init(
            _ prefix: Prefix, of plan: FramePlan, output: RegionRect,
            repair: Region, valid: Region,
            paints: [PaintContentHandle: PaintContentStore.Content]
        ) {
            read = repair
            let missing = repair.subtracting(valid)
            // Bound fragmentation by replaying the repair. Never round
            // validity outward across pixels the cache hasn't written.
            write = missing.rectangleCount > FrameDamage.maximumRectangles ? repair : missing
            let combined = valid.union(repair)
            self.valid = combined.rectangleCount > FrameDamage.maximumRectangles ? repair : combined
            materialize = FrameComposition(
                plan, output: output, repair: write, operations: 0..<prefix.end)
            foreground = FrameComposition(
                plan, output: output, repair: read, paints: paints,
                operations: prefix.end..<plan.ops.count)
        }
    }

    /// A lone background or draws covering at most one replacement's
    /// worth of pixels do not warrant another image.
    package func stationaryPrefix(
        of plan: FramePlan, since previous: [LayerAppearance: DrawnAppearance]?
    ) -> Prefix? {
        guard let previous, let repair, !repair.isEmpty,
            let prefix = plan.stationaryPrefix(since: previous)
        else { return nil }
        let replacement = repair.pixelCount
        var pixels: UInt64 = 0
        for case .draw(let draws) in passes {
            for draw in draws {
                guard draw.operation < prefix.end else { return nil }
                if let clip = draw.clip {
                    pixels += clip.pixelCount
                } else if let footprint = plan.ops[draw.operation].footprint {
                    pixels += repair.intersection(Region(footprint)).pixelCount
                }
                if pixels > replacement { return prefix }
            }
        }
        return nil
    }

    package enum Pass: Sendable, Equatable {
        /// Start these pixels again from the background.
        case clear(Region)
        /// Replace these pixels with the stationary stack below this pass.
        case restore(Region)
        /// Draw operations in order, inside the repair alone.
        case draw([Draw])
        /// Filter what the operations before this one drew in `samples`.
        case backdrop(Int, samples: Region)
    }

    package let output: RegionRect
    /// The pixels to draw again; nil for all of them, whatever is held.
    package let repair: Region?
    /// Content others made, in the order it is first drawn.
    package let imports: [PlanTextureReference]
    /// The appearances actually read, before deduplicating their imports.
    package let clientOperations: Set<Int>
    package let producers: [Producer]
    package let passes: [Pass]

    package init(
        output: RegionRect, repair: Region?, imports: [PlanTextureReference],
        producers: [Producer], passes: [Pass], clientOperations: Set<Int> = []
    ) {
        self.output = output
        self.repair = repair
        self.imports = imports
        self.clientOperations = clientOperations
        self.producers = producers
        self.passes = passes
    }

    /// What `plan` must draw to show `output`, where the composition already
    /// shows it everywhere but in `repair`. `paints` are the paintings the plan
    /// names; one not among them is drawn through a texture.
    package init(
        _ plan: FramePlan, output: RegionRect, repair: Region?,
        paints: [PaintContentHandle: PaintContentStore.Content] = [:]
    ) {
        self.init(
            plan, output: output, repair: repair, paints: paints, operations: plan.ops.indices)
    }

    private init(
        _ plan: FramePlan, output: RegionRect, repair: Region?,
        paints: [PaintContentHandle: PaintContentStore.Content] = [:], operations: Range<Int>
    ) {
        let whole = Region(output)
        let repair = repair.map { $0.intersection(whole) }
        let started = repair ?? whole

        // Walk back from the pixels to show. An operation nothing above needs
        // is left out, an opaque one ends the need for what lies under it, and
        // a backdrop needs everything it samples.
        var needed = started
        var reached: [Draw] = []
        for index in operations.reversed() {
            if needed.isEmpty { break }
            let op = plan.ops[index]
            guard op.reaches(needed) else { continue }
            var draw = Draw(index)
            if case .backdrop(let spec) = op {
                guard spec.enabled else { continue }
                needed.formUnion(Self.samples(of: spec, within: whole))
            } else {
                // One hole takes at most four rectangles. A fragmented
                // stack can cost more draws than it saves. In that case
                // retain the ordinary repair clip, never its bounding box.
                if needed != started, let bounds = op.footprint {
                    let original = started.intersection(Region(bounds))
                    let visible = original.intersection(needed)
                    if visible != original && visible.rectangleCount <= 4 {
                        draw.clip = visible
                    }
                }
                if let opaque = op.opaqueArea { needed.subtract(opaque) }
            }
            reached.append(draw)
        }

        var imports: [PlanTextureReference] = []
        var clientOperations: Set<Int> = []
        var producers: [Producer] = []
        /// Where each painting's producer is.
        var painted: [PlanTextureReference: Int] = [:]
        var passes: [Pass] = []
        if operations.lowerBound > 0 {
            passes.append(.restore(started))
        } else if let first = reached.last, plan.ops[first.operation].initializes(started) {
            // A single solid background replaces both the clear and the
            // pieces we would otherwise draw around the foreground.
            reached[reached.count - 1].clip = nil
        } else if !started.isEmpty {
            passes.append(.clear(started))
        }
        var known: Set<Content> = []
        var run: [Draw] = []
        func endRun() {
            guard !run.isEmpty else { return }
            passes.append(.draw(run))
            run.removeAll()
        }
        for var draw in reached.reversed() {
            let op = plan.ops[draw.operation]
            if case .backdrop(let spec) = op {
                endRun()
                passes.append(
                    .backdrop(draw.operation, samples: Self.samples(of: spec, within: whole)))
                continue
            }
            if case .textureQuad(let quad) = op, quad.role == .paint, let handle = quad.texture,
                let painting = paints[PaintContentHandle(raw: handle.raw)]?.direct,
                quad.draws(painting)
            {
                draw.inPlace = true
                run.append(draw)
                continue
            }
            run.append(draw)
            switch op {
            case .textureQuad(let quad):
                guard let handle = quad.texture else { continue }
                if quad.role == .content { clientOperations.insert(draw.operation) }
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
                                extent: quad.paintExtent)))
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
            clientOperations: clientOperations)
    }

    private static func samples(of spec: ExecSpec, within output: Region) -> Region {
        spec.sampleRegion.outwardRect.map { Region($0).intersection(output) } ?? Region()
    }

    /// The client surfaces the frame samples, in the order it first draws them.
    package var clientSurfaceIDs: [UInt64] {
        imports.filter { $0.role == .content }.map(\.handle.raw)
    }

    package var drawnOperationCount: Int {
        passes.reduce(0) { count, pass in
            switch pass {
            case .clear, .restore: count
            case .draw(let operations): count + operations.count
            case .backdrop: count + 1
            }
        }
    }

    /// Sum rectangular draw footprints, counting overlaps once per draw.
    /// Masks, texture taps and the encoder's own culling are outside this count.
    package func coverage(in plan: FramePlan) -> (clear: UInt64, draw: UInt64, skipped: UInt64) {
        var clear: UInt64 = 0
        var draw: UInt64 = 0
        var skipped: UInt64 = 0
        let area = repair ?? Region(output)
        for pass in passes {
            switch pass {
            case .clear(let region): clear += region.pixelCount
            case .backdrop, .restore: continue
            case .draw(let operations):
                for item in operations {
                    guard let footprint = plan.ops[item.operation].footprint else { continue }
                    var original: UInt64 = 0
                    for rect in area.rectangles {
                        if let part = rect.intersection(footprint) {
                            original += UInt64(part.width) * UInt64(part.height)
                        }
                    }
                    let planned = item.clip?.pixelCount ?? original
                    draw += planned
                    skipped += original - planned
                }
            }
        }
        return (clear, draw, skipped)
    }

    /// The pixels the filters read, including shared views of the composition.
    package var intermediatePixelCount: UInt64 {
        passes.reduce(0) { count, pass in
            guard case .backdrop(_, let samples) = pass else { return count }
            return count + samples.pixelCount
        }
    }

    package enum Violation: Error, Equatable {
        /// Pixels in the repair lack a clear or an unconditional first write.
        case unclearedRepair
        /// A pass draws an operation that belongs before one already drawn.
        case unorderedDraw(Int)
        /// An operation samples content nothing makes or imports.
        case missingContent(Int, Content)
        /// Content is made or imported that no operation samples.
        case unusedContent(Content)
        /// A backdrop samples pixels that hold the last frame, finished,
        /// instead of what lies under it in this one.
        case finishedRead(Int)
    }

    /// The first rule the passes break, drawing the operations of `plan`.
    package func violation(in plan: FramePlan) -> Violation? {
        var cleared = Region()
        var last = -1
        var available = Set(imports.map(Content.texture))
        for producer in producers { available.insert(producer.content) }
        var unused = available
        for pass in passes {
            switch pass {
            case .clear(let region), .restore(let region): cleared.formUnion(region)
            case .draw(let operations):
                for item in operations {
                    let index = item.operation
                    guard index > last else { return .unorderedDraw(index) }
                    if last == -1, item.clip == nil,
                        plan.ops[index].initializes(repair ?? Region(output))
                    {
                        cleared = repair ?? Region(output)
                    }
                    last = index
                    if item.inPlace { continue }
                    for content in plan.ops[index].content {
                        guard available.contains(content) else {
                            return .missingContent(index, content)
                        }
                        unused.remove(content)
                    }
                }
            case .backdrop(let index, let samples):
                guard index > last else { return .unorderedDraw(index) }
                last = index
                if !samples.subtracting(cleared).isEmpty { return .finishedRead(index) }
            }
        }
        if !(repair ?? Region(output)).subtracting(cleared).isEmpty { return .unclearedRepair }
        return unused.first.map(Violation.unusedContent)
    }
}

extension Region {
    package var pixelCount: UInt64 {
        rectangles.reduce(0) { $0 + UInt64($1.width) * UInt64($1.height) }
    }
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
        guard blendMode == .srcOver, src.w <= 0, src.h <= 0 else { return false }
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
}

extension PlanOp {
    /// Only solid draws can start a repair without a clear. Even an opaque
    /// client texture depends on resolving an external image successfully.
    fileprivate func initializes(_ region: Region) -> Bool {
        switch self {
        case .fillQuad, .visualStyle:
            guard let opaque = opaqueArea else { return false }
            return region.rectangles.allSatisfy { opaque.intersection($0) == $0 }
        case .textureQuad, .shadowQuad, .backdrop: return false
        }
    }

    /// What drawing the operation samples.
    package var content: [FrameComposition.Content] {
        switch self {
        case .textureQuad(let quad):
            quad.texture.map {
                [.texture(PlanTextureReference(role: quad.role, handle: $0))]
            } ?? []
        case .shadowQuad(let quad):
            (quad.texture.map {
                [.texture(PlanTextureReference(role: .shadow, handle: $0))]
            } ?? []) + (quad.material.map { [.shadow(layer: $0.layerId)] } ?? [])
        case .fillQuad, .visualStyle, .backdrop: []
        }
    }
}
