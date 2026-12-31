package import NucleusGraphics
package import RenderModel

/// All that one recording draws, in order: a frame's stationary stack, its
/// scene, and the passes that take the scene to the display and to copies.
///
/// It is a value: it names what a pass works on and holds none of it, so it
/// can be checked without a GPU. A pass is a step of the frame, not of a GPU:
/// an encoder may join several, or take more than one for a filter. It draws
/// no pixel the pass does not name. Every region is in the output's pixels,
/// but for a copy's, which are in its own.
package struct FrameGraph: Sendable {
    /// An image the passes write, or a pointer they blend.
    package enum Resource: Hashable, Sendable {
        /// The stationary stack under a moving foreground.
        case retained
        /// The image that shows the scene without the pointer: the one the
        /// output keeps, or one made to be copied from.
        case composition
        /// The pointer's own picture, which no pass writes.
        case pointer
        /// The composition around the pointer, with the pointer blended in.
        case pointerBlend
        /// The image a display plane is given.
        case target
        /// The destination of the copy with this name.
        case copy(UInt64)
        /// The picture of the pointer that copy shows, which can be another
        /// than the display's. No pass writes it.
        case copyPointer(UInt64)
        /// An image that a blur of what lies beneath the backdrop at an
        /// operation goes through. A material numbers them by how often each is
        /// halved, a clear blur by the step that draws each, from 1 on.
        case level(Int, beneath: Int)
        /// The half size of the output with the filtered source of every
        /// material, each where it lies: the one the output keeps, or one made
        /// for this recording.
        case filtered
    }

    /// What a resource holds between two writes. A write makes the next
    /// version, which keeps the last one's pixels outside its region.
    package struct Version: Hashable, Sendable {
        package let resource: Resource
        /// The writes before it; 0 is what the frame found there.
        package let number: Int

        package init(_ resource: Resource, _ number: Int) {
            self.resource = resource
            self.number = number
        }
    }

    package enum Access: Sendable, Equatable {
        /// Sampled as an image.
        case sample
        /// Loaded where the pass draws, and drawn over.
        case blend
    }

    package struct Read: Sendable, Equatable {
        package let version: Version
        package let region: Region
        package let access: Access

        package init(_ version: Version, _ region: Region, _ access: Access) {
            self.version = version
            self.region = region
            self.access = access
        }
    }

    package struct Write: Sendable, Equatable {
        /// The version it makes.
        package let version: Version
        /// Holds every pixel the pass changes. What the pass does not read of
        /// them to blend over, it replaces.
        package let region: Region

        package init(_ version: Version, _ region: Region) {
            self.version = version
            self.region = region
        }
    }

    package enum Work: Sendable, Equatable {
        /// Draw a part of the scene. For a backdrop this is the last step of its
        /// blur, and its treatment.
        case scene(FrameComposition.Pass)
        /// Take that step of filtering what lies beneath a material.
        case blur(step: Int, of: DualKawase.Pyramid)
        /// Take that step of a clear blur.
        case spread(GaussianBlur.Step, of: GaussianBlur)
        /// Copy pixels as they are.
        case copy
        /// Stretch pixels over the destination, filtering between them.
        case scale
        /// Blend the pointer over what the destination holds.
        case blendPointer
        /// Convert composed colors into the display's.
        case convert
    }

    package struct Pass: Sendable, Equatable {
        package let work: Work
        /// The paintings and images it samples, each once. None of them changes
        /// while the passes run.
        package let contents: [FrameComposition.Content]
        package let reads: [Read]
        package let write: Write

        package init(
            _ work: Work, contents: [FrameComposition.Content] = [], reads: [Read], write: Write
        ) {
            self.work = work
            self.contents = contents
            self.reads = reads
            self.write = write
        }
    }

    /// A step of the recording. Every painting is drawn before the first of the
    /// passes.
    package enum Step: Hashable, Comparable, Sendable {
        case painting(Int)
        case pass(Int)
    }

    /// What a resource is to the whole frame, whichever pass uses it.
    package struct Storage: Sendable, Equatable {
        /// The pixels it has.
        package var bounds: RegionRect
        /// The colors it must keep; nil where its owner chose its format.
        package var range: ContentRange?
        /// Whether it is made for this recording alone.
        package var isTransient: Bool
        /// Where it shows this frame before any pass runs.
        package var held: Region
        /// Where it must show this frame once all have run, because a
        /// display, a copy or a later frame reads it there; nil for one that
        /// only this frame's passes read.
        package var root: Region?

        package init(
            bounds: RegionRect, range: ContentRange? = nil, isTransient: Bool = false,
            held: Region = Region(), root: Region? = nil
        ) {
            self.bounds = bounds
            self.range = range
            self.isTransient = isTransient
            self.held = held
            self.root = root
        }
    }

    /// Someone besides the display who is given what the output shows.
    package struct Copy: Sendable, Equatable {
        /// Its owner's name for it.
        package var id: UInt64
        /// The output's pixels it shows, stretched over all of it.
        package var source: RegionRect
        package var width: Int32
        package var height: Int32
        /// What its destination lacks, in its own pixels; nil for all of it.
        package var repair: Region?
        /// Where the output's pixels show the pointer drawn over the copy.
        package var pointer: RegionRect?
        /// Whether it is drawn into an image made for it, which the GPU then
        /// reads back, rather than into its owner's.
        package var readsBack: Bool

        package init(
            id: UInt64, source: RegionRect, width: Int32, height: Int32, repair: Region? = nil,
            pointer: RegionRect? = nil, readsBack: Bool = false
        ) {
            self.id = id
            self.source = source
            self.width = width
            self.height = height
            self.repair = repair
            self.pointer = pointer
            self.readsBack = readsBack
        }

        package var bounds: RegionRect { RegionRect(x: 0, y: 0, width: width, height: height) }

        package var isScaled: Bool { source.width != width || source.height != height }

        /// The copy's pixels that show any of `area`, which is in the
        /// output's; nil when none does.
        package func pixels(showing area: RegionRect) -> RegionRect? {
            guard let shown = area.intersection(source) else { return nil }
            let x = Self.map(
                shown.x - source.x, shown.width, from: source.width, to: width, margin: 0)
            let y = Self.map(
                shown.y - source.y, shown.height, from: source.height, to: height, margin: 0)
            return RegionRect(x: x.start, y: y.start, width: x.length, height: y.length)
        }

        /// The output's pixels that drawing `region` of the copy samples.
        /// Where the copy is scaled, a pixel takes in its neighbors too.
        package func samples(for region: Region) -> Region {
            Region(
                rectangles: region.rectangles.map { area in
                    let x = Self.map(
                        area.x, area.width, from: width, to: source.width,
                        margin: width == source.width ? 0 : 1)
                    let y = Self.map(
                        area.y, area.height, from: height, to: source.height,
                        margin: height == source.height ? 0 : 1)
                    return RegionRect(
                        x: source.x + x.start, y: source.y + y.start, width: x.length,
                        height: y.length)
                })
        }

        /// The part of an axis `to` long that `length` pixels from `start` on
        /// one `from` long cover, rounded outward and grown by `margin`.
        private static func map(
            _ start: Int32, _ length: Int32, from: Int32, to: Int32, margin: Int64
        ) -> (start: Int32, length: Int32) {
            let from = Int64(from)
            let end = Int64(start) + Int64(length)
            let first = max(Int64(start) * Int64(to) / from - margin, 0)
            let last = min((end * Int64(to) + from - 1) / from + margin, Int64(to))
            return (Int32(first), Int32(last - first))
        }
    }

    package enum Scene: Sendable {
        /// Drawn from its first operation on.
        case replayed(FrameComposition)
        /// Its foreground alone, over a stationary stack in an image of its
        /// own.
        case retained(FrameComposition.Group)

        /// What is drawn into the image that shows the whole scene.
        package var composition: FrameComposition {
            switch self {
            case .replayed(let composition): composition
            case .retained(let group): group.foreground
            }
        }

        package var group: FrameComposition.Group? {
            if case .retained(let group) = self { group } else { nil }
        }
    }

    package enum Route: Sendable {
        /// The scene is drawn into the target itself, and no composition is
        /// kept.
        case direct
        /// The scene is drawn into the composition, which goes to the target
        /// and to each of `copies`. `repair` is what the target lacks; nil
        /// for all of it, whatever it holds. `converts` has composed colors
        /// converted for the display.
        case composed(repair: Region?, converts: Bool, copies: [Copy])
    }

    /// What a frame draws, once the images it draws into are known.
    package struct Request: Sendable {
        package var scene: Scene
        /// The colors the composition holds.
        package var range: ContentRange
        package var route: Route
        /// The target's pixels.
        package var target: RegionRect
        /// Where the frame itself shows the pointer.
        package var pointer: RegionRect?
        /// Whether the display shows a client's own buffer, and over it the
        /// target only where the frame writes that. Neither image then holds
        /// a whole frame, before or after.
        package var isCover: Bool

        package init(
            _ scene: Scene, range: ContentRange, route: Route, target: RegionRect,
            pointer: RegionRect? = nil, isCover: Bool = false
        ) {
            self.scene = scene
            self.range = range
            self.route = route
            self.target = target
            self.pointer = pointer
            self.isCover = isCover
        }
    }

    /// What an output shows between frames.
    package enum Shown: Sendable {
        /// Its composition, which has these pixels and holds this range.
        case composition(RegionRect, ContentRange)
        /// A client's own buffer.
        case client(PlanTextureReference)
    }

    /// The images others made that the passes sample, in the order they first
    /// do.
    package let imports: [PlanTextureReference]
    /// The decoded images that paintings draw, in place or into textures.
    package let images: [UInt64]
    /// The paintings drawn before the first pass, for the passes to sample.
    package let paintings: [FramePaintRequest]
    package let storage: [Resource: Storage]
    package let passes: [Pass]

    package init(
        imports: [PlanTextureReference] = [], images: [UInt64] = [],
        paintings: [FramePaintRequest] = [], storage: [Resource: Storage], passes: [Pass]
    ) {
        self.imports = imports
        self.images = images
        self.paintings = paintings
        self.storage = storage
        self.passes = passes
    }

    /// The `images` that a pass samples itself, for a painting drawn in place.
    /// Only what draws the paintings reads the others.
    package var imagesInPlace: [UInt64] {
        guard !images.isEmpty else { return [] }
        let sampled = passes.reduce(into: Set<FrameComposition.Content>()) {
            $0.formUnion($1.contents)
        }
        return images.filter { sampled.contains(.image($0)) }
    }

    /// The passes `request` needs to draw `plan`, and no others. Copies come
    /// last: they read the composition, which nothing after it changes.
    package init(_ request: Request, of plan: FramePlan) {
        let scene = request.scene.composition
        let target = Region(request.target)
        var builder = Builder()
        builder.kept = scene.filtered
        /// Where an image shows the frame before anything is drawn, given
        /// what it lacks.
        func held(_ image: Region, lacking: Region?) -> Region {
            guard !request.isCover, let lacking else { return Region() }
            return image.subtracting(lacking)
        }
        if let group = request.scene.group {
            builder.storage[.retained] = Storage(
                bounds: scene.output, range: request.range, held: group.held, root: group.valid)
            builder.draw(group.materialize, of: plan, into: .retained)
        }
        switch request.route {
        case .direct:
            let repair = scene.area
            builder.storage[.target] = Storage(
                bounds: request.target, held: held(target, lacking: scene.repair),
                root: request.isCover ? repair : target)
            builder.draw(scene, of: plan, into: .target)
            builder.blend(request.pointer, over: .target, within: repair)
        case .composed(let lacking, let converts, let copies):
            let composed = Region(scene.output)
            let repair = lacking.map { $0.intersection(target) } ?? target
            builder.storage[.composition] = Storage(
                bounds: scene.output, range: request.range,
                held: held(composed, lacking: scene.repair),
                root: request.isCover ? nil : composed)
            builder.storage[.target] = Storage(
                bounds: request.target, held: held(target, lacking: lacking),
                root: request.isCover ? repair : target)
            builder.draw(scene, of: plan, into: .composition)
            if converts {
                // The pointer blends in the composition's colors, before they
                // are converted, and only where the target is written. Its
                // image is one rectangle, however the repair cuts it.
                let pointer = request.pointer.map { Region($0).intersection(repair) } ?? Region()
                if let bounds = pointer.bounds {
                    builder.storage[.pointerBlend] = Storage(
                        bounds: bounds, range: request.range, isTransient: true)
                    builder.add(.copy, from: .composition, to: .pointerBlend, pointer)
                    builder.blend(request.pointer, over: .pointerBlend, within: pointer)
                }
                builder.add(
                    .convert, from: .composition, to: .target, repair.subtracting(pointer))
                builder.add(.convert, from: .pointerBlend, to: .target, pointer)
            } else {
                builder.add(.copy, from: .composition, to: .target, repair)
                builder.blend(request.pointer, over: .target, within: repair)
            }
            for copy in copies { builder.serve(copy, from: nil) }
        }
        self.init(
            imports: request.scene.imports, images: request.scene.images,
            paintings: request.scene.paintings, storage: builder.storage, passes: builder.passes)
    }

    /// The passes that draw `scene` into an image of its own, which only
    /// `copies` read.
    package init(_ scene: FrameComposition, of plan: FramePlan, for copies: [Copy]) {
        var builder = Builder()
        builder.storage[.composition] = Storage(
            bounds: scene.output, range: .standard, isTransient: true)
        builder.draw(scene, of: plan, into: .composition)
        for copy in copies { builder.serve(copy, from: nil) }
        self.init(
            imports: scene.imports, images: scene.images, paintings: scene.paintings,
            storage: builder.storage, passes: builder.passes)
    }

    /// The passes that take `copies` of what an output already shows.
    package init(_ copies: [Copy], of shown: Shown) {
        var builder = Builder()
        var client: PlanTextureReference?
        switch shown {
        case .composition(let bounds, let range):
            builder.storage[.composition] = Storage(
                bounds: bounds, range: range, held: Region(bounds), root: Region(bounds))
        case .client(let buffer): client = buffer
        }
        for copy in copies { builder.serve(copy, from: client) }
        self.init(
            imports: client.map { builder.passes.isEmpty ? [] : [$0] } ?? [],
            storage: builder.storage, passes: builder.passes)
    }

    /// Collects passes, numbering each version as it is written.
    private struct Builder {
        var storage: [Resource: Storage] = [:]
        var passes: [Pass] = []
        /// What the output keeps of what is filtered for its materials, once all
        /// is drawn; nil for one that keeps nothing.
        var kept: FilteredSources?
        private var written: [Resource: Int] = [:]

        /// Add a pass that writes `region` of `image`, unless that is empty.
        mutating func add(
            _ work: Work, contents: [FrameComposition.Content] = [],
            reading reads: [(resource: Resource, region: Region, access: Access)],
            to image: Resource, _ region: Region
        ) {
            guard !region.isEmpty else { return }
            let version = written[image, default: 0] + 1
            passes.append(
                Pass(
                    work, contents: contents,
                    reads: reads.map {
                        Read(
                            Version($0.resource, written[$0.resource, default: 0]), $0.region,
                            $0.access)
                    },
                    write: Write(Version(image, version), region)))
            written[image] = version
        }

        mutating func add(
            _ work: Work, from source: Resource, to image: Resource, _ region: Region
        ) {
            add(work, reading: [(source, region, .sample)], to: image, region)
        }

        mutating func blend(_ pointer: RegionRect?, over image: Resource, within repair: Region) {
            guard let pointer else { return }
            let region = Region(pointer).intersection(repair)
            if region.isEmpty { return }
            storage[.pointer] = Storage(bounds: pointer, held: Region(pointer))
            add(
                .blendPointer, reading: [(.pointer, region, .sample), (image, region, .blend)],
                to: image, region)
        }

        /// Draw what `copy` lacks from the composition, or from a client's
        /// buffer, and its pointer over that.
        mutating func serve(_ copy: Copy, from client: PlanTextureReference?) {
            let image = Resource.copy(copy.id)
            let whole = Region(copy.bounds)
            let region = copy.repair.map { $0.intersection(whole) } ?? whole
            storage[image] = Storage(
                bounds: copy.bounds, range: copy.readsBack ? .standard : nil,
                isTransient: copy.readsBack, held: whole.subtracting(region), root: whole)
            add(
                copy.isScaled ? .scale : .copy, contents: client.map { [.texture($0)] } ?? [],
                reading: client == nil
                    ? [(.composition, copy.samples(for: region), .sample)] : [],
                to: image, region)
            guard let pointer = copy.pointer, let shown = copy.pixels(showing: pointer) else {
                return
            }
            let blended = region.intersection(Region(shown))
            if blended.isEmpty { return }
            let picture = Resource.copyPointer(copy.id)
            storage[picture] = Storage(bounds: pointer, held: Region(pointer))
            add(
                .blendPointer,
                reading: [
                    (
                        picture, copy.samples(for: blended).intersection(Region(pointer)),
                        .sample
                    ), (image, blended, .blend),
                ], to: image, blended)
        }

        mutating func draw(
            _ scene: FrameComposition, of plan: FramePlan, into image: Resource
        ) {
            for (index, pass) in scene.passes.enumerated() {
                switch pass {
                case .clear(let region):
                    add(.scene(pass), reading: [], to: image, region)
                case .restore(let region):
                    add(.scene(pass), from: .retained, to: image, region)
                case .draw(let pieces):
                    // A scene starts with a draw only where its first
                    // operation replaces every pixel of the repair.
                    add(
                        .scene(pass), contents: scene.contents(of: pieces, in: plan),
                        reading: index == 0 ? [] : [(image, scene.area, .blend)], to: image,
                        scene.area)
                case .filter(let filtering):
                    prepareFiltered(for: scene, range: storage[image]?.range)
                    filter(filtering, from: image)
                case .backdrop(let backdrop):
                    var source = (image: image, reads: Region(backdrop.filter.reads))
                    if backdrop.filter.blur != nil {
                        prepareFiltered(for: scene, range: storage[image]?.range)
                        source = (.filtered, backdrop.shows)
                    } else if let clear = backdrop.filter.clear {
                        source = spread(backdrop, by: clear, from: image)
                    }
                    add(
                        .scene(pass),
                        reading: [
                            (source.image, source.reads, .sample), (image, backdrop.draws, .blend),
                        ], to: image, backdrop.draws)
                }
            }
        }

        /// Blur for `backdrop` what `image` shows by now. Returns the image that
        /// the last step ends in, and all the pixels it has.
        private mutating func spread(
            _ backdrop: FrameComposition.Backdrop, by blur: GaussianBlur, from image: Resource
        ) -> (image: Resource, reads: Region) {
            var last = image
            var held = Region()
            let steps = blur.steps(drawing: backdrop.filter.writes, of: backdrop.output)
            for (index, step) in steps.enumerated() {
                let next = Resource.level(index + 1, beneath: backdrop.operation)
                storage[next] = Storage(
                    bounds: step.writes, range: storage[image]?.range, isTransient: true)
                add(
                    .spread(step, of: blur), reading: [(last, Region(step.reads), .sample)],
                    to: next, Region(step.writes))
                (last, held) = (next, Region(step.writes))
            }
            return (last, held)
        }

        /// The image that every material of `scene` is filtered into.
        private mutating func prepareFiltered(
            for scene: FrameComposition, range: ContentRange?
        ) {
            guard storage[.filtered] == nil else { return }
            func pixels(_ regions: some Sequence<Region>) -> Region {
                Region(rectangles: regions.flatMap(\.rectangles))
            }
            storage[.filtered] = Storage(
                bounds: DualKawase.halfSize(of: scene.output), range: range,
                isTransient: kept == nil, held: pixels(scene.usable.values),
                root: kept.map { pixels($0.held.values.map(\.valid)) })
        }

        /// Filter for a material what `image` shows by now.
        private mutating func filter(
            _ filtering: FrameComposition.Filtering, from image: Resource
        ) {
            let pyramid = filtering.pyramid
            func level(_ level: Int) -> Resource {
                .level(level, beneath: filtering.material.operation)
            }
            for size in 1..<pyramid.grids.count {
                guard let bounds = pyramid.scratch(at: size) else { continue }
                storage[level(size)] = Storage(
                    bounds: bounds, range: storage[image]?.range, isTransient: true)
            }
            for (index, step) in pyramid.steps.enumerated() {
                let isLast = index == pyramid.steps.count - 1
                add(
                    .blur(step: index, of: pyramid),
                    reading: [
                        (step.from == 0 ? image : level(step.from), Region(step.reads), .sample)
                    ], to: isLast ? .filtered : level(step.to), Region(step.writes))
            }
        }
    }

    /// The client surfaces the passes sample, in the order they first do.
    package var clientSurfaceIDs: [UInt64] {
        imports.compactMap { $0.role == .content ? $0.handle.raw : nil }
    }

    /// An image that holds the same level of every backdrop's blur.
    package struct Level: Sendable, Equatable {
        /// What it stands for, in the order of the backdrops.
        package fileprivate(set) var resources: [Resource]
        /// As large as the largest of them. Each begins at its first pixel.
        package fileprivate(set) var storage: Storage
    }

    /// The images made for this recording that the backdrops' blurs go through,
    /// in the order of their levels. A backdrop is done with them before the
    /// next one begins, so they share.
    package var levels: [Level] { levels { _ in true } }

    /// Those of the materials alone, for a renderer that takes a clear blur
    /// without its steps.
    package var materialLevels: [Level] {
        levels { if case .blur = $0 { true } else { false } }
    }

    private func levels(drawnBy isDrawing: (Work) -> Bool) -> [Level] {
        var levels: [Int: Level] = [:]
        for pass in passes where isDrawing(pass.work) {
            let resource = pass.write.version.resource
            guard let image = storage[resource], image.isTransient else { continue }
            let level: Int
            switch resource {
            case .level(let number, beneath: _): level = number
            // What the steps end in, where the output keeps none.
            case .filtered: level = 0
            default: continue
            }
            if levels[level]?.resources.contains(resource) == true { continue }
            var resources = levels[level]?.resources ?? []
            resources.append(resource)
            let other = levels[level]?.storage.bounds
            let bounds = RegionRect(
                x: 0, y: 0, width: max(image.bounds.width, other?.width ?? 0),
                height: max(image.bounds.height, other?.height ?? 0))
            levels[level] = Level(
                resources: resources,
                storage: Storage(bounds: bounds, range: image.range, isTransient: true))
        }
        return levels.sorted { $0.key < $1.key }.map(\.value)
    }

    /// What is set aside for this recording alone: the images made for it, at
    /// their whole size.
    package var intermediateBytes: UInt64 {
        func bytes(_ pixels: UInt64, _ range: ContentRange?) -> UInt64 {
            pixels * (range ?? .standard).bytesPerPixel
        }
        let own = storage.filter {
            switch $0.key {
            case .level, .filtered: false
            default: true
            }
        }
        return (own.values + levels.map(\.storage)).reduce(UInt64(0)) {
            $1.isTransient ? $0 + bytes($1.bounds.pixelCount, $1.range) : $0
        }
    }

    // MARK: - Order

    /// The last pass that reads `version`, after which the frame needs none
    /// of its pixels; nil when no pass does.
    package func lastReader(of version: Version) -> Int? {
        passes.lastIndex { $0.reads.contains { $0.version == version } }
    }

    /// The last step that samples `content`, after which its use can end.
    package func lastReader(of content: FrameComposition.Content) -> Step? {
        passes.lastIndex { $0.contents.contains(content) }.map(Step.pass)
            ?? paintings.lastIndex { $0.samples.contains(content) }.map(Step.painting)
    }

    /// The passes that must come before the one at `index`, in order: those
    /// that made what it reads or adds to, and those that read what it
    /// replaces. What they depend on in turn is not listed again.
    package func dependencies(of index: Int) -> [Int] {
        let pass = passes[index]
        let replaced = Version(pass.write.version.resource, pass.write.version.number - 1)
        return passes[..<index].indices.filter { earlier in
            let made = passes[earlier].write.version
            return made == replaced || pass.reads.contains { $0.version == made }
                || passes[earlier].reads.contains { $0.version == replaced }
        }
    }

    /// The pixels of each pass's write that reach a root, by themselves or
    /// through a later pass that reads them. Those that a later write
    /// replaces first do not. A pass with none could be left out.
    package var live: [Region] {
        var needed = storage.compactMapValues(\.root)
        var live = [Region](repeating: Region(), count: passes.count)
        for index in passes.indices.reversed() {
            let pass = passes[index]
            let image = pass.write.version.resource
            guard let wanted = needed[image] else { continue }
            let pixels = pass.write.region.intersection(wanted)
            if pixels.isEmpty { continue }
            live[index] = pixels
            needed[image] = wanted.subtracting(pass.write.region)
            for read in pass.reads {
                // A pixel is blended over itself alone, but any pixel of a
                // sampled region can show in any that is written.
                needed[read.version.resource, default: Region()].formUnion(
                    read.access == .blend ? read.region.intersection(pixels) : read.region)
            }
        }
        return live
    }

    // MARK: - Validity

    package enum Violation: Error, Equatable {
        /// A step samples content nothing makes or imports.
        case missingContent(Step, FrameComposition.Content)
        /// Content is made or imported that no step samples.
        case unusedContent(FrameComposition.Content)
        /// A pass names a resource the frame has no storage for.
        case unknownResource(pass: Int, Resource)
        /// A pass reads a version that is not its resource's latest.
        case staleRead(pass: Int, Version)
        /// A pass makes another version than its resource's next.
        case unorderedWrite(pass: Int, Version)
        /// A pass reads pixels that do not show the frame.
        case unwrittenRead(pass: Int, Resource)
        /// A pass writes outside its resource.
        case outsideWrite(pass: Int, Resource)
        /// A pass writes something other than the scene into an image that
        /// later frames build on.
        case foreignWrite(pass: Int, Resource)
        /// A resource ends without the frame where it is needed.
        case incompleteRoot(Resource)
        /// Nothing a pass writes reaches a root.
        case unusedWrite(pass: Int)
    }

    /// The first rule the passes break.
    package var violation: Violation? {
        var available =
            imports.map(FrameComposition.Content.texture)
            + images.map(FrameComposition.Content.image)
        var unused = Set(available)
        for (index, painting) in paintings.enumerated() {
            for content in painting.samples {
                guard available.contains(content) else {
                    return .missingContent(.painting(index), content)
                }
                unused.remove(content)
            }
        }
        for painting in paintings {
            available.append(painting.content)
            unused.insert(painting.content)
        }
        var latest: [Resource: Int] = [:]
        var held = storage.mapValues(\.held)
        for (index, pass) in passes.enumerated() {
            for content in pass.contents {
                guard available.contains(content) else {
                    return .missingContent(.pass(index), content)
                }
                unused.remove(content)
            }
            for read in pass.reads {
                let resource = read.version.resource
                guard let pixels = held[resource] else {
                    return .unknownResource(pass: index, resource)
                }
                guard read.version.number == latest[resource, default: 0] else {
                    return .staleRead(pass: index, read.version)
                }
                guard read.region.subtracting(pixels).isEmpty else {
                    return .unwrittenRead(pass: index, resource)
                }
            }
            let made = pass.write.version
            let region = pass.write.region
            guard let image = storage[made.resource] else {
                return .unknownResource(pass: index, made.resource)
            }
            guard made.number == latest[made.resource, default: 0] + 1 else {
                return .unorderedWrite(pass: index, made)
            }
            guard region.subtracting(Region(image.bounds)).isEmpty else {
                return .outsideWrite(pass: index, made.resource)
            }
            switch (made.resource, pass.work) {
            case (.composition, .scene), (.retained, .scene), (.filtered, .blur): break
            case (.composition, _), (.retained, _), (.filtered, _):
                return .foreignWrite(pass: index, made.resource)
            default: break
            }
            latest[made.resource] = made.number
            held[made.resource]?.formUnion(region)
        }
        for (resource, image) in storage {
            guard let root = image.root else { continue }
            if !root.subtracting(held[resource] ?? Region()).isEmpty {
                return .incompleteRoot(resource)
            }
        }
        if let dead = live.firstIndex(where: \.isEmpty) { return .unusedWrite(pass: dead) }
        return available.first { unused.contains($0) }.map(Violation.unusedContent)
    }
}

