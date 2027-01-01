import BitmeadowGraphics
import BitmeadowRendering
@testable import RenderModel
import Testing

@testable import FrameExecution

/// A device that draws symbols in place of colors. A pixel's symbol follows
/// from everything drawn into it that still shows, in order, so two pixels
/// agree only where the same was drawn. Nothing rounds and nothing is close
/// enough.
///
/// It runs frames through the same stores and graph as a renderer. Like a GPU
/// it draws a recording only once that is submitted, and a new image holds
/// noise until then. `redraw` draws a scene with nothing decided about it.
@MainActor final class SymbolicDevice {
    typealias Image = FrameBench.Image

    /// What an operation samples.
    private enum Source {
        case none
        /// The pixels of an image that lie in the rectangle.
        case image(Image, RegionRect)
        /// A painting's commands, drawn where they show.
        case commands(PaintContentStore.Content)

        /// All of `image`.
        static func image(_ image: Image) -> Source {
            .image(
                image,
                RegionRect(x: 0, y: 0, width: image.format.width, height: image.format.height))
        }
    }

    /// What a composition samples, found before any of it is drawn.
    private struct Sources {
        var clients: [PlanTextureReference: Image] = [:]
        var paintings: [PlanTextureReference: Source] = [:]
        var commands: FramePaints = [:]
    }

    private struct Made {
        weak var image: Image?
        let bytes: UInt64
    }

    static let output: UInt64 = 1
    private static let background: UInt64 = 7

    let bench: FrameBench
    /// The display's images, one of which each frame is drawn into.
    private(set) var targets: [Image] = []
    private var history = FinalPassHistory()
    /// What each client's surface shows.
    private(set) var clients: [UInt64: Image] = [:]
    /// The clients whose content still waits for its producer.
    var pendingAcquires: Set<UInt64> = []
    /// Something the stationary stack samples cannot be had at first, though
    /// the frame finds it when it asks again.
    var lacksStack = false
    /// Other programs hold all of the device's memory: it makes no image.
    var isFull = false

    /// How many paintings were given a place on a page.
    private(set) var paintedOnPages = 0

    /// What the recording being made draws, in order.
    private var recording: [() -> Void] = []
    /// How much of that draws paintings, which comes first.
    private var painted = 0
    /// Recordings the device has yet to finish, which keep every image they
    /// read or draw.
    private var unfinished: [(serial: UInt64, work: [() -> Void])] = []
    private var made: [Made] = []
    private var noise: UInt64 = 0

    init(_ bench: FrameBench) {
        self.bench = bench
        renewTargets()
    }

    var bounds: RegionRect { RegionRect(x: 0, y: 0, width: side, height: side) }
    private var side: Int32 {
        Int32(bench.admission.target(outputID: Self.output)!.pixelSize.width)
    }

    /// The bytes of the images that exist: those the stores hold, and those a
    /// recording still reads.
    func existingBytes() -> UInt64 {
        made.removeAll { $0.image == nil }
        return made.reduce(0) { $0 + $1.bytes }
    }

    // MARK: - Clients

    /// `client` commits `symbols`, of `width` a row.
    func commit(_ client: UInt64, _ symbols: [UInt64], width: Int32) {
        let image = Image(
            CompositionFormat(
                width: width, height: Int32(symbols.count) / width, range: .standard))
        image.symbols = symbols
        clients[client] = image
        bench.content.clients[client, default: 0] += 1
    }

    // MARK: - Frames

