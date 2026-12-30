#if os(Linux) || os(Android) || os(Windows)
package import FrameExecution
package import FramePlanning
import NucleusGraphics
package import NucleusRendering
package import RenderModel
package import Vulkan
package import VulkanC

/// Finds the images that others lend a frame.
package protocol FrameInputs: AnyObject {
    /// The image that shows `content`, a client's or a decoded picture; nil
    /// while nothing does. Throws when something does that the composer cannot
    /// sample.
    func image(of content: FrameComposition.Content) throws(UnsupportedContent) -> LentImage?
    /// What a submission that samples the client surface has to wait for; nil
    /// once its producer is done.
    func acquire(ofClientSurfaceID id: UInt64) -> Composer.SemaphorePoint?
}

/// An image that a frame samples, whose maker chose how it holds colors.
package struct LentImage {
    package let image: CompositionImage
    /// How to read its colors; nil where they are the working space's and the
    /// image holds them as RGB.
    package let decoding: ColorDecoding?

    package init(_ image: CompositionImage, decoding: ColorDecoding? = nil) {
        self.image = image
        self.decoding = decoding ?? (image.video == nil ? nil : .asHeld)
    }
}

/// Content that the composer has no way to sample. A frame that shows some is
/// not drawn, rather than drawn without it.
package struct UnsupportedContent: Error, Equatable {
    package let what: String

    package init(_ what: String) { self.what = what }
}

