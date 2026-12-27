package import NucleusGraphics
package import RenderModel

/// All that one frame's recording draws, in order: its stationary stack, its
/// scene, and the passes that take the scene to the display and to copies.
///
/// It is a value: it names what a pass works on and holds none of it, so it
/// can be checked without a GPU. A pass is a step of the frame, not of a GPU:
/// an encoder may join several, or take more than one for a filter. Every
/// region is in the output's pixels.
package struct FrameGraph: Sendable {
    /// An image the passes write, or the pointer they blend.
    package enum Resource: Hashable, Sendable {
        /// The stationary stack under a moving foreground.
        case retained
        /// The output's retained composition, which never holds the pointer.
        case composition
        /// The pointer's own picture, which no pass writes.
        case pointer
        /// The composition around the pointer, with the pointer blended in.
        case pointerBlend
        /// The image a display plane is given.
        case target
        /// The destinations of the copies the frame serves.
        case copies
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
        /// Holds every pixel the pass changes.
        package let region: Region

        package init(_ version: Version, _ region: Region) {
            self.version = version
            self.region = region
        }
    }

    package enum Work: Sendable, Equatable {
        /// Draw a part of the scene, or filter what is drawn of it.
        case scene(FrameComposition.Pass)
        /// Copy pixels as they are.
        case copy
        /// Blend the pointer over what the destination holds.
        case blendPointer
        /// Convert composed colors into the display's.
        case convert
    }

    package struct Pass: Sendable, Equatable {
        package let work: Work
        /// The paintings, shadows and imported images it samples, each once.
        /// None of them changes while the passes run.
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

    /// What a resource is to the whole frame, whichever pass uses it.
    package struct Storage: Sendable, Equatable {
        /// The pixels it has.
        package var bounds: RegionRect
        /// The colors it must keep; nil where its owner chose its format.
        package var range: ContentRange?
        /// Where it shows this frame before any pass runs.
        package var held: Region
        /// Where it must show this frame once all have run, because a
        /// display, a copy or a later frame reads it there; nil for one that
        /// only this frame's passes read.
        package var root: Region?

        package init(
            bounds: RegionRect, range: ContentRange? = nil, held: Region = Region(),
            root: Region? = nil
        ) {
            self.bounds = bounds
            self.range = range
            self.held = held
            self.root = root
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
        /// The scene is drawn into the composition, which goes to the target.
        /// `repair` is what the target lacks; nil for all of it, whatever it
        /// holds. `converts` has composed colors converted for the display.
        case composed(repair: Region?, converts: Bool, servesCopies: Bool)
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

    /// The images others made that the passes sample, in the order they first
    /// do.
    package let imports: [PlanTextureReference]
    /// What is made before the first pass, for the passes to sample.
    package let producers: [FrameComposition.Producer]
    package let storage: [Resource: Storage]
    package let passes: [Pass]

    package init(
        imports: [PlanTextureReference] = [], producers: [FrameComposition.Producer] = [],
        storage: [Resource: Storage], passes: [Pass]
    ) {
        self.imports = imports
        self.producers = producers
        self.storage = storage
        self.passes = passes
    }

    /// The passes `request` needs to draw `plan`, and no others. Copies come
    /// last: they read the composition, which nothing after it changes.
    package init(_ request: Request, of plan: FramePlan) {
        let scene = request.scene.composition
        let target = Region(request.target)
        var builder = Builder(plan: plan)
        /// Where an image shows the frame before anything is drawn, given
        /// what it lacks.
        func held(_ image: Region, lacking: Region?) -> Region {
            guard !request.isCover, let lacking else { return Region() }
            return image.subtracting(lacking)
        }
        if let group = request.scene.group {
            builder.storage[.retained] = Storage(
                bounds: scene.output, range: request.range, held: group.held, root: group.valid)
            builder.draw(group.materialize, into: .retained)
        }
        switch request.route {
        case .direct:
            let repair = scene.area
            builder.storage[.target] = Storage(
                bounds: request.target, held: held(target, lacking: scene.repair),
                root: request.isCover ? repair : target)
            builder.draw(scene, into: .target)
            builder.blend(request.pointer, over: .target, within: repair)
        case .composed(let lacking, let converts, let servesCopies):
            let composed = Region(scene.output)
            let repair = lacking.map { $0.intersection(target) } ?? target
            builder.storage[.composition] = Storage(
                bounds: scene.output, range: request.range,
                held: held(composed, lacking: scene.repair),
                root: request.isCover ? nil : composed)
            builder.storage[.target] = Storage(
                bounds: request.target, held: held(target, lacking: lacking),
                root: request.isCover ? repair : target)
            builder.draw(scene, into: .composition)
            if converts {
                // The pointer blends in the composition's colors, before they
                // are converted, and only where the target is written.
                let pointer = request.pointer.map { Region($0).intersection(repair) } ?? Region()
                if let bounds = pointer.bounds {
                    builder.storage[.pointerBlend] = Storage(bounds: bounds, range: request.range)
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
            if servesCopies {
                builder.storage[.copies] = Storage(bounds: scene.output, root: composed)
                builder.add(.copy, from: .composition, to: .copies, composed)
            }
        }
        self.init(
            imports: request.scene.imports, producers: request.scene.producers,
            storage: builder.storage, passes: builder.passes)
    }

    /// Collects passes, numbering each version as it is written.
    private struct Builder {
        let plan: FramePlan
        var storage: [Resource: Storage] = [:]
        var passes: [Pass] = []
        private var written: [Resource: Int] = [:]

        init(plan: FramePlan) { self.plan = plan }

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

        mutating func draw(_ scene: FrameComposition, into image: Resource) {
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
                        .scene(pass), contents: plan.contents(of: pieces),
                        reading: index == 0 ? [] : [(image, scene.area, .blend)], to: image,
                        scene.area)
                case .backdrop(let filter):
                    let writes = Region(filter.writes)
                    add(
                        .scene(pass),
                        reading: [
                            (image, Region(filter.reads), .sample), (image, writes, .blend),
                        ], to: image, writes)
                }
            }
        }
    }

    /// The client surfaces the passes sample, in the order they first do.
    package var clientSurfaceIDs: [UInt64] {
        imports.compactMap { $0.role == .content ? $0.handle.raw : nil }
    }

    /// What the passes set aside for this frame alone, in the format of the
    /// image it comes from. A filter counts what it samples of the image it
    /// draws into.
    package var intermediateBytes: UInt64 {
        passes.reduce(0) { bytes, pass in
            let image = pass.write.version.resource
            let pixels: UInt64
            if case .scene(.backdrop(let filter)) = pass.work {
                pixels = filter.reads.pixelCount
            } else if pass.work == .copy, image == .pointerBlend {
                pixels = pass.write.region.pixelCount
            } else {
                return bytes
            }
            return bytes + pixels * (storage[image]?.range ?? .standard).bytesPerPixel
        }
    }

    // MARK: - Order

    /// The last pass that reads `version`, after which the frame needs none
    /// of its pixels; nil when no pass does.
    package func lastReader(of version: Version) -> Int? {
        passes.lastIndex { $0.reads.contains { $0.version == version } }
    }

    /// The last pass that samples `content`, after which its use can end.
    package func lastReader(of content: FrameComposition.Content) -> Int? {
        passes.lastIndex { $0.contents.contains(content) }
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

    // MARK: - Validity

    package enum Violation: Error, Equatable {
        /// A pass samples content nothing makes or imports.
        case missingContent(pass: Int, FrameComposition.Content)
        /// Content is made or imported that no pass samples.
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
        /// A pass writes pixels nothing reads or shows.
        case unusedWrite(pass: Int)
        /// A resource ends without the frame where it is needed.
        case incompleteRoot(Resource)
    }

    /// The first rule the passes break.
    package var violation: Violation? {
        var latest: [Resource: Int] = [:]
        var held = storage.mapValues(\.held)
        let available = imports.map(FrameComposition.Content.texture) + producers.map(\.content)
        var unused = Set(available)
        for (index, pass) in passes.enumerated() {
            for content in pass.contents {
                guard available.contains(content) else {
                    return .missingContent(pass: index, content)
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
            case (.composition, .scene), (.retained, .scene): break
            case (.composition, _), (.retained, _):
                return .foreignWrite(pass: index, made.resource)
            default: break
            }
            let isRead = passes[(index + 1)...].contains { later in
                later.reads.contains {
                    $0.version.resource == made.resource
                        && !$0.region.intersection(region).isEmpty
                }
            }
            if image.root == nil, !isRead { return .unusedWrite(pass: index) }
            latest[made.resource] = made.number
            held[made.resource]?.formUnion(region)
        }
        for resource in [Resource.retained, .composition, .target, .copies] {
            guard let root = storage[resource]?.root else { continue }
            if !root.subtracting(held[resource] ?? Region()).isEmpty {
                return .incompleteRoot(resource)
            }
        }
        return available.first { unused.contains($0) }.map(Violation.unusedContent)
    }
}

extension FrameGraph.Scene {
    /// Everything its passes import, each once, in the order they first do.
    fileprivate var imports: [PlanTextureReference] {
        guard let below = group?.materialize.imports, !below.isEmpty else {
            return composition.imports
        }
        return below + composition.imports.filter { !below.contains($0) }
    }

    /// Everything made for its passes, each once.
    fileprivate var producers: [FrameComposition.Producer] {
        guard let below = group?.materialize.producers, !below.isEmpty else {
            return composition.producers
        }
        return below
            + composition.producers.filter { above in
                !below.contains { $0.content == above.content }
            }
    }
}

extension FramePlan {
    /// What drawing `pieces` samples, each once and in order.
    fileprivate func contents(of pieces: [FrameComposition.Piece]) -> [FrameComposition.Content] {
        var contents: [FrameComposition.Content] = []
        var known: Set<FrameComposition.Content> = []
        var last: Int?
        for piece in pieces where piece.operation != last {
            last = piece.operation
            if piece.inPlace { continue }
            ops[piece.operation].forEachContent {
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