    /// Record `frame` into the display's image `slot`, as `FrameDriver` does.
    /// Nil when no room is left for it, with nothing recorded.
    func record(_ frame: PreparedFrame, slot: Int) throws -> FrameDrawing<Image>? {
        let stores = bench.content.stores
        let target = targets[slot]
        guard
            var drawing = stores.begin(
                frame, into: history.target(for: target),
                hasPendingAcquire: { pendingAcquires.contains($0) }, make: { make($0) })
        else {
            discard()
            return nil
        }
        var stack = Sources()
        if let work = drawing.scene.group {
            if !lacksStack, let found = resolve(work.materialize, of: frame) {
                stack = found
            } else {
                stores.replay(&drawing)
            }
        }
        guard let sources = resolve(drawing.scene.composition, of: frame) else {
            discard()
            return nil
        }
        painted = recording.count
        let graph = drawing.graph(of: frame, target: bounds)
        #expect(graph.violation == nil)
        #expect(
            drawing.scene.composition.violation(in: frame.plan, paints: frame.content.paints)
                == nil)
        #expect(
            drawing.scene.group?.materialize.violation(
                in: frame.plan, paints: frame.content.paints) == nil)
        // What the steps of the clear blurs draw.
        var levels: [FrameGraph.Resource: Image] = [:]
        /// What a step of a blur samples.
        func source(of pass: FrameGraph.Pass) -> Image? {
            switch pass.reads.first?.version.resource {
            case .composition: drawing.composition
            case .retained: drawing.retained
            case let level?: levels[level]
            case nil: nil
            }
        }
        for pass in graph.passes {
            let region = pass.write.region
            if case .blur(let step, of: let pyramid) = pass.work {
                // The first step stands for all: it takes in everything that
                // the others end in, which nothing changes between.
                guard step == 0 else { continue }
                let scene = try #require(source(of: pass))
                let filtered = try #require(drawing.filtered)
                let area = pyramid.steps[pyramid.steps.count - 1].writes
                recording.append {
                    Self.filter(area, by: pyramid.blur, from: scene, into: filtered)
                }
                continue
            }
            switch (pass.work, pass.write.version.resource) {
            case (.scene(let part), .retained):
                draw(
                    part, of: frame.plan, into: try #require(drawing.retained), from: stack,
                    filtered: drawing.filtered, spread: source(of: pass))
            case (.scene(let part), .composition):
                draw(
                    part, of: frame.plan, into: try #require(drawing.composition), from: sources,
                    over: drawing.retained, filtered: drawing.filtered, spread: source(of: pass))
            case (.scene(let part), .target):
                draw(part, of: frame.plan, into: target, from: sources)
            case (.copy, .target), (.convert, .target):
                let composition = try #require(drawing.composition)
                let converts = pass.work == .convert
                recording.append {
                    for index in Self.indices(of: region, in: target) {
                        let symbol = composition.symbols[index]
                        target.symbols[index] = converts ? Self.converted(symbol) : symbol
                    }
                }
            case (.spread(let step, of: _), .level):
                let from = try #require(pass.reads.first).version.resource
                let source = try #require(source(of: pass))
                let held = try #require(graph.storage[from]).bounds
                let level = level(of: step)
                levels[pass.write.version.resource] = level
                recording.append { Self.spread(step, from: source, holding: held, into: level) }
            default: Issue.record("no pass does \(pass.work) into \(pass.write.version.resource)")
            }
        }
        stores.drew(drawing)
        return drawing
    }

    /// Submit what was recorded for `frame`, which its display then answers.
    func show(
        _ frame: PreparedFrame, _ drawing: FrameDrawing<Image>, _ ending: FrameEnding = .accepted
    ) {
        for draw in recording { draw() }
        let offered = bench.offer(frame, drawing: drawing)
        unfinished.append((offered.offer.serial, recording))
        recording = []
        release(offered.dropped)
        bench.answer(offered.offer, ending)
    }

    /// What was recorded is never drawn.
    func discard() {
        recording = []
        bench.discardRecording()
    }

    /// The paintings that were recorded are submitted by themselves, and the
    /// frame that was to show them never is.
    func discardAllButPaintings() {
        let paintings = Array(recording.prefix(painted))
        for draw in paintings { draw() }
        unfinished.append((bench.submitPaintings(), paintings))
        recording = []
    }

    /// The device finishes what it was given but for the last `count`
    /// submissions.
    func finish(allBut count: Int = 0) {
        unfinished.removeFirst(max(unfinished.count - count, 0))
        bench.finishWork(through: unfinished.first.map { $0.serial - 1 })
    }

    /// Let go of what is cached to draw `layers`, which the scene dropped.
    func release(_ layers: Set<UInt64>) {
        for id in layers { bench.content.stores.releasePaintings(ofLayer: id) }
    }

    /// The context is lost, with everything drawn in it.
    func lose() {
        unfinished = []
        recording = []
        bench.content.loseContext()
        bench.admission.contextChanged()
        renewTargets()
    }

    private func renewTargets() {
        history = FinalPassHistory()
        let format = CompositionFormat(width: side, height: side, range: .standard)
        targets = (0..<3).map { _ in filled(Image(format)) }
    }

    /// An image within the bound on memory, which `draw` records the drawing
    /// of.
    private func make(
        _ format: CompositionFormat, draw: (Image) -> Void = { _ in }
    ) -> MadeImage<Image> {
        if isFull { return .unavailable }
        let image = filled(Image(format))
        made.append(Made(image: image, bytes: format.bytes))
        draw(image)
        return .made(image)
    }

    /// Noise no other image holds, so that nothing drawn matches it.
    private func filled(_ image: Image) -> Image {
        noise += 1
        let count = Int(image.format.width) * Int(image.format.height)
        image.symbols = (0..<count).map { Self.mix(~noise, UInt64($0)) }
        return image
    }

    // MARK: - What a frame samples

    /// Nil when no room is left for something `composition` samples.
    private func resolve(_ composition: FrameComposition, of frame: PreparedFrame) -> Sources? {
        var drawn = PaintedImages<Image>.Sources()
        let found = bench.content.stores.paintings.resolve(
            composition, paints: frame.content.paints, target: frame.target,
            by: Painter(device: self), into: &drawn)
        if found == .refused { return nil }
        var sources = Sources(commands: frame.content.paints)
        for reference in composition.imports {
            sources.clients[reference] = clients[reference.handle.raw]
        }
        for (request, layout) in zip(composition.paintings, drawn.paintings.foreground) {
            guard let shown = layout else { continue }
            let content = request.content
            precondition(shown.tiles.isEmpty, "no painting here is large")
            switch content {
            case .texture(let reference):
                sources.paintings[reference] = drawn.image(content, tile: 0).map { image in
                    guard let place = shown.place else { return .image(image) }
                    let area = RegionRect(
                        x: place.x, y: place.y, width: shown.size.width, height: shown.size.height)
                    return .image(image, area)
                }
            case .image: preconditionFailure("a decoded image is not drawn")
            }
        }
        return sources
    }

    /// Records the drawing of what a frame samples.
    @MainActor private struct Painter: @MainActor ContentPainter {
        let device: SymbolicDevice

        func dependencies(on pictures: [UInt64], headroom: Float) -> PaintImageDependencies {
            .init()
        }

        func range(of content: PaintContentStore.Content) -> ContentRange { .standard }

        func image(
            of production: PaintProduction, as drawing: PaintedImages<Image>.Drawing
        ) -> MadeImage<Image> {
            func draw(into image: Image) {
                if drawing.place != nil { device.paintedOnPages += 1 }
                device.recording.append {
                    SymbolicDevice.paint(production, drawing, into: image)
                }
            }
            if let page = drawing.place?.page {
                if device.isFull { return .unavailable }
                draw(into: page)
                return .made(page)
            }
            return device.make(
                CompositionFormat(
                    width: drawing.place?.side ?? production.width,
                    height: drawing.place?.side ?? production.height, range: .standard),
                draw: draw)
        }
    }

    private static func source(of op: PlanOp, inPlace: Bool, among sources: Sources) -> Source {
        switch op {
        case .textureQuad(let quad):
            guard let handle = quad.texture else { return .none }
            let reference = PlanTextureReference(role: quad.role, handle: handle)
            if inPlace, let content = sources.commands[PaintContentHandle(raw: handle.raw)] {
                return .commands(content)
            }
            return sources.clients[reference].map { .image($0) }
                ?? sources.paintings[reference] ?? .none
        case .fillQuad, .visualStyle, .shadowQuad, .backdrop: return .none
        }
    }

    // MARK: - Drawing

    private func draw(
        _ pass: FrameComposition.Pass, of plan: FramePlan, into image: Image,
        from sources: Sources, over stack: Image? = nil, filtered: Image? = nil,
        spread: Image? = nil
    ) {
        recording.append {
            switch pass {
            case .clear(let region):
                for index in Self.indices(of: region, in: image) {
                    image.symbols[index] = Self.background
                }
            case .restore(let region):
                for index in Self.indices(of: region, in: image) {
                    image.symbols[index] = stack?.symbols[index] ?? 0
                }
            case .draw(let pieces):
                for piece in pieces {
                    precondition(!piece.isFlat, "no shadow here has a flat middle")
                    let op = plan.ops[piece.operation]
                    Self.draw(
                        op, from: Self.source(of: op, inPlace: piece.inPlace, among: sources),
                        inside: piece.area, onto: image)
                }
            case .filter: preconditionFailure("a graph has a pass for each step of a filter")
            case .backdrop(let backdrop):
                guard case .backdrop(let spec) = plan.ops[backdrop.operation] else { return }
                guard let blur = backdrop.filter.blur else {
                    guard let spread else { preconditionFailure("no step of a clear blur") }
                    Self.blur(spec, as: backdrop.filter, through: spread, in: image)
                    return
                }
                guard let filtered else { preconditionFailure("nothing filtered to show") }
                for area in backdrop.draws.rectangles {
                    Self.glass(spec, by: blur, inside: area, from: filtered, onto: image)
                }
            }
        }
    }

    private static func indices(of region: Region, in image: Image) -> [Int] {
        region.rectangles.flatMap { indices(of: $0, in: image) }
    }

    private static func indices(of area: RegionRect, in image: Image) -> [Int] {
        (area.y..<(area.y + area.height)).flatMap { y in
            (area.x..<(area.x + area.width)).map { Int(y * image.format.width + $0) }
        }
    }

    private static func draw(
        _ op: PlanOp, from source: Source, inside area: RegionRect, onto image: Image
    ) {
        let look = look(of: op)
        let samples = samples(of: source, by: op, inside: area)
        let hidden = hiddenPixels(under: op)
        var symbols = image.symbols
        image.symbols = []
        var next = 0
        for y in area.y..<(area.y + area.height) {
            for x in area.x..<(area.x + area.width) {
                let index = Int(y * image.format.width + x)
                let mark = mix(mix(look, UInt64(index)), samples?[next] ?? 0)
                next += 1
                let isAlone = hidden.columns.contains(x) && hidden.rows.contains(y)
                symbols[index] = isAlone ? mark : mix(symbols[index], mark)
            }
        }
        image.symbols = symbols
    }

    /// An image for what `step` draws.
    private func level(of step: GaussianBlur.Step) -> Image {
        filled(
            Image(
                CompositionFormat(
                    width: step.writes.width, height: step.writes.height, range: .standard)))
    }

    /// All that `step` reads shows in all it writes, which `level` has room
    /// for. `source` holds the pixels `held` of its size.
    private static func spread(
        _ step: GaussianBlur.Step, from source: Image, holding held: RegionRect, into level: Image
    ) {
        let reads = Region(step.reads).translated(x: -held.x, y: -held.y)
        let below = indices(of: reads, in: source).reduce(UInt64(step.level)) {
            mix($0, source.symbols[$1])
        }
        for index in level.symbols.indices { level.symbols[index] = mix(UInt64(index), below) }
    }

    /// Everything the filter reads shows in all it writes. One renderer blurs
    /// `image` itself, and others show the last of the steps, `level`. Both
    /// take part, so what either reads has to be right.
    private static func blur(
        _ spec: ExecSpec, as filter: BackdropDependency, through level: Image, in image: Image
    ) {
        let stepped = level.symbols.reduce(look(of: .backdrop(spec))) { mix($0, $1) }
        let below = indices(of: filter.reads, in: image).reduce(stepped) {
            mix($0, image.symbols[$1])
        }
        for index in indices(of: filter.writes, in: image) {
            image.symbols[index] = mix(image.symbols[index], UInt64(index), below)
        }
    }

    /// Draw `area` of the half size: each of its pixels shows every pixel of
    /// `source` that its filter takes in, and none beside those.
    private static func filter(
        _ area: RegionRect, by blur: DualKawase, from source: Image, into filtered: Image
    ) {
        let (width, height) = (source.format.width, source.format.height)
        /// What a filtered pixel samples, whose columns follow from its own and
        /// whose rows do too.
        func reads(_ x: Int32, _ y: Int32) -> RegionRect {
            blur.pyramid(
                filtering: RegionRect(x: x, y: y, width: 1, height: 1), width: width,
                height: height
            ).reads
        }
        let columns = (0..<area.width).map { reads(area.x + $0, area.y) }
        let rows = (0..<area.height).map { reads(area.x, area.y + $0) }
        /// Each row of the source, taken together under each filtered column.
        let across = columns.map { column in
            (0..<height).map { y in
                (column.x..<(column.x + column.width)).reduce(UInt64(0)) {
                    mix($0, source.symbols[Int(y * width + $1)])
                }
            }
        }
        for (y, row) in rows.enumerated() {
            for (x, sums) in across.enumerated() {
                let index = (Int(area.y) + y) * Int(filtered.format.width) + Int(area.x) + x
                filtered.symbols[index] = (row.y..<(row.y + row.height)).reduce(UInt64(0)) {
                    mix($0, sums[Int($1)])
                }
            }
        }
    }

    /// Draw the last step of a material, whose pixels each show the filtered
    /// ones they sample, and nothing else where it replaces what is beneath.
    private static func glass(
        _ spec: ExecSpec, by blur: DualKawase, inside area: RegionRect, from filtered: Image,
        onto image: Image
    ) {
        let look = look(of: .backdrop(spec))
        let (width, height) = (image.format.width, image.format.height)
        let replaced = spec.replacedArea.map { Region($0) } ?? Region()
        for y in area.y..<(area.y + area.height) {
            for x in area.x..<(area.x + area.width) {
                let isReplaced = replaced.contains(x: Double(x), y: Double(y))
                let samples = blur.filtered(
                    under: RegionRect(x: x, y: y, width: 1, height: 1), width: width,
                    height: height)
                let below = indices(of: samples, in: filtered).reduce(look) {
                    mix($0, filtered.symbols[$1])
                }
                let index = Int(y * width + x)
                image.symbols[index] = mix(
                    isReplaced ? 0 : image.symbols[index], UInt64(index), below)
            }
        }
    }

    private static func converted(_ symbol: UInt64) -> UInt64 { mix(symbol, 0xC0_1035) }

    /// All that decides how the operation looks but for what it samples, whose
    /// handles say nothing of what they hold.
    private static func look(of op: PlanOp) -> UInt64 {
        func symbol(_ rect: PlanRect?) -> UInt64 {
            rect.map { Self.symbol($0.x, $0.y, $0.w, $0.h) } ?? 0
        }
        func symbol(_ values: Float4) -> UInt64 {
            Self.symbol(values.0, values.1, values.2, values.3)
        }
        func symbol(_ mask: RRectMask?) -> UInt64 {
            mask.map { mix(symbol($0.rect), symbol($0.radii)) } ?? 0
        }
        switch op {
        case .textureQuad(let quad):
            return mix(
                1, symbol(quad.dst), symbol(quad.src), symbol(quad.unclippedPaintDestination),
                Self.symbol(quad.alpha), symbol(quad.maskRRect))
        case .fillQuad(let quad):
            return mix(2, symbol(quad.dst), symbol(quad.color), symbol(quad.maskRRect))
        case .visualStyle(let quad):
            return mix(
                3, symbol(quad.dst), symbol(quad.backgroundColor), symbol(quad.borderWidths),
                symbol(quad.cornerRadii), Self.symbol(quad.alpha))
        case .shadowQuad(let quad):
            return mix(
                4, symbol(quad.shape), symbol(quad.cornerRadii), symbol(quad.color),
                Self.symbol(quad.blurSigma, quad.scale.x, quad.scale.y, quad.alpha))
        case .backdrop(let spec):
            return mix(
                5, symbol(spec.region), symbol(spec.tintRgba),
                Self.symbol(
                    spec.clearBlurSigma ?? -1, Float(spec.blur.levels), spec.blur.offset,
                    spec.alpha))
        }
    }

    /// The pixels in which nothing under the operation shows: those it covers
    /// all of with an opaque color.
    private static func hiddenPixels(
        under op: PlanOp
    ) -> (columns: Range<Int32>, rows: Range<Int32>) {
        let covered: PlanRect?
        switch op {
        case .textureQuad(let quad): covered = quad.alpha == 1 ? quad.opaqueRect : nil
        case .fillQuad(let quad):
            covered =
                quad.maskRRect == nil && (quad.color.3 == 1 || quad.blendMode == .src)
                ? quad.dst : nil
        case .visualStyle(let quad):
            covered =
                quad.alpha == 1 && quad.backgroundColor.3 == 1
                    && quad.cornerRadii == (0, 0, 0, 0) ? quad.dst : nil
        case .shadowQuad, .backdrop: covered = nil
        }
        guard let covered else { return (0..<0, 0..<0) }
        func inside(_ start: Float, _ length: Float) -> Range<Int32> {
            let first = Int32(start.rounded(.up))
            return first..<max(first, Int32((start + length).rounded(.down)))
        }
        return (inside(covered.x, covered.w), inside(covered.y, covered.h))
    }

    /// What each pixel of `area` shows of the operation's source, by rows: one
    /// texel where the two lie on each other, otherwise every texel that
    /// filtering can reach. Nil for an operation that samples nothing.
    private static func samples(
        of source: Source, by op: PlanOp, inside area: RegionRect
    ) -> [UInt64]? {
        let mapping: SourceMapping
        switch op {
        case .textureQuad(let quad): mapping = quad.mapping
        case .fillQuad, .visualStyle, .shadowQuad, .backdrop: return nil
        }
        precondition(mapping.transform == .none, "no content here is turned")
        let shown = mapping.destination
        /// The part of `whole` under each column and row.
        func parts(of whole: PlanRect) -> (columns: [Span], rows: [Span]) {
            let scaleX = whole.w / shown.w
            let scaleY = whole.h / shown.h
            return (
                (area.x..<(area.x + area.width)).map {
                    Span(start: whole.x + (Float($0) - shown.x) * scaleX, length: scaleX)
                },
                (area.y..<(area.y + area.height)).map {
                    Span(start: whole.y + (Float($0) - shown.y) * scaleY, length: scaleY)
                }
            )
        }
        switch source {
        case .none: return nil
        case .commands(let content):
            let parts = parts(of: PlanRect(x: 0, y: 0, w: content.width, h: content.height))
            return strokes(of: content.commands, columns: parts.columns, rows: parts.rows)
        case .image(let image, let held):
            let whole =
                mapping.source
                ?? PlanRect(x: 0, y: 0, w: Float(held.width), h: Float(held.height))
            let first = Int(held.y) * Int(image.format.width) + Int(held.x)
            let parts = parts(of: whole)
            let columns = parts.columns.map { $0.texels(from: whole.x, whole.w) }
            let texels = image.symbols
            var samples: [UInt64] = []
            samples.reserveCapacity(parts.rows.count * columns.count)
            for row in parts.rows {
                let rows = row.texels(from: whole.y, whole.h)
                for column in columns {
                    var symbol: UInt64 = 0
                    for y in rows {
                        for x in column {
                            symbol = mix(symbol, texels[first + y * Int(image.format.width) + x])
                        }
                    }
                    samples.append(symbol)
                }
            }
            return samples
        }
    }

    /// What a pixel covers of one side of its source.
    private struct Span {
        let start: Float
        let length: Float

        /// Whether something from `start` on, `length` long, covers any of it.
        /// What only touches it, but for float error, does not.
        func meets(_ start: Float, _ length: Float) -> Bool {
            start + 0.001 < self.start + self.length && start + length > self.start + 0.001
        }

        /// The texels that can show, inside the `count` from `first` on that
        /// the source names.
        func texels(from first: Float, _ count: Float) -> ClosedRange<Int> {
            let last = Int((first + count).rounded(.up)) - 1
            let lowest = Int(first.rounded(.down))
            func inside(_ texel: Float) -> Int { min(max(Int(texel), lowest), last) }
            let whole = start.rounded()
            if abs(length - 1) < 1e-4, abs(start - whole) < 1e-3 {
                return inside(whole)...inside(whole)
            }
            let from = inside((start - 0.5).rounded(.down))
            return from...max(from, inside((start + length + 0.5).rounded(.up) - 1))
        }
    }

    // MARK: - Paintings

    /// What a painting's commands leave in each pixel of a grid, by rows. Its
    /// columns and rows are in the painting's own units.
    private static func strokes(
        of commands: [PaintCommand], columns: [Span], rows: [Span]
    ) -> [UInt64] {
        var symbols = [UInt64](repeating: 0, count: columns.count * rows.count)
        for command in commands {
            let color = command.color
            let look = mix(
                symbol(command.x, command.y, command.w, command.h, command.radius),
                symbol(color.r, color.g, color.b, color.a))
            let across = columns.indices.filter { columns[$0].meets(command.x, command.w) }
            for row in rows.indices where rows[row].meets(command.y, command.h) {
                for column in across {
                    let index = row * columns.count + column
                    symbols[index] = mix(symbols[index], look)
                }
            }
        }
        return symbols
    }

    /// Draw a painting: all of its image, or what changed over the image of the
    /// painting before, or its place on a page. A new page is noise except
    /// where something is drawn, as nothing else there may ever be read.
    private static func paint(
        _ production: PaintProduction, _ drawing: PaintedImages<Image>.Drawing, into image: Image
    ) {
        let scale = Float(production.scale)
        func spans(_ count: Int32) -> [Span] {
            (0..<count).map { Span(start: Float($0) / scale, length: 1 / scale) }
        }
        let drawn = strokes(
            of: production.commands(for: drawing.key, within: drawing.previous?.damage),
            columns: spans(production.width), rows: spans(production.height))
        if let area = drawing.place?.area {
            for (index, symbol) in zip(indices(of: area, in: image), drawn) {
                image.symbols[index] = symbol
            }
            return
        }
        guard let previous = drawing.previous else {
            image.symbols = drawn
            return
        }
        var symbols = previous.image.symbols
        for y in 0..<image.format.height {
            for x in 0..<image.format.width where holds(previous.damage, x, y) {
                let index = Int(y * image.format.width + x)
                symbols[index] = drawn[index]
            }
        }
        image.symbols = symbols
    }

    private static func holds(_ rect: PlanRect, _ x: Int32, _ y: Int32) -> Bool {
        Float(x) + 1 > rect.x && Float(y) + 1 > rect.y && Float(x) < rect.x + rect.w
            && Float(y) < rect.y + rect.h
    }

    // MARK: - The whole scene

    /// What `scene` looks like on the output: every operation its layers lower
    /// to, whole and in order. No culling, damage, pieces, retained stack,
    /// graph or image kept from an earlier frame takes part.
    func redraw(_ scene: RenderSnapshot, converts: Bool) throws -> [UInt64] {
        let target = try #require(bench.admission.target(outputID: Self.output))
        let plan = PresentationWalk.lower(
            tree: scene.tree, target: target, frame: FrameInfo(outputId: Self.output),
            lockContexts: scene.allowedContexts(on: Self.output))
        let image = Image(CompositionFormat(width: side, height: side, range: .standard))
        image.symbols = [UInt64](repeating: Self.background, count: Int(side) * Int(side))
        /// What each material shows, filtered once all that it samples is drawn.
        var filtered: [Int: Image] = [:]
        for (index, op) in plan.ops.enumerated() {
            for material in plan.resourceSummary.backdrops where material.source == index {
                guard let blur = material.blur else { continue }
                let half = DualKawase.halfSize(of: bounds)
                let shown = filled(
                    Image(
                        CompositionFormat(
                            width: half.width, height: half.height, range: .standard)))
                Self.filter(
                    blur.filtered(under: material.writes, width: side, height: side), by: blur,
                    from: image, into: shown)
                filtered[material.operation] = shown
            }
            if case .backdrop(let spec) = op {
                guard
                    let filter = plan.resourceSummary.backdrops.first(where: {
                        $0.operation == index
                    })
                else { continue }
                if let blur = filter.blur, let shown = filtered[index] {
                    Self.glass(spec, by: blur, inside: filter.writes, from: shown, onto: image)
                } else if let clear = filter.clear {
                    var (source, held) = (image, bounds)
                    for step in clear.steps(drawing: filter.writes, of: bounds) {
                        let level = level(of: step)
                        Self.spread(step, from: source, holding: held, into: level)
                        (source, held) = (level, step.writes)
                    }
                    Self.blur(spec, as: filter, through: source, in: image)
                }
                continue
            }
            let (shown, source) = try self.source(of: op, on: target)
            guard let area = Self.area(shown)?.intersection(bounds) else { continue }
            Self.draw(op, from: source, inside: area, onto: image)
        }
        return converts ? image.symbols.map(Self.converted) : image.symbols
    }

    /// Where `op` lies, and what it samples, made for it alone.
    private func source(of op: PlanOp, on target: RenderTarget) throws -> (PlanRect, Source) {
        switch op {
        case .fillQuad(let quad): return (quad.dst, .none)
        case .visualStyle(let quad): return (quad.dst, .none)
        case .backdrop(let spec): return (spec.region, .none)
        case .shadowQuad(let quad): return (quad.dst, .none)
        case .textureQuad(let quad):
            let handle = try #require(quad.texture)
            guard quad.role == .paint else {
                return (quad.dst, clients[handle.raw].map { .image($0) } ?? .none)
            }
            let content = try #require(
                bench.store.resourceHost.paintContents.content(PaintContentHandle(raw: handle.raw)))
            // Commands drawn in place and a texture stretched over the same
            // pixels sample differently, so this takes the way a frame does.
            if let direct = content.direct, quad.draws(direct) {
                return (quad.dst, .commands(content))
            }
            let production = PaintProduction(
                layerID: quad.layerId, revision: handle.raw, content: content,
                scale: target.fractionalScale, extent: quad.paintExtent, localDamage: nil)
            let image = filled(
                Image(
                    CompositionFormat(
                        width: production.width, height: production.height, range: .standard)))
            let key = PaintKey(
                layerID: production.layerID, revision: production.revision,
                width: production.width, height: production.height, scale: production.scale)
            Self.paint(production, .init(key: key, previous: nil), into: image)
            return (quad.dst, .image(image))
        }
    }

    /// The pixels `rect` touches.
    private static func area(_ rect: PlanRect) -> RegionRect? {
        guard rect.w > 0, rect.h > 0 else { return nil }
        let x = Int32(rect.x.rounded(.down))
        let y = Int32(rect.y.rounded(.down))
        return RegionRect(
            x: x, y: y, width: Int32((rect.x + rect.w).rounded(.up)) - x,
            height: Int32((rect.y + rect.h).rounded(.up)) - y)
    }

    // MARK: - Symbols

    /// Negative zero is zero.
    private nonisolated static func symbol(_ values: Float...) -> UInt64 {
        values.reduce(11) { mix($0, UInt64(($1 + 0).bitPattern)) }
    }

    private nonisolated static func mix(
        _ first: UInt64, _ second: UInt64, _ rest: UInt64...
    ) -> UInt64 {
        rest.reduce(mix(first, second)) { mix($0, $1) }
    }

    private nonisolated static func mix(_ a: UInt64, _ b: UInt64) -> UInt64 {
        var hash = a &* 0x9E37_79B9_7F4A_7C15 &+ b
        hash = (hash ^ (hash >> 30)) &* 0xBF58_476D_1CE4_E5B9
        hash = (hash ^ (hash >> 27)) &* 0x94D0_49BB_1331_11EB
        return hash ^ (hash >> 31)
    }
}