/// Draws what the shared owners prepared with one device's composer. A frame,
/// what its display is given and the copies of it are one submission. The
/// paintings it lacks are drawn right before that, in one more.
///
/// What cannot be drawn is not submitted in part: every image then holds what
/// it did, and the next frame of the output is drawn whole. An attempt that
/// failed used up its serial.
///
/// Only the thread that owns the device's queue uses it.
package final class FrameRenderer {
    /// The display's image, and when it changes hands.
    package struct Target {
        package let image: CompositionImage
        /// When the display is done with it.
        package let waits: [Composer.SemaphorePoint]
        /// What tells the display that the frame is drawn.
        package let signals: [Composer.SemaphorePoint]

        package init(
            _ image: CompositionImage, waits: [Composer.SemaphorePoint] = [],
            signals: [Composer.SemaphorePoint] = []
        ) {
            self.image = image
            self.waits = waits
            self.signals = signals
        }
    }

    /// A copy, and what it is drawn into.
    package struct CopyTarget {
        package let copy: FrameGraph.Copy
        /// The copy's own size. Nil for one that `readsBack`, which is drawn
        /// into an image that lasts only until its rows are read.
        package let image: CompositionImage?
        /// The pointer `copy` says is drawn over it.
        package let cursor: OutputCursor?

        package init(
            _ copy: FrameGraph.Copy, into image: CompositionImage?, cursor: OutputCursor? = nil
        ) {
            self.copy = copy
            self.image = image
            self.cursor = cursor
        }
    }

    /// Submitted copies of what no frame drew with them.
    package struct Copied {
        package let copies: DrawnCopies
        /// The client surfaces whose producers the submission waited for.
        package let acquired: [UInt64]
    }

    /// What copies can be taken of between frames.
    package enum Shown {
        /// The composition an output keeps.
        case output(UInt64)
        /// The client's buffer that a display shows by itself.
        case client(PlanTextureReference)
    }

    package enum Failure: Error, Equatable {
        /// There is no room or no memory for an image it needs, or the frame
        /// was prepared for more than its composition still holds. A frame
        /// prepared anew can be drawn.
        case unavailable
        case refused(FrameDraws.Refusal)
        case unsupported(UnsupportedContent)
        case device(CompositionError)
    }

    /// A submitted frame.
    package struct Rendered {
        package let graph: FrameGraph
        package let scene: FrameGraph.Scene
        /// What was written into the display's image; nil for all of it.
        package let written: Region?
        package let clients: FrameClients
        package let copies: DrawnCopies
        /// The images its passes drew into, by `CompositionImage.id`.
        package let attachments: FrameAttachments
        /// How long the CPU took to settle how it is drawn (`accumulatorNs`),
        /// find and paint what it samples, give the queue the paintings
        /// (`frameSnapNs`), lay out its draws (`compositeNs`), and record and
        /// submit them.
        package let timings: RenderFrameTimings
    }

    package let composer: Composer
    package let stores: FrameStores<CompositionImage, CompositionImage>
    private let painter: any FramePainter
    private let surfaces: PaintSurfaces

    private struct Conversion {
        let pipeline: OutputColorPipeline
        let conversion: OutputConversion
        let hold: ImageStorage.Hold
    }

    /// What each output's colors are converted with.
    private var conversions: [UInt64: Conversion] = [:]
    /// The pointer's pictures. Outputs of different scales show different ones,
    /// and one that moves shows the same few again and again.
    private var pointers = KeptImages<OutputCursor, CompositionImage>()
    /// What one submission alone draws into and reads.
    private var scratch = KeptImages<CompositionFormat, CompositionImage>()
    private var rowMemories = RowMemories<MappedBuffer>()

    // A submission's own, kept for their storage.
    private var draws = FrameDraws()
    private var contents: [FrameComposition.Content: Contents.Shown] = [:]
    /// How long the CPU took over each part of it.
    private var timings = RenderFrameTimings()
    private let clock = ContinuousClock()
    /// Why the device could not make an image, where that was no lack of
    /// memory.
    private var fault: CompositionError?
    /// What the submission would have to sample, and cannot.
    private var unsupported: UnsupportedContent?

    private typealias Contents = PaintedImages<CompositionImage>

    /// `painter` draws on `device`'s queue, for this alone. `storage` bounds the
    /// images it makes, among others of the device. `cachedPipelines` is what
    /// `PipelinePreparation.cacheData` held in an earlier run.
    package init(
        _ device: VulkanDeviceLifetime, painter: any FramePainter, storage: ImageStorage,
        cachedPipelines: [UInt8] = []
    ) throws(CompositionError) {
        composer = try Composer(device, cachedPipelines: cachedPipelines)
        stores = FrameStores(storage: storage)
        self.painter = painter
        surfaces = PaintSurfaces(in: stores.storage)
    }

    /// What makes the pipelines of frames for displays whose images have one of
    /// `formats`, on any thread.
    package func preparation(for formats: [VkFormat]) -> PipelinePreparation {
        // Frames are composed in images of their own, too.
        let composed = [ContentRange.standard, .extended].map(Self.format)
        return composer.preparation(
            for: composed + formats.filter { !composed.contains($0) })
    }

    /// Look at what completed, and let go of what that kept. Every submission
    /// begins with this.
    package func retire() throws(CompositionError) {
        try composer.retire()
        painter.retire()
        stores.storage.finished(through: composer.completed)
    }

    // MARK: - Drawing

    /// Draw `frame` into `target`, and `copies` of it, and submit them as
    /// `serial`. `history` knows what the display's image holds; without it,
    /// all of that is drawn. When `isTimed`, the device notes how long it takes,
    /// what the painter draws for it by itself.
    package func render(
        _ frame: PreparedFrame, as serial: UInt64, into target: Target,
        history: FinalPassHistory.Target? = nil, copies: [CopyTarget] = [],
        isTimed: Bool = false, inputs: some FrameInputs
    ) throws(Failure) -> Rendered {
        precondition(copies.isEmpty || !frame.isDirect, "a frame with copies keeps a composition")
        try begin()
        let started = clock.now
        let isPending = { (id: UInt64) in inputs.acquire(ofClientSurfaceID: id) != nil }
        let begun = stores.begin(frame, into: history, hasPendingAcquire: isPending) { format in
            made { () throws(CompositionError) in
                try composer.makeImage(
                    width: format.width, height: format.height,
                    format: Self.format(of: format.range))
            }
        }
        guard var drawing = begun else { throw discarded(.unavailable) }
        let settled = clock.now
        timings.accumulatorNs = elapsedNanoseconds(started, settled)
        // A stationary stack that lacks something must not be kept.
        if let group = drawing.scene.group,
            resolve(
                group.materialize, of: frame.plan, content: frame.content, target: frame.target,
                inputs) != .complete
        {
            stores.replay(&drawing)
        }
        guard
            resolve(
                drawing.scene.composition, of: frame.plan, content: frame.content,
                target: frame.target, inputs) != .refused
        else { throw discarded(.unavailable) }
        timings.resolveNs = elapsedNanoseconds(settled, clock.now)
        var (work, drawn) = ready(copies)
        let graph = drawing.graph(
            of: frame,
            target: RegionRect(x: 0, y: 0, width: target.image.width, height: target.image.height),
            copies: work.copies)
        let clients = drawing.clients(
            of: frame, in: graph,
            hasImage: {
                contents[.texture($0)] != nil || (try? inputs.image(of: .texture($0))) != nil
            }, hasPendingAcquire: isPending)

        work.images[.composition] = drawing.composition
        work.images[.retained] = drawing.retained
        work.images[.filtered] = drawing.filtered
        work.images[.target] = target.image
        if graph.storage[.pointer] != nil {
            guard let cursor = frame.cursor.image, let picture = picture(of: cursor)
            else { throw discarded(.unavailable) }
            work.images[.pointer] = picture
        }
        if let blend = graph.storage[.pointerBlend] {
            guard let image = scratchImage(blend) else { throw discarded(.unavailable) }
            work.images[.pointerBlend] = image
        }
        if let pipeline = frame.colorPipeline {
            guard let conversion = conversion(pipeline, for: frame.outputID)
            else { throw discarded(.unavailable) }
            work.conversion = conversion
        }
        work.waits = target.waits
        work.signals = target.signals
        work.paints = frame.content.paints
        work.scale = frame.target.fractionalScale
        work.isTimed = isTimed

        stores.drew(drawing)
        try submit(
            graph, of: frame.plan, over: (0, 0, 0, 1), work, as: serial, drawing: drawing, inputs)
        return Rendered(
            graph: graph, scene: drawing.scene, written: drawing.written, clients: clients,
            copies: drawn,
            attachments: FrameAttachments(
                composition: drawing.composition?.id ?? 0, target: target.image.id,
                pointerBlend: work.images[.pointerBlend]?.id ?? 0,
                retained: drawing.retained?.id ?? 0, filtered: drawing.filtered?.id ?? 0),
            timings: timings)
    }

    /// Make all of `target` opaque black, and submit that as `serial`. It is no
    /// output's frame, and nothing kept for one changes.
    package func blank(_ target: Target, as serial: UInt64) throws(Failure) {
        try begin()
        let plan = FramePlan()
        let bounds = RegionRect(
            x: 0, y: 0, width: target.image.width, height: target.image.height)
        let nothing = FrameComposition(plan, output: bounds, repair: nil)
        var work = Work()
        work.images[.composition] = target.image
        work.waits = target.waits
        work.signals = target.signals
        try submit(
            FrameGraph(nothing, of: plan, for: []), of: plan, over: (0, 0, 0, 1), work, as: serial,
            NoInputs())
    }

    /// What a submission that samples nothing finds.
    private final class NoInputs: FrameInputs {
        func image(of content: FrameComposition.Content) -> LentImage? { nil }
        func acquire(ofClientSurfaceID id: UInt64) -> Composer.SemaphorePoint? { nil }
    }

    /// Draw `draft` over transparency and `copies` of that, and submit them as
    /// `serial`. Nothing is submitted when every copy has to be left out.
    package func renderOffscreen(
        _ draft: FrameDraft, as serial: UInt64, copies: [CopyTarget], inputs: some FrameInputs
    ) throws(Failure) -> Copied {
        try begin()
        // Drafted without a history, it composes everything.
        let composition = draft.repair.composition
        guard
            resolve(
                composition, of: draft.plan, content: draft.content, target: draft.target, inputs)
                != .refused
        else { throw discarded(.unavailable) }
        var (work, drawn) = ready(copies)
        guard !work.copies.isEmpty else { throw discarded(.unavailable) }
        let graph = FrameGraph(composition, of: draft.plan, for: work.copies)
        guard let storage = graph.storage[.composition], let image = scratchImage(storage)
        else { throw discarded(.unavailable) }
        work.images[.composition] = image
        work.paints = draft.content.paints
        work.scale = draft.target.fractionalScale
        let acquired = try submit(
            graph, of: draft.plan, over: (0, 0, 0, 0), work, as: serial, inputs)
        return Copied(copies: drawn, acquired: acquired)
    }

    /// Draw `copies` of what is shown between frames, and submit them as
    /// `serial`. Nothing is submitted when every copy has to be left out, or
    /// nothing is shown.
    package func copy(
        _ copies: [CopyTarget], of shown: Shown, as serial: UInt64, inputs: some FrameInputs
    ) throws(Failure) -> Copied {
        try begin()
        var (work, drawn) = ready(copies)
        guard !work.copies.isEmpty else { throw discarded(.unavailable) }
        let graph: FrameGraph
        switch shown {
        case .client(let buffer):
            guard lend(.texture(buffer), from: inputs) else {
                throw discarded(unsupported.map(Failure.unsupported) ?? .unavailable)
            }
            graph = FrameGraph(work.copies, of: .client(buffer))
        case .output(let output):
            guard let (image, format) = stores.compositions.shown(by: output)
            else { throw discarded(.unavailable) }
            work.images[.composition] = image
            graph = FrameGraph(
                work.copies,
                of: .composition(
                    RegionRect(x: 0, y: 0, width: format.width, height: format.height),
                    format.range))
        }
        let acquired = try submit(
            graph, of: FramePlan(), over: (0, 0, 0, 1), work, as: serial, inputs)
        return Copied(copies: drawn, acquired: acquired)
    }

    // MARK: - What it keeps

    /// Let go of what is kept for `output`, which is gone.
    package func forget(_ output: UInt64) {
        conversions[output] = nil
        stores.forget(output)
    }

    /// The system is short of memory: let go of every image that can be made
    /// again and that nothing reads.
    package func relieveMemory() {
        pointers.removeAll()
        scratch.removeAll()
        rowMemories.removeAll()
        stores.storage.relieve()
        surfaces.removeAll()
        painter.relieveMemory()
    }

    /// A new image of `format` for one copy to fill and frames to sample.
    package func makeKept(_ format: CompositionFormat) -> MadeImage<CompositionImage> {
        made { () throws(CompositionError) in
            try composer.makeImage(
                width: format.width, height: format.height, format: Self.format(of: format.range))
        }
    }

    // MARK: - Painting

    /// Whatever `fill` makes of a new image that it has the painter fill between
    /// frames, for paintings to read and frames to sample. The next submission
    /// carries it.
    package func makePicture<Picture>(
        width: Int32, height: Int32, format: VkFormat,
        fill: (CompositionImage) throws(CompositionError) -> Picture
    ) -> MadeImage<Picture> {
        made { () throws(CompositionError) in
            let image = try composer.makePaintedImage(
                width: width, height: height, format: format)
            return try fill(image)
        }
    }

    /// Has the painter draw what a frame lacks into images of the composer's.
    private struct Painting: ContentPainter {
        let renderer: FrameRenderer

        func glyphs(of production: PaintProduction) -> (any AtlasRun)? {
            renderer.painter.glyphs(of: production)
        }

        func dependencies(on pictures: [UInt64], headroom: Float) -> PaintImageDependencies {
            renderer.painter.dependencies(on: pictures, headroom: headroom)
        }

        func range(of content: PaintContentStore.Content) -> ContentRange {
            renderer.painter.range(of: content)
        }

        func image(
            of production: PaintProduction, as drawing: Contents.Drawing
        ) -> MadeImage<CompositionImage> {
            if let page = drawing.place?.page {
                return renderer.outcome { () throws(CompositionError) in
                    try renderer.painter.draw(production, as: drawing, into: page)
                    return page
                }
            }
            let held = drawing.key.held
            let size = CompositionFormat(
                width: drawing.place?.side ?? held.width,
                height: drawing.place?.side ?? held.height, range: drawing.key.range)
            return renderer.paint(size) { image throws(CompositionError) in
                try renderer.painter.draw(production, as: drawing, into: image)
            }
        }
    }

    private func paint(
        _ size: CompositionFormat,
        _ draw: (CompositionImage) throws(CompositionError) -> Void
    ) -> MadeImage<CompositionImage> {
        outcome { () throws(CompositionError) in
            let format = Self.format(of: size.range)
            let image = try surfaces.image(size) { () throws(CompositionError) in
                try composer.makePaintedImage(
                    width: size.width, height: size.height, format: format)
            }
            try draw(image)
            return image
        }
    }

    /// Find the images of all that `composition` samples, and have the painter
    /// draw those of its paintings that are missing.
    private func resolve(
        _ composition: FrameComposition, of plan: FramePlan, content: FrameContent,
        target: RenderTarget, _ inputs: some FrameInputs
    ) -> Contents.Resolution {
        painter.gather(composition.images)
        var found = stores.paintings.resolve(
            composition, of: plan, paints: content.paints, target: target,
            by: Painting(renderer: self), into: &contents)
        for reference in composition.imports where !lend(.texture(reference), from: inputs) {
            if found == .complete { found = .partial }
        }
        return found
    }

    /// Have the submission sample what `inputs` has of `content`. Returns
    /// whether that is anything.
    @discardableResult
    private func lend(
        _ content: FrameComposition.Content, from inputs: some FrameInputs
    ) -> Bool {
        do throws(UnsupportedContent) {
            guard let lent = try inputs.image(of: content) else { return false }
            contents[content] = Contents.Shown(
                lent.image, width: lent.image.width, height: lent.image.height,
                decoding: lent.decoding)
            return true
        } catch {
            unsupported = error
            return false
        }
    }

    // MARK: - Submitting

    private func begin() throws(Failure) {
        (fault, unsupported) = (nil, nil)
        timings = RenderFrameTimings()
        do throws(CompositionError) { try retire() } catch { throw discarded(.device(error)) }
    }

    /// What a submission takes besides its graph.
    private struct Work {
        var copies: [FrameGraph.Copy] = []
        var readbacks: [(image: CompositionImage, rows: ImageRows)] = []
        var images: [FrameGraph.Resource: CompositionImage] = [:]
        var conversion: OutputConversion?
        var waits: [Composer.SemaphorePoint] = []
        var signals: [Composer.SemaphorePoint] = []
        /// The paintings its graph was made with, and the pixels to a point.
        var paints: FramePaints = [:]
        var scale = 1.0
        var isTimed = false
    }

    /// What `copies` take, but for those that lack an image of their size, room
    /// for their rows, or their pointer's picture. Leaving one out costs the
    /// others and the frame nothing.
    private func ready(_ copies: [CopyTarget]) -> (work: Work, drawn: DrawnCopies) {
        var work = Work()
        var drawn = DrawnCopies()
        for target in copies {
            let copy = target.copy
            var pointer: CompositionImage?
            if let shown = copy.pointer, copy.pixels(showing: shown) != nil {
                pointer = target.cursor.flatMap(picture)
                if pointer == nil {
                    drawn.failed.insert(copy.id)
                    continue
                }
            }
            if copy.readsBack {
                guard
                    let image = scratchImage(.init(bounds: copy.bounds, range: .standard)),
                    let rows = rows(copy.width, copy.height)
                else {
                    drawn.failed.insert(copy.id)
                    continue
                }
                work.images[.copy(copy.id)] = image
                work.readbacks.append((image, rows))
                drawn.rows[copy.id] = rows
            } else if let image = target.image, image.width == copy.width,
                image.height == copy.height
            {
                work.images[.copy(copy.id)] = image
            } else {
                drawn.failed.insert(copy.id)
                continue
            }
            work.images[.copyPointer(copy.id)] = pointer
            work.copies.append(copy)
        }
        return (work, drawn)
    }

    /// Memory for the rows of a copy; nil when there is none.
    private func rows(_ width: Int32, _ height: Int32) -> ImageRows? {
        do throws(CompositionError) {
            let memory = try rowMemories.take(ImageRows.bytes(width: width, height: height)) {
                bytes throws(CompositionError) in try composer.makeRowMemory(bytes)
            }
            return ImageRows(width, height, in: memory)
        } catch {
            if error != .outOfMemory { fault = error }
            return nil
        }
    }

    /// Submit what the painter drew, and then `graph`. `drawing` is the frame it
    /// draws, if any. Returns the client surfaces whose producers it waits for.
    @discardableResult
    private func submit(
        _ graph: FrameGraph, of plan: FramePlan, over background: Float4, _ work: Work,
        as serial: UInt64, drawing: FrameDrawing<CompositionImage>? = nil,
        _ inputs: some FrameInputs
    ) throws(Failure) -> [UInt64] {
        for reference in graph.imports where contents[.texture(reference)] == nil {
            lend(.texture(reference), from: inputs)
        }
        for image in graph.imagesInPlace { lend(.image(image), from: inputs) }
        if let unsupported { throw discarded(.unsupported(unsupported)) }
        var work = work
        for level in graph.levels {
            guard let image = scratchImage(level.storage) else { throw discarded(.unavailable) }
            for resource in level.resources { work.images[resource] = image }
        }
        let started = clock.now
        do throws(FrameDraws.Refusal) {
            try draws.draw(
                graph, of: plan, paints: work.paints, scale: work.scale, over: background,
                copies: work.copies
            ) { contents[$0]?.layout }
        } catch { throw discarded(.refused(error)) }
        let laidOut = clock.now
        timings.compositeNs = elapsedNanoseconds(started, laidOut)
        var waits = work.waits
        var acquired: [UInt64] = []
        for id in graph.clientSurfaceIDs {
            guard contents[.texture(.init(role: .content, handle: .init(raw: id)))] != nil,
                let acquire = inputs.acquire(ofClientSurfaceID: id)
            else { continue }
            waits.append(acquire)
            acquired.append(id)
        }
        var paintedAs: UInt64?
        do throws(CompositionError) {
            if painter.hasRecorded {
                try painter.submit(as: serial, isTimed: work.isTimed)
                paintedAs = serial
            }
            let submitted = clock.now
            timings.frameSnapNs = elapsedNanoseconds(laidOut, submitted)
            defer { timings.submitNs = elapsedNanoseconds(submitted, clock.now) }
            let painted = painter.filled()
            let timing: Composer.Timing = paintedAs == nil ? .whole : .afterPaintings
            timings.submission = try composer.submit(
                draws, as: serial, conversion: work.conversion, painted: painted,
                readbacks: work.readbacks, waits: waits, signals: work.signals,
                timing: work.isTimed ? timing : nil
            ) { source in
                switch source {
                case .content(let content, let tile):
                    contents[content].flatMap {
                        $0.parts.indices.contains(tile) ? $0.parts[tile].image : nil
                    }
                case .page(let number): stores.paintings.page(number)
                case .glyphs(let index): stores.paintings.glyphPage(index)
                case .image(let image): work.images[image]
                }
            }
            painter.wereTakenOver()
        } catch {
            guard error == .outOfMemory else {
                throw discarded(.device(error), painted: paintedAs)
            }
            stores.storage.deviceRefused()
            throw discarded(.unavailable, painted: paintedAs)
        }
        settle(submitted: serial, drawing: drawing)
        return acquired
    }

    /// No frame was submitted. The device has what the painter drew for it all
    /// the same where that was `painted`. Returns why.
    private func discarded(_ failure: Failure, painted serial: UInt64? = nil) -> Failure {
        if painter.hasRecorded { painter.discard() }
        settle(submitted: nil, painted: serial)
        return fault.take().map(Failure.device) ?? failure
    }

    private func settle(
        submitted serial: UInt64?, painted: UInt64? = nil,
        drawing: FrameDrawing<CompositionImage>? = nil
    ) {
        contents.removeAll(keepingCapacity: true)
        let isShort = stores.storage.isShort
        pointers.settle(submitted: serial != nil, isShort: isShort)
        scratch.settle(submitted: serial != nil, isShort: isShort)
        if serial != nil || isShort { rowMemories.settle(isShort: isShort) }
        let isFull = stores.storage.deviceIsFull
        stores.settle(submitted: serial, painted: painted, drawing: drawing)
        surfaces.settle(submitted: serial != nil)
        if isFull { painter.relieveMemory() }
    }

    // MARK: - Images

    private static func format(of range: ContentRange) -> VkFormat {
        switch range {
        case .standard: VK_FORMAT_B8G8R8A8_UNORM
        case .extended: VK_FORMAT_R16G16B16A16_SFLOAT
        }
    }

    /// Make something that the storage found room for. What that counts as gone
    /// goes first.
    private func made<Value>(
        _ make: () throws(CompositionError) -> Value
    ) -> MadeImage<Value> {
        surfaces.collect()
        return outcome(of: make)
    }

    private func outcome<Value>(
        of make: () throws(CompositionError) -> Value
    ) -> MadeImage<Value> {
        do throws(CompositionError) { return .made(try make()) } catch {
            switch error {
            case .unsupportedSize: return .unsupported
            case .outOfMemory: return .unavailable
            case .missingCommands, .deviceLost, .failed, .missingImage, .painterFailed:
                fault = error
                return .unavailable
            }
        }
    }

    /// An image that holds all of `storage`, whose top left corner is its own,
    /// and that nothing else in the submission uses. Its size is rounded up, so
    /// that one of nearly the same size can take its place.
    private func scratchImage(_ storage: FrameGraph.Storage) -> CompositionImage? {
        scratch.scratch(
            CompositionFormat(
                width: storage.bounds.width, height: storage.bounds.height,
                range: storage.range ?? .standard),
            longestSide: composer.longestSide, in: stores.storage
        ) { size in
            made { () throws(CompositionError) in
                try composer.makeImage(
                    width: size.width, height: size.height, format: Self.format(of: size.range),
                    isScratch: true)
            }
        }
    }

    /// The image of `cursor`'s pixels, wherever it lies. There is none for one
    /// that lacks pixels. What it has beyond its size is not shown.
    private func picture(of cursor: OutputCursor) -> CompositionImage? {
        // One that shares a kept picture's storage compares without reading.
        let kept = pointers.use { known, _, _ in
            known.width == cursor.width && known.height == cursor.height
                && known.pixels == cursor.pixels
        }
        if let kept { return kept }
        let size = CompositionFormat(width: cursor.width, height: cursor.height, range: .standard)
        guard let shown = Int(exactly: size.bytes), cursor.pixels.count >= shown else { return nil }
        let pixels = cursor.pixels.count == shown ? cursor.pixels : Array(cursor.pixels[..<shown])
        let made = stores.storage.make(.pointer, bytes: size.bytes, need: .required) {
            self.made { () throws(CompositionError) in
                try composer.makeImage(
                    width: size.width, height: size.height, format: Self.format(of: .standard),
                    pixels: pixels)
            }
        }
        guard let (image, lease) = made.image else { return nil }
        pointers.add(image, for: cursor, ImageStorage.Hold(lease, in: stores.storage))
        return image
    }

    private func conversion(
        _ pipeline: OutputColorPipeline, for output: UInt64
    ) -> OutputConversion? {
        if let known = conversions[output], known.pipeline == pipeline {
            known.hold.read()
            return known.conversion
        }
        // What the output showed before is of no more use, should both not fit.
        conversions[output] = nil
        let parameters = FinalPassParameters(pipeline)
        let tables = parameters.makeTables()
        let made = stores.storage.make(.table, bytes: tables.bytes, need: .required) {
            self.made { () throws(CompositionError) in
                try composer.makeConversion(parameters, tables)
            }
        }
        guard let (conversion, lease) = made.image else { return nil }
        conversions[output] = Conversion(
            pipeline: pipeline, conversion: conversion,
            hold: ImageStorage.Hold(lease, in: stores.storage))
        return conversion
    }
}
#endif