/// What `below` and `above` list, each once, with `below` first.
private func joined<Element, Key: Equatable>(
    _ below: [Element]?, _ above: [Element], by key: (Element) -> Key
) -> [Element] {
    guard let below, !below.isEmpty else { return above }
    let known = below.map(key)
    return below + above.filter { !known.contains(key($0)) }
}

extension FrameGraph.Scene {
    /// Everything its passes import, each once, in the order they first do.
    fileprivate var imports: [PlanTextureReference] {
        joined(group?.materialize.imports, composition.imports) { $0 }
    }

    fileprivate var images: [UInt64] {
        joined(group?.materialize.images, composition.images) { $0 }
    }

    fileprivate var paintings: [FramePaintRequest] {
        joined(group?.materialize.paintings, composition.paintings, by: \.reference)
    }
}

extension FrameComposition {
    /// What drawing `pieces` samples, each once and in order.
    fileprivate func contents(of pieces: [Piece], in plan: FramePlan) -> [Content] {
        // In a single draw with no external inputs, repair already listed
        // every sampled painting once, in first-use order. Other passes
        // need their own selection to preserve the last reader.
        if passes.count == 1, imports.isEmpty, images.isEmpty {
            return paintings.map { $0.content }
        }
        var contents: [Content] = []
        var known: Set<Content> = []
        var last: Int?
        for piece in pieces where piece.operation != last {
            last = piece.operation
            forEachContent(of: piece, in: plan) {
                if known.insert($0).inserted { contents.append($0) }
            }
        }
        return contents
    }
}

extension ContentRange {
    /// What a pixel of an image that holds the range takes.
    package var bytesPerPixel: UInt64 {
        switch self {
        case .standard: 4
        case .extended: 8
        }
    }
}
