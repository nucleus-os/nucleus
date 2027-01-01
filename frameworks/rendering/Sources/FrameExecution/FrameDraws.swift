package import BitmeadowGraphics
package import RenderModel

/// The draws of a frame's passes as a device's own encoder takes them: records
/// to copy into a buffer, batches of them in drawing order, and runs of
/// batches that write one image.
///
/// The planner has decided what shows and in which pieces, and the graph in
/// which passes. This says how each is drawn, the same for every device. All
/// that a pixel comes out as follows from its operation, so the records of an
/// operation's pieces differ in their area alone.
package struct FrameDraws: Sendable {
    /// What a device's shaders do with a record.
    package enum Program: Hashable, Sendable, CaseIterable {
        /// A color that replaces all of an area large enough that a device
        /// should clear it, which takes no shader.
        case fill
        /// A color, or an image filtered between its nearest pixels.
        case quad
        /// A clipped, one-to-one copy from the glyph atlas.
        case glyph
        /// An image shrunk by more than a pixel, averaged so that none of its
        /// pixels is skipped.
        case shrunk
        /// A client's image whose colors are not the working space's, averaged
        /// where it is shrunk.
        case decoded
        /// A rectangle, stroke or image that is turned, or whose edge is not
        /// that of the pixels a `quad` covers.
        case shape
        /// A rounded rectangle blurred by a Gaussian.
        case shadow
        /// A rounded rectangle with a border, and a background within.
        case styled
        /// A step of a material's blur into the next smaller image.
        case descend
        /// One into the next larger image.
        case ascend
        /// The last step, given the material's look and laid over the scene.
        case glass
        /// A step of a clear blur into an image half as large.
        case halve
        /// Its pass along one axis.
        case gaussian
        /// Its last step, enlarged and laid over the scene.
        case enlarge
        /// Composed colors converted into the display's.
        case convert

        /// Whether it is a step of a blur, which fills part of one image from
        /// another and is all that a run holds. A device can work it out
        /// without a render pass.
        package var isStep: Bool {
            switch self {
            case .descend, .ascend, .halve, .gaussian: true
            case .fill, .quad, .glyph, .shrunk, .decoded, .shape, .shadow, .styled, .glass,
                .enlarge, .convert:
                false
            }
        }

        /// Whether any batch of it replaces what it covers, or else whether any
        /// blends over that.
        package func draws(replacing: Bool) -> Bool {
            switch self {
            case .descend, .ascend, .halve, .gaussian, .convert: replacing
            case .glyph, .enlarge: !replacing
            case .fill, .quad, .shrunk, .decoded, .shape, .shadow, .styled, .glass: true
            }
        }

        /// The bytes of one record it draws.
        package var recordStride: Int {
            switch self {
            case .styled: MemoryLayout<Styled>.stride
            case .glyph: MemoryLayout<GlyphInstance>.stride
            case .decoded: MemoryLayout<Decoded>.stride
            case .fill, .quad, .shrunk, .shape, .shadow, .descend, .ascend, .glass, .halve,
                .gaussian, .enlarge, .convert:
                MemoryLayout<Quad>.stride
            }
        }
    }

    /// Why a frame cannot be drawn this way.
    package enum Refusal: Error, Equatable, Sendable {
        /// Something translucent replaces pixels it covers in part, which
        /// blending cannot express.
        case partialReplacement
    }

    /// What a batch samples.
    package enum Source: Hashable, Sendable {
        /// `tile` counts among those that `Shown` names, and is 0 where one
        /// image holds everything.
        case content(FrameComposition.Content, tile: Int = 0)
        /// The page of that number, whichever of its paintings are shown.
        case page(UInt64)
        case glyphs(Int)
        case image(FrameGraph.Resource)
    }

    /// Where all of a painting lies on a page it shares with others.
    package struct Place: Equatable, Sendable {
        package let page: UInt64
        package let x: Int32
        package let y: Int32

        package init(page: UInt64, x: Int32, y: Int32) {
            self.page = page
            self.x = x
            self.y = y
        }
    }

    package struct ImageSize: Equatable, Sendable {
        package let width: Int32
        package let height: Int32

        package init(width: Int32, height: Int32) {
            self.width = width
            self.height = height
        }
    }

    struct Glyph: Equatable, Sendable {
        let area: RegionRect
        /// Integer offsets from the label's origin to the atlas texels.
        let dx: Int32
        let dy: Int32
    }

    /// The destination keeps full pixel coordinates. The source origin and
    /// extent both fit within one 1,024-pixel atlas page, even after clipping.
    @frozen package struct GlyphInstance: BitwiseCopyable, Sendable {
        let origin: SIMD2<Int32>
        let atlas: SIMD4<UInt16>
    }

    struct GlyphRun: Equatable, Sendable {
        let page: Int
        let glyphs: [Glyph]
    }

    /// A retained stack and its foreground have independent request
    /// orders, even when both sample the same content.
    package struct Paintings: Sendable {
        package internal(set) var foreground: [Shown?] = []
        package internal(set) var retained: [Shown?] = []
    }

    /// What shows some content: one image of all its pixels, an image for each
    /// of the tiles of a large painting that are there, or a place on a page.
    package struct Shown: Equatable, Sendable {
        var glyphRun: GlyphRun?
        /// Where a cell places ink that keeps its own size.
        var anchor: PlacedAnchor?
        /// The pixels of all of it.
        package let size: ImageSize
        /// Empty where one image holds everything.
        package let tiles: [PaintProduction.Tile]
        /// Nil where the image holds nothing else.
        package let place: Place?
        /// How to read its colors; nil where they are the working space's. Only
        /// one image that holds everything has it.
        package let decoding: ColorDecoding?

        package init(
            width: Int32, height: Int32, tiles: [PaintProduction.Tile] = [], place: Place? = nil,
            decoding: ColorDecoding? = nil
        ) {
            precondition(decoding == nil || tiles.isEmpty && place == nil, "a painting to decode")
            size = ImageSize(width: width, height: height)
            self.tiles = tiles
            self.place = place
            self.decoding = decoding
        }
    }

    /// What a quad's record asks of its shader beyond a color.
    package struct Features: OptionSet, Sendable {
        package let rawValue: UInt32

        package init(rawValue: UInt32) { self.rawValue = rawValue }

        /// Read an image, and scale it by the color.
        package static let image = Features(rawValue: 1)
        /// Each pixel shows one of the image's own, so nothing is filtered.
        package static let exact = Features(rawValue: 2)
        /// An edge crosses pixels, which it covers in part.
        package static let edges = Features(rawValue: 4)
        /// A rounded mask may cut a pixel.
        package static let mask = Features(rawValue: 8)
        /// Take only the image's alpha, and color it.
        package static let tint = Features(rawValue: 16)
        /// Leave out what lies inside a shape's inner rectangle.
        package static let hollow = Features(rawValue: 32)
        /// No color lies beyond white, however a material's look changes it.
        package static let limited = Features(rawValue: 64)
    }

    /// One instance of any program but `styled` and `decoded`. Rectangles are
    /// left, top, right and bottom in the pixels of the image drawn into;
    /// corners go from the top left clockwise. The shaders read it as it lies
    /// here.
    ///
    /// A `shape` lies in a space of its own, which `column` and `row` take a
    /// pixel to. There `edges` is its outer rectangle, whose corners have the
    /// radius `row.w`, and `texels` the inner one of a hollow shape. An image's
    /// space is its own pixels.
    ///
    /// A `shadow` blurs the rectangle `edges` with the corners `radii`. Along
    /// each axis, `texels` takes a pixel to deviations of the blur in its first
    /// two components, and a unit of the radii in its last two.
    ///
    /// A step of a blur has in `edges` how far its diagonal samples lie from the
    /// center along each axis, in pixels of the image. `glass` is also cut by
    /// `mask`. There `color` is the tint, `edges.z` the saturation, `edges.w`
    /// the material's opacity and `row.w` how far its grain goes.
    ///
    /// `halve` has how far its samples lie as those steps do. A `gaussian` goes
    /// along `edges.xy` and weighs its own pixel by `row.w`. The pairs of
    /// `GaussianBlur.samples` begin with `edges.zw` and go on through `mask`,
    /// `radii` and `color`, up to the first without a weight. `enlarge` is cut
    /// by `mask` and scaled by the color.
    @frozen package struct Quad: BitwiseCopyable, Equatable, Sendable {
        /// The whole pixels to draw.
        package var area = SIMD4<Float>()
        package var edges = SIMD4<Float>()
        package var mask = SIMD4<Float>()
        package var radii = SIMD4<Float>()
        /// Premultiplied.
        package var color: SIMD4<Float>
        /// The centers of the outermost image pixels to read.
        package var texels = SIMD4<Float>()
        /// The image's column at a pixel (x, y) is the dot product of this and
        /// (x, y, 1). The last component holds the `Features`.
        package var column = SIMD4<Float>()
        /// The same for its row.
        package var row = SIMD4<Float>()

        package var features: Features {
            get { Features(rawValue: UInt32(column.w)) }
            set { column.w = Float(newValue.rawValue) }
        }
    }

    /// One instance of `Program.decoded`, laid out like a `Quad`: one that shows
    /// an image, and how to read its colors.
    @frozen package struct Decoded: BitwiseCopyable, Equatable, Sendable {
        package fileprivate(set) var quad: Quad
        package let decoding: ColorDecoding
    }

    /// One instance of `Program.styled`, laid out like a `Quad`.
    @frozen package struct Styled: BitwiseCopyable, Equatable, Sendable {
        package var area = SIMD4<Float>()
        package var rect: SIMD4<Float>
        package var radii: SIMD4<Float>
        /// Of the top, right, bottom and left border.
        package var widths: SIMD4<Float>
        package var background: SIMD4<Float>
        package var top: SIMD4<Float>
        package var right: SIMD4<Float>
        package var bottom: SIMD4<Float>
        package var left: SIMD4<Float>

        /// Whether any side has a width and a color.
        var showsBorder: Bool {
            widths.x > 0 && top.w > 0 || widths.y > 0 && right.w > 0
                || widths.z > 0 && bottom.w > 0 || widths.w > 0 && left.w > 0
        }
    }

    /// Consecutive records one draw takes.
    package struct Batch: Equatable, Sendable {
        package let program: Program
        /// Whether it replaces what it covers. It blends over that otherwise.
        package let replaces: Bool
        /// Nil while nothing in it reads an image.
        package fileprivate(set) var source: Source?
        /// Counted among the records of its kind.
        package let first: Int
        package fileprivate(set) var count: Int
    }

    /// What becomes of what an image holds in a run's area.
    package enum Load: Equatable, Sendable {
        /// Some of it stays.
        case keep
        /// All of it is drawn over.
        case discard
        case clear(SIMD4<Float>)
    }

    /// Consecutive passes that write one image, which a device can draw
    /// without letting go of it in between.
    package struct Run: Equatable, Sendable {
        package let image: FrameGraph.Resource
        /// The box around all it draws.
        package let area: RegionRect
        package let load: Load
        package let batches: Range<Int>

        /// For a device whose attachment clear cannot be confined to `area`.
        package var clearQuad: Quad? {
            guard case .clear(let color) = load else { return nil }
            return Quad(area: FrameDraws.edges(area), color: color)
        }
    }

    package private(set) var quads: [Quad] = []
    package private(set) var glyphs: [GlyphInstance] = []
    package private(set) var styled: [Styled] = []
    package private(set) var decoded: [Decoded] = []
    package private(set) var batches: [Batch] = []
    package private(set) var runs: [Run] = []
    /// Whether the next record cannot go with the last batch.
    private var needsBreak = true
    /// How the operation being drawn is drawn; kept for its storage.
    private var operation: [Draw] = []
    /// Where the background is still to be drawn. It waits for the first draw
    /// that shows it, so that none is drawn beneath what hides it.
    private var bare = Region()

    package init() {}

    /// Replace the draws with those of `graph`, which draws `plan` over
    /// `background` and serves `copies`. `paints` are the paintings the graph
    /// was made with, on an output with `scale` pixels to a point. `shown` says
    /// what shows some content; where it is nil nothing does, and nothing is
    /// drawn of it.
    package mutating func draw(
        _ graph: FrameGraph, of plan: FramePlan,
        paints: FramePaints, scale: Double,
        over background: Float4, copies: [FrameGraph.Copy] = [],
        paintings: Paintings? = nil,
        shown: (FrameComposition.Content) -> Shown?
    ) throws(Refusal) {
        quads.removeAll(keepingCapacity: true)
        glyphs.removeAll(keepingCapacity: true)
        styled.removeAll(keepingCapacity: true)
        decoded.removeAll(keepingCapacity: true)
        batches.removeAll(keepingCapacity: true)
        runs.removeAll(keepingCapacity: true)
        bare = Region()
        let ground = Self.premultiplied(background)
        var start = 0
        while start < graph.passes.count {
            let image = graph.passes[start].write.version.resource
            var end = start
            var written = Region()
            // Where nothing replaces what the image held before something is
            // blended over it, and in the holes of what is written, it stays.
            var isReplaced = true
            while end < graph.passes.count, graph.passes[end].write.version.resource == image {
                let pass = graph.passes[end]
                for read in pass.reads where read.version.resource == image {
                    precondition(read.access == .blend, "a pass samples what it draws into")
                    if isReplaced, read.region != written {
                        isReplaced = read.region.subtracting(written).isEmpty
                    }
                }
                // Clear and draw often use exactly the same repair, even
                // when it consists of many separate rectangles.
                if end == start {
                    written = pass.write.region
                } else if written != pass.write.region {
                    written.formUnion(pass.write.region)
                }
                end += 1
            }
            guard let storage = graph.storage[image] else {
                preconditionFailure("no image \(image) to draw into")
            }
            guard var area = written.bounds else {
                start = end
                continue
            }
            if isReplaced, written.rectangleCount > 1, !storage.held.isEmpty {
                let holes = Region(area).subtracting(written)
                isReplaced = holes.intersection(storage.held).isEmpty
            }
            // Only the run bounds need to move into the image's own pixels.
            area.x -= storage.bounds.x
            area.y -= storage.bounds.y
            needsBreak = true
            let first = batches.count
            var load: Load = isReplaced ? .discard : .keep
            for pass in graph.passes[start..<end] {
                switch pass.work {
                case .scene(let part):
                    try draw(
                        part, of: plan, paints: paints, scale: scale, bounds: graph.storage,
                        sampling: pass.reads.first?.version.resource, over: ground, within: area,
                        after: first, load: &load,
                        paintings: image == .retained ? paintings?.retained : paintings?.foreground,
                        shown: shown)
                case .blur(let index, let pyramid):
                    let step = pyramid.steps[index]
                    guard let read = pass.reads.first,
                        let source = graph.storage[read.version.resource]
                    else { preconditionFailure("a blur of nothing") }
                    append(
                        Self.blur(
                            taking: step, of: pyramid, from: source.bounds, into: storage.bounds),
                        by: step.isDescent ? .descend : .ascend, replaces: true,
                        source: .image(read.version.resource))
                case .spread(let step, let blur):
                    guard let read = pass.reads.first,
                        let source = graph.storage[read.version.resource]
                    else { preconditionFailure("a blur of nothing") }
                    append(
                        Self.spread(taking: step, of: blur, from: source.bounds),
                        by: step.kind == .halve ? .halve : .gaussian, replaces: true,
                        source: .image(read.version.resource))
                case .copy, .scale, .convert, .blendPointer:
                    fillBare(with: ground)
                    drawImage(of: pass, in: graph, copies: copies, over: ground, shown: shown)
                }
            }
            fillBare(with: ground)
            runs.append(Run(image: image, area: area, load: load, batches: first..<batches.count))
            start = end
        }
    }

    // MARK: - The scene

    private mutating func draw(
        _ pass: FrameComposition.Pass, of plan: FramePlan,
        paints: FramePaints, scale: Double,
        bounds: [FrameGraph.Resource: FrameGraph.Storage], sampling source: FrameGraph.Resource?,
        over ground: SIMD4<Float>, within area: RegionRect, after first: Int, load: inout Load,
        paintings: [Shown?]?,
        shown: (FrameComposition.Content) -> Shown?
    ) throws(Refusal) {
        switch pass {
        case .clear(let region):
            if load == .discard {
                load = .clear(ground)
            } else {
                bare = region
            }
        case .restore(let region):
            guard let stack = bounds[.retained]?.bounds else {
                preconditionFailure("a frame restores no stack")
            }
            let whole = PlanRect(w: Float(stack.width), h: Float(stack.height))
            var quad = Quad(color: SIMD4(repeating: 1))
            _ = Self.setImage(
                SourceMapping(source: whole, destination: PlanRect(stack)), of: stack.size,
                for: &quad)
            for rect in region.rectangles {
                quad.area = Self.edges(rect)
                append(quad, by: .quad, replaces: true, source: .image(.retained))
            }
        case .draw(let pieces):
            let start = batches.count
            let firstGlyph = glyphs.count
            // What `operation` draws.
            var drawn: (operation: Int, isFlat: Bool)?
            var label: PlacedGlyphs?
            for piece in pieces {
                if drawn?.operation != piece.operation || drawn?.isFlat != piece.isFlat {
                    drawn = (piece.operation, piece.isFlat)
                    label = nil
                    if !operation.isEmpty { operation.removeAll(keepingCapacity: true) }
                    let op = piece.command(in: plan)
                    if piece.inPlace {
                        guard case .textureQuad(let quad) = op, let handle = quad.texture,
                            let content = paints[PaintContentHandle(raw: handle.raw)]
                        else { preconditionFailure("no painting to draw in place") }
                        Self.append(
                            content, shownBy: quad, scale: scale, shown: shown, to: &operation)
                    } else {
                        try Self.append(
                            op, isFlat: piece.isFlat, index: piece.painting,
                            paintings: paintings, shown: shown, label: &label, to: &operation)
                        if label == nil, operation.isEmpty, let hidden = op.opaqueArea {
                            // The planner leaves out what an operation hides,
                            // so one that cannot be drawn shows the background
                            // there.
                            operation.append(
                                .quad(
                                    Quad(color: ground), .quad, nil, clip: hidden, opaque: hidden))
                        }
                    }
                }
                if let label {
                    if !bare.isEmpty { fillBare(with: ground) }
                    append(label, in: piece.area)
                    continue
                }
                for (index, draw) in operation.enumerated() {
                    // Under something that hides everything nothing is cleared,
                    // and a color that does is what to clear to. Where the
                    // planner leaves some of that out, something else hides it.
                    if load != .keep, batches.count == first, draw.isHiding(area) {
                        if case .quad(let quad, _, nil, clip: _, opaque: _) = draw {
                            load = .clear(quad.color)
                            operation.removeFirst(index + 1)
                            continue
                        }
                        if piece.area == area { load = .discard }
                    }
                    if !bare.isEmpty {
                        if draw.isHiding(piece.area) {
                            bare.subtract(piece.area)
                        } else {
                            fillBare(with: ground)
                        }
                    }
                    append(draw, in: piece.area)
                }
            }
            if glyphs.count > firstGlyph, batches.count - start >= 3 {
                combineLabels(from: start)
            }
        case .filter:
            preconditionFailure("a graph has a pass for each step of a filter")
        case .backdrop(let backdrop):
            guard case .backdrop(let spec) = plan.ops[backdrop.operation] else {
                preconditionFailure("no backdrop to draw")
            }
            if let blur = backdrop.filter.clear {
                guard let source, let held = bounds[source]?.bounds else {
                    preconditionFailure("a clear blur of nothing")
                }
                fillBare(with: ground)
                append(
                    Self.clear(spec, as: backdrop, by: blur, from: held),
                    by: blur.levels == 0 ? .quad : .enlarge, replaces: false,
                    source: .image(source))
                return
            }
            guard
                var quad = Self.glass(spec, as: backdrop, in: bounds[.filtered]?.range ?? .standard)
            else { preconditionFailure("a backdrop without a blur") }
            // Its middle first, which needs nothing drawn beneath it.
            let replaced = backdrop.replaces
            for rect in replaced.rectangles {
                quad.area = Self.edges(rect)
                append(quad, by: .glass, replaces: true, source: .image(.filtered))
            }
            bare = bare.subtracting(replaced)
            let rim = backdrop.draws.subtracting(replaced)
            if !rim.isEmpty { fillBare(with: ground) }
            for rect in rim.rectangles {
                quad.area = Self.edges(rect)
                append(quad, by: .glass, replaces: false, source: .image(.filtered))
            }
        }
    }

    /// `step` of a blur, drawn into an image that holds the pixels `target` of
    /// its size and sampling one that holds the pixels `source` of the other.
    package static func blur(
        taking step: DualKawase.Step, of pyramid: DualKawase.Pyramid, from source: RegionRect,
        into target: RegionRect
    ) -> Quad {
        let ratio = pyramid.ratio(of: step)
        let writes = step.writes
        var quad = Quad(color: SIMD4())
        quad.area = edges(
            RegionRect(
                x: writes.x - target.x, y: writes.y - target.y, width: writes.width,
                height: writes.height))
        quad.edges = SIMD4(lowHalf: pyramid.reach(of: step), highHalf: SIMD2())
        quad.column = SIMD4(ratio.x, 0, Float(target.x) * ratio.x - Float(source.x), 0)
        quad.row = SIMD4(0, ratio.y, Float(target.y) * ratio.y - Float(source.y), 0)
        // The image holds all that the samples blend. Where it ends sooner,
        // the source does, whose outermost pixels go on.
        quad.texels = SIMD4(0.5, 0.5, Float(source.width) - 0.5, Float(source.height) - 0.5)
        quad.features = .image
        return quad
    }

    /// The last step of `backdrop`'s blur, with the look of `spec`, over all
    /// that it writes; any part of that looks the same drawn alone. It is drawn
    /// into an image that begins where the output does, and samples one of the
    /// output's half size. Nil for a clear blur.
    package static func glass(
        _ spec: ExecSpec, as backdrop: FrameComposition.Backdrop, in range: ContentRange
    ) -> Quad? {
        guard let kawase = backdrop.filter.blur else { return nil }
        let pyramid = kawase.finish(
            writing: backdrop.filter.writes, width: backdrop.output.width,
            height: backdrop.output.height)
        var quad = blur(
            taking: pyramid.steps[0], of: pyramid, from: pyramid.grids[1], into: pyramid.grids[0])
        if range == .standard { quad.features.insert(.limited) }
        setMask(spec.shape, of: &quad)
        let tint = spec.tintRgba
        quad.color = premultiplied((tint.0, tint.1, tint.2, tint.3 * unit(spec.tintBlend)))
        quad.edges.z = spec.saturation
        quad.edges.w = unit(spec.alpha)
        quad.row.w = spec.noise
        return quad
    }

    /// `step` of the clear `blur`, drawn into an image that holds the pixels it
    /// writes and sampling one that holds the pixels `source`.
    private static func spread(
        taking step: GaussianBlur.Step, of blur: GaussianBlur, from source: RegionRect
    ) -> Quad {
        let writes = step.writes
        let halves = step.kind == .halve
        var quad = Quad(color: SIMD4())
        quad.area = edges(RegionRect(x: 0, y: 0, width: writes.width, height: writes.height))
        setSamples(
            of: source, asManyAs: halves ? 2 : 1, from: (writes.x, writes.y), for: &quad)
        if halves {
            // There the filter weighs the nearer of two pixels three to one.
            quad.edges = SIMD4(0.75, 0.75, 0, 0)
            return quad
        }
        let samples = blur.samples
        func pair(_ index: Int) -> SIMD2<Float> {
            samples.pairs.indices.contains(index) ? samples.pairs[index] : SIMD2()
        }
        precondition(samples.pairs.count <= 7, "a record has no room for the samples")
        quad.row.w = samples.center
        quad.edges = SIMD4(
            lowHalf: step.kind == .alongRows ? SIMD2(1, 0) : SIMD2(0, 1), highHalf: pair(0))
        quad.mask = SIMD4(lowHalf: pair(1), highHalf: pair(2))
        quad.radii = SIMD4(lowHalf: pair(3), highHalf: pair(4))
        quad.color = SIMD4(lowHalf: pair(5), highHalf: pair(6))
        return quad
    }

    /// The last step of `backdrop`'s clear `blur`, over all that it writes. It
    /// is drawn into an image that begins where the output does, and samples
    /// one that holds the pixels `source` of the smallest size.
    private static func clear(
        _ spec: ExecSpec, as backdrop: FrameComposition.Backdrop, by blur: GaussianBlur,
        from source: RegionRect
    ) -> Quad {
        var quad = Quad(color: SIMD4(repeating: unit(spec.alpha)))
        quad.area = edges(backdrop.filter.writes)
        setSamples(of: source, asManyAs: 1 / Float(1 << blur.levels), from: (0, 0), for: &quad)
        if blur.levels == 0 { quad.features.insert(.exact) }
        setMask(spec.shape, of: &quad)
        return quad
    }

    /// Have `quad` sample an image that holds the pixels `source` of its size,
    /// `count` of which lie along a pixel that is drawn. The image drawn into
    /// holds pixels from `origin` on.
    private static func setSamples(
        of source: RegionRect, asManyAs count: Float, from origin: (x: Int32, y: Int32),
        for quad: inout Quad
    ) {
        quad.column = SIMD4(count, 0, Float(origin.x) * count - Float(source.x), 0)
        quad.row = SIMD4(0, count, Float(origin.y) * count - Float(source.y), 0)
        quad.texels = SIMD4(0.5, 0.5, Float(source.width) - 0.5, Float(source.height) - 0.5)
        quad.features = .image
    }
    /// Glyphs always blend, never hide a background, and require no
    /// decomposition. Keep their placement across all repair fragments.
    private struct PlacedGlyphs {
        let run: GlyphRun
        let origin: SIMD2<Int32>
        let clip: RegionRect
    }

    /// How one operation, a tile of what it shows or one command of a painting
    /// is drawn wherever it shows.
    enum Draw {
        /// `clip` holds the pixels to stop at. `opaque` holds those it covers
        /// with nothing showing through.
        case quad(Quad, Program, Source?, clip: RegionRect?, opaque: RegionRect?)
        case decoded(Decoded, Source, clip: RegionRect?, opaque: RegionRect?)
        case styled(Styled, opaque: RegionRect?)

        /// Whether nothing beneath shows in any pixel of `area`.
        func isHiding(_ area: RegionRect) -> Bool {
            switch self {
            case .quad(_, _, _, clip: _, let opaque), .decoded(_, _, clip: _, let opaque),
                .styled(_, let opaque):
                opaque?.intersection(area) == area
            }
        }

        /// The part of `area` it draws.
        func clipped(to area: RegionRect) -> RegionRect? {
            switch self {
            case .quad(_, _, _, let clip?, opaque: _), .decoded(_, _, let clip?, opaque: _):
                clip.intersection(area)
            case .quad, .decoded, .styled: area
            }
        }

        /// The middle of `area`, which neither a mask nor a border reaches, and
        /// how to draw that without them: not at all where a border surrounds
        /// nothing. Nil where there is neither, or too few pixels are left to
        /// draw them apart.
        func middle(of area: RegionRect) -> (area: RegionRect, draw: Draw?)? {
            func middle(inside edges: SIMD4<Float>, _ radii: SIMD4<Float>) -> RegionRect? {
                let rect = PlanRect(
                    x: edges.x, y: edges.y, w: edges.z - edges.x, h: edges.w - edges.y)
                let middle = RRectMask(rect: rect, radii: (radii.x, radii.y, radii.z, radii.w))
                    .middle(of: PlanRect(area))?.inwardRect
                return middle.flatMap { $0.isWorthHiding ? $0 : nil }
            }
            func unmasked(_ quad: Quad) -> (area: RegionRect, quad: Quad)? {
                guard quad.features.contains(.mask),
                    let area = middle(inside: quad.mask, quad.radii)
                else { return nil }
                var quad = quad
                quad.features.remove(.mask)
                (quad.mask, quad.radii) = (SIMD4(), SIMD4())
                return (area, quad)
            }
            switch self {
            case .quad(let quad, let program, let source, let clip, let opaque):
                return unmasked(quad).map {
                    ($0.area, .quad($0.quad, program, source, clip: clip, opaque: opaque))
                }
            case .decoded(var record, let source, let clip, let opaque):
                return unmasked(record.quad).map {
                    record.quad = $0.quad
                    return ($0.area, .decoded(record, source, clip: clip, opaque: opaque))
                }
            case .styled(let style, let opaque):
                // Within the border the corners are rounded less.
                let widths = style.widths
                let inside = style.rect + SIMD4(widths.w, widths.x, -widths.y, -widths.z)
                guard let area = middle(inside: inside, style.radii) else { return nil }
                guard style.background.w > 0 else { return (area, nil) }
                return (
                    area,
                    .quad(Quad(color: style.background), .quad, nil, clip: nil, opaque: opaque)
                )
            }
        }
    }

    /// Append how `op` is drawn: nothing when there is no image of what it
    /// shows. Where `isFlat`, it is one color.
    private static func append(
        _ op: PlanOp, isFlat: Bool, index: Int32, paintings: [Shown?]?,
        shown: (FrameComposition.Content) -> Shown?,
        label: inout PlacedGlyphs?,
        to draws: inout [Draw]
    ) throws(Refusal) {
        switch op {
        case .fillQuad(let fill):
            var quad = Quad(color: premultiplied(fill.color))
            setEdges(fill.dst, of: &quad)
            setMask(fill.maskRRect, of: &quad)
            let opaque = try opaqueArea(
                of: op, replacing: fill.blendMode == .src, by: quad, isOpaque: fill.color.3 == 1)
            draws.append(.quad(quad, .quad, nil, clip: nil, opaque: opaque))
        case .textureQuad(let texture):
            guard let handle = texture.texture else { return }
            let content = FrameComposition.Content.texture(
                PlanTextureReference(role: texture.role, handle: handle))
            let selected =
                if index >= 0, let paintings { paintings[Int(index)] } else { shown(content) }
            guard let shown = selected else { return }
            let size = shown.size
            let (mapping, isCut) = texture.placing(
                width: size.width, height: size.height, anchor: shown.anchor)
            var clip = isCut ? texture.dst.centeredRect : nil
            if shown.anchor != nil, let ink = mapping.destination.centeredRect {
                clip = clip?.intersection(ink)
            }
            if isCut, clip == nil { return }
            if let run = shown.glyphRun {
                guard let whole = mapping.destination.exactPixels,
                    whole.width == size.width, whole.height == size.height
                else { preconditionFailure("glyphs require a one-to-one mapping") }
                guard let visible = whole.intersection(clip ?? whole) else { return }
                label = PlacedGlyphs(run: run, origin: SIMD2(whole.x, whole.y), clip: visible)
                return
            }
            /// Draw the part of the content that an image of `size` holds.
            func append(
                _ mapping: SourceMapping, of size: ImageSize, tile: Int, clip: RegionRect?,
                edges: PlanRect
            ) throws(Refusal) {
                var quad = Quad(color: SIMD4(repeating: unit(texture.alpha)))
                guard let shrinks = setImage(mapping, of: size, for: &quad) else { return }
                var source = Source.content(content, tile: tile)
                if let place = shown.place {
                    // The texels to stay within are the painting's own, so
                    // nothing beside it on the page is ever read.
                    let (x, y) = (Float(place.x), Float(place.y))
                    quad.texels += SIMD4(x, y, x, y)
                    quad.column.z += x
                    quad.row.z += y
                    source = .page(place.page)
                }
                // A tile's own edges can be whole even when the painting's
                // outer edges are fractional.
                if !shown.tiles.isEmpty || !quad.features.contains(.exact) {
                    setEdges(edges, of: &quad)
                }
                setMask(texture.maskRRect, of: &quad)
                var opaque = try opaqueArea(
                    of: op, replacing: texture.blendMode == .src, by: quad, isOpaque: false)
                if let clip { opaque = opaque?.intersection(clip) }
                if let decoding = shown.decoding {
                    let record = Decoded(quad: quad, decoding: decoding)
                    draws.append(.decoded(record, source, clip: clip, opaque: opaque))
                    return
                }
                draws.append(
                    .quad(
                        quad, shrinks && texture.role == .content ? .shrunk : .quad, source,
                        clip: clip, opaque: opaque))
            }
            guard !shown.tiles.isEmpty else {
                try append(mapping, of: size, tile: 0, clip: clip, edges: mapping.destination)
                return
            }
            let whole = mapping.destination
            for (index, tile) in shown.tiles.enumerated() {
                let (held, cut) = tile.placed(
                    over: whole, width: size.width, height: size.height)
                guard let area = cut.centeredRect,
                    let clip = clip.map({ $0.intersection(area) }) ?? area
                else { continue }
                try append(
                    SourceMapping(source: nil, destination: held), of: tile.held.size,
                    tile: index, clip: clip, edges: whole)
            }
        case .shadowQuad(let shadow):
            let color = shadow.color
            var quad = Quad(
                color: premultiplied((color.0, color.1, color.2, color.3 * shadow.alpha)))
            guard !isFlat else {
                draws.append(.quad(quad, .quad, nil, clip: nil, opaque: nil))
                return
            }
            let deviation = shadow.deviation
            quad.edges = edges(shadow.shape)
            quad.radii = fitted(
                shadow.cornerRadii,
                to: PlanRect(
                    w: shadow.shape.w / shadow.scale.x, h: shadow.shape.h / shadow.scale.y))
            quad.texels = SIMD4(lowHalf: 1 / deviation, highHalf: shadow.scale / deviation)
            draws.append(.quad(quad, .shadow, nil, clip: nil, opaque: nil))
        case .visualStyle(let style):
            guard style.dst.w > 0, style.dst.h > 0, style.alpha > 0 else { return }
            func faded(_ color: Float4) -> SIMD4<Float> {
                premultiplied((color.0, color.1, color.2, color.3 * style.alpha))
            }
            let widths = style.borderWidths
            let rect = style.dst
            let styled = Styled(
                rect: edges(rect), radii: fitted(style.cornerRadii, to: rect),
                widths: SIMD4(
                    min(max(widths.0, 0), rect.h), min(max(widths.1, 0), rect.w),
                    min(max(widths.2, 0), rect.h), min(max(widths.3, 0), rect.w)),
                background: faded(style.backgroundColor),
                top: faded(style.borderTopColor), right: faded(style.borderRightColor),
                bottom: faded(style.borderBottomColor), left: faded(style.borderLeftColor))
            guard !styled.showsBorder else {
                draws.append(.styled(styled, opaque: op.opaqueArea))
                return
            }
            // Most backgrounds have no border, and some fill the display. Those
            // of a window can lie beneath all it shows, so none of them pays
            // for what a border takes.
            guard styled.background.w > 0 else { return }
            var quad = Quad(color: styled.background)
            if styled.radii == SIMD4() {
                setEdges(rect, of: &quad)
            } else {
                setMask(RRectMask(rect: rect, radii: style.cornerRadii), of: &quad)
            }
            draws.append(.quad(quad, .quad, nil, clip: nil, opaque: op.opaqueArea))
        case .backdrop: preconditionFailure("a backdrop has a pass of its own")
        }
    }

    /// The pixels where `quad`, which draws `op`, takes nothing from what lies
    /// beneath: those it hides, or all of them where it is to replace them.
    private static func opaqueArea(
        of op: PlanOp, replacing: Bool, by quad: Quad, isOpaque: Bool
    ) throws(Refusal) -> RegionRect? {
        guard replacing, !isOpaque else { return op.opaqueArea }
        guard quad.features.isDisjoint(with: [.edges, .mask]) else { throw .partialReplacement }
        return op.footprint
    }

    // MARK: - From the composition on

    /// Draw a pass that takes one image into another, or `ground` where there
    /// is no image to take.
    private mutating func drawImage(
        of pass: FrameGraph.Pass, in graph: FrameGraph, copies: [FrameGraph.Copy],
        over ground: SIMD4<Float>, shown: (FrameComposition.Content) -> Shown?
    ) {
        let image = pass.write.version.resource
        guard let target = graph.storage[image]?.bounds else {
            preconditionFailure("no image \(image) to draw into")
        }
        let blends = pass.work == .blendPointer
        let source: Source
        let extent: ImageSize
        var decoding: ColorDecoding?
        /// The output's pixels the source shows, all told.
        let whole: RegionRect
        if let read = pass.reads.first(where: { $0.access == .sample }) {
            guard let bounds = graph.storage[read.version.resource]?.bounds else {
                preconditionFailure("no image \(read.version.resource) to read")
            }
            source = .image(read.version.resource)
            extent = bounds.size
            whole = bounds
        } else if let content = pass.contents.first {
            guard let shown = shown(content), shown.size.width > 0, shown.size.height > 0 else {
                return fill(pass.write.region, with: ground)
            }
            let size = shown.size
            decoding = shown.decoding
            source = .content(content)
            extent = size
            whole = RegionRect(x: 0, y: 0, width: size.width, height: size.height)
        } else {
            preconditionFailure("\(pass.work) reads nothing")
        }
        // Where the output's pixels lie in the image drawn into.
        var origin = SIMD2(Float(target.x), Float(target.y))
        var scale = SIMD2<Float>(1, 1)
        /// The output's pixels to take. A scaled copy filters between those it
        /// shows, and reads none beside them.
        var taken = whole
        if case .copy(let id) = image {
            guard let copy = copies.first(where: { $0.id == id }) else {
                preconditionFailure("no copy \(id)")
            }
            origin = SIMD2(Float(copy.source.x), Float(copy.source.y))
            scale = SIMD2(
                Float(copy.width) / Float(copy.source.width),
                Float(copy.height) / Float(copy.source.height))
            if !blends { taken = copy.source }
        }
        let destination = PlanRect(
            x: (Float(taken.x) - origin.x) * scale.x, y: (Float(taken.y) - origin.y) * scale.y,
            w: Float(taken.width) * scale.x, h: Float(taken.height) * scale.y)
        let held = PlanRect(
            x: Float(taken.x - whole.x), y: Float(taken.y - whole.y), w: Float(taken.width),
            h: Float(taken.height))
        var quad = Quad(color: SIMD4(repeating: 1))
        _ = Self.setImage(
            SourceMapping(source: held, destination: destination), of: extent, for: &quad)
        if blends { Self.setEdges(destination, of: &quad) }
        for rect in pass.write.region.translated(x: -target.x, y: -target.y).rectangles {
            quad.area = Self.edges(rect)
            if let decoding {
                append(
                    Decoded(quad: quad, decoding: decoding), replaces: !blends, source: source)
            } else {
                append(
                    quad, by: pass.work == .convert ? .convert : .quad, replaces: !blends,
                    source: source)
            }
        }
    }

    // MARK: - Records

    /// Draw the background where it is still to be drawn.
    private mutating func fillBare(with ground: SIMD4<Float>) {
        guard !bare.isEmpty else { return }
        fill(bare, with: ground)
        bare = Region()
    }

    private mutating func fill(_ region: Region, with color: SIMD4<Float>) {
        for rect in region.rectangles { fill(rect, with: color) }
    }

    /// Have every pixel of `area` be `color`.
    private mutating func fill(_ area: RegionRect, with color: SIMD4<Float>) {
        append(
            Quad(area: Self.edges(area), color: color), by: area.isWorthHiding ? .fill : .quad,
            replaces: true, source: nil)
    }

    /// Append the part of `draw` in `area`. Each pixel pays for the mask or the
    /// border it is tested against, and blends where any of its record does. So
    /// the middle of a large rounded or bordered rectangle is drawn as the plain
    /// one it is.
    private mutating func append(_ draw: Draw, in area: RegionRect) {
        guard let area = draw.clipped(to: area) else { return }
        guard let (middle, plain) = draw.middle(of: area) else {
            return append(draw, over: area)
        }
        if let plain { append(plain, over: middle) }
        for rect in Region(area).subtracting(Region(middle)).rectangles {
            append(draw, over: rect)
        }
    }

    private mutating func append(_ label: PlacedGlyphs, in piece: RegionRect) {
        guard let area = label.clip.intersection(piece) else { return }
        let origin = label.origin
        let run = label.run
        // Clip once in the run's coordinates. Every visible glyph blends
        // from the same page, so they join the batch together, in order.
        let local = RegionRect(
            x: area.x - origin.x, y: area.y - origin.y, width: area.width, height: area.height)
        let first = glyphs.count
        for glyph in run.glyphs {
            guard let part = glyph.area.intersection(local) else { continue }
            glyphs.append(
                GlyphInstance(
                    origin: SIMD2(part.x + origin.x, part.y + origin.y),
                    atlas: SIMD4(
                        UInt16(part.x + glyph.dx), UInt16(part.y + glyph.dy),
                        UInt16(part.width), UInt16(part.height))))
        }
        if first < glyphs.count {
            join(
                .glyph, replaces: false, source: .glyphs(run.page), at: first,
                count: glyphs.count - first)
        }
    }

    private mutating func append(_ draw: Draw, over area: RegionRect) {
        switch draw {
        case .quad(var quad, let program, let source, clip: _, opaque: _):
            let isHiding = draw.isHiding(area)
            if isHiding, source == nil { return fill(area, with: quad.color) }
            quad.area = Self.edges(area)
            append(quad, by: program, replaces: isHiding, source: source)
        case .decoded(var record, let source, clip: _, opaque: _):
            record.quad.area = Self.edges(area)
            append(record, replaces: draw.isHiding(area), source: source)
        case .styled(var record, opaque: _):
            record.area = Self.edges(area)
            join(.styled, replaces: draw.isHiding(area), source: nil, at: styled.count)
            styled.append(record)
        }
    }

    private mutating func append(
        _ quad: Quad, by program: Program, replaces: Bool, source: Source?
    ) {
        join(program, replaces: replaces, source: source, at: quads.count)
        quads.append(quad)
    }

    private mutating func append(_ record: Decoded, replaces: Bool, source: Source) {
        join(.decoded, replaces: replaces, source: source, at: decoded.count)
        decoded.append(record)
    }

    /// Move earlier ink past disjoint solids to the next label on its page.
    /// Only batch descriptors move. Each record stream stays in painter's order.
    private mutating func combineLabels(from start: Int) {
        var previous: Int?
        var end = start
        for read in start..<batches.count {
            let batch = batches[read]
            if batch.program == .glyph {
                if let index = previous, batches[index].source == batch.source,
                    canDelay(batches[index], past: (index + 1)..<end)
                {
                    var ink = batches[index]
                    ink.count += batch.count
                    var next = index
                    for i in (index + 1)..<end {
                        let solid = batches[i]
                        if next > start, batches[next - 1].program == solid.program,
                            batches[next - 1].replaces == solid.replaces
                        {
                            batches[next - 1].count += solid.count
                        } else {
                            batches[next] = solid
                            next += 1
                        }
                    }
                    batches[next] = ink
                    previous = next
                    end = next + 1
                    continue
                }
                previous = end
            }
            if read != end { batches[end] = batch }
            end += 1
        }
        batches.removeLast(batches.count - end)
    }

    /// Bound the search even for long paragraphs and fragmented repairs.
    private func canDelay(_ ink: Batch, past range: Range<Int>) -> Bool {
        guard range.count <= 4, ink.count <= 96 else { return false }
        var remaining = 8
        for i in range {
            let batch = batches[i]
            guard batch.source == nil, batch.program == .quad || batch.program == .fill,
                batch.count <= remaining
            else { return false }
            remaining -= batch.count
            for q in batch.first..<(batch.first + batch.count) {
                let area = quads[q].area
                for g in ink.first..<(ink.first + ink.count) {
                    let glyph = glyphs[g]
                    let x = Float(glyph.origin.x)
                    let y = Float(glyph.origin.y)
                    if x < area.z, y < area.w, x + Float(glyph.atlas.z) > area.x,
                        y + Float(glyph.atlas.w) > area.y
                    {
                        return false
                    }
                }
            }
        }
        return true
    }

    /// Count consecutive records starting at `index` of their kind in the last
    /// batch if one draw can take both, and in a new one otherwise. Order
    /// stays, whichever images repeat. A color reads no image, so it goes with
    /// any.
    private mutating func join(
        _ program: Program, replaces: Bool, source: Source?, at index: Int, count: Int = 1
    ) {
        if !needsBreak, let last = batches.last, last.program == program,
            last.replaces == replaces,
            last.source == source || last.source == nil || source == nil
        {
            batches[batches.count - 1].source = last.source ?? source
            batches[batches.count - 1].count += count
        } else {
            batches.append(
                Batch(
                    program: program, replaces: replaces, source: source, first: index, count: count
                ))
        }
        needsBreak = false
    }

    /// Read `size` pixels of image as `mapping` lays them. Returns whether that
    /// shrinks them by more than a pixel, or nil when nothing of them shows.
    static func setImage(
        _ mapping: SourceMapping, of size: ImageSize, for quad: inout Quad
    ) -> Bool? {
        let whole = PlanRect(w: Float(size.width), h: Float(size.height))
        let source = mapping.source ?? whole
        let shown = mapping.destination
        guard source.w > 0, source.h > 0, shown.w > 0, shown.h > 0 else { return nil }
        // A painting usually shows all its pixels one for one. Its texel
        // coordinates are a translation, including when a repair cuts it.
        if mapping.source == nil, mapping.transform == .none,
            shown.w == whole.w, shown.h == whole.h, shown.exactPixels != nil
        {
            quad.column = SIMD4(1, 0, -shown.x, 0)
            quad.row = SIMD4(0, 1, -shown.y, 0)
            quad.texels = SIMD4(0.5, 0.5, whole.w - 0.5, whole.h - 0.5)
            quad.features = [.image, .exact]
            return false
        }
        // Where the destination's corners lie in the source, each taken as a
        // unit square. Between them it is linear.
        let transform = mapping.transform
        func corner(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
            transform.apply(x: x, y: y, width: 1, height: 1)
        }
        let origin = corner(0, 0)
        let right = corner(1, 0)
        let down = corner(0, 1)
        func line(
            _ start: Double, _ x: Double, _ y: Double, from: Float, over length: Float
        ) -> SIMD4<Float> {
            let perX = (x - start) * Double(length) / Double(shown.w)
            let perY = (y - start) * Double(length) / Double(shown.h)
            let offset = perX * Double(shown.x) + perY * Double(shown.y)
            let at = Double(from) + start * Double(length) - offset
            return SIMD4(Float(perX), Float(perY), Float(at), 0)
        }
        quad.column = line(origin.x, right.x, down.x, from: source.x, over: source.w)
        quad.row = line(origin.y, right.y, down.y, from: source.y, over: source.h)
        quad.texels = texels(source, in: size)
        let stored =
            transform.swapsAxes ? SIMD2(shown.h, shown.w) : SIMD2(shown.w, shown.h)
        let isExact =
            source.exactPixels != nil && shown.exactPixels != nil
            && stored == SIMD2(source.w, source.h)
        quad.features = isExact ? [.image, .exact] : .image
        return source.w - stored.x > 1 || source.h - stored.y > 1
    }

    static func setEdges(_ rect: PlanRect, of quad: inout Quad) {
        guard rect.exactPixels == nil else { return }
        quad.edges = edges(rect)
        quad.features.insert(.edges)
    }

    static func setMask(_ mask: RRectMask?, of quad: inout Quad) {
        guard let mask else { return }
        quad.mask = edges(mask.rect)
        quad.radii = fitted(mask.radii, to: mask.rect)
        quad.features.insert(.mask)
    }

    private static func setMask(_ shape: EffectShape, of quad: inout Quad) {
        let (rect, radii): (Float4, Float4) =
            switch shape {
            case .rect(let rect): (rect, (0, 0, 0, 0))
            case .rrect(let rect, let radii): (rect, radii)
            }
        setMask(
            RRectMask(rect: PlanRect(x: rect.0, y: rect.1, w: rect.2, h: rect.3), radii: radii),
            of: &quad)
    }

    // MARK: - Values

    static func unit(_ value: Float) -> Float { min(max(value, 0), 1) }

    static func premultiplied(_ color: Float4) -> SIMD4<Float> {
        let alpha = unit(color.3)
        return SIMD4(color.0 * alpha, color.1 * alpha, color.2 * alpha, alpha)
    }

    static func edges(_ rect: PlanRect) -> SIMD4<Float> {
        SIMD4(rect.x, rect.y, rect.x + rect.w, rect.y + rect.h)
    }

    /// `rect` as the area of a quad.
    package static func edges(_ rect: RegionRect) -> SIMD4<Float> { edges(PlanRect(rect)) }

    /// The centers of the outermost pixels of `source` that an image of `size`
    /// has. A source narrower than a pixel has only its own center.
    static func texels(_ source: PlanRect, in size: ImageSize) -> SIMD4<Float> {
        let left = max(source.x, 0)
        let top = max(source.y, 0)
        let right = min(source.x + source.w, Float(size.width))
        let bottom = min(source.y + source.h, Float(size.height))
        let x = min(0.5, (right - left) / 2)
        let y = min(0.5, (bottom - top) / 2)
        return SIMD4(left + x, top + y, right - x, bottom - y)
    }

    /// `radii` scaled down together until those of no side overlap.
    private static func fitted(_ radii: Float4, to rect: PlanRect) -> SIMD4<Float> {
        let corners = SIMD4(max(radii.0, 0), max(radii.1, 0), max(radii.2, 0), max(radii.3, 0))
        var scale: Float = 1
        for (length, sum) in [
            (rect.w, corners.x + corners.y), (rect.w, corners.w + corners.z),
            (rect.h, corners.x + corners.w), (rect.h, corners.y + corners.z),
        ] where sum > length {
            scale = min(scale, max(length, 0) / sum)
        }
        return corners * scale
    }
}

extension RegionRect {
    fileprivate var size: FrameDraws.ImageSize { .init(width: width, height: height) }
}
