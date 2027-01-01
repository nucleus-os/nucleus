internal import CompositionMetal
package import FrameExecution
internal import Metal
internal import BitmeadowGraphics
internal import RenderModel
package import Renderer
package import RendererMetal
import SkiaGraphiteBridge

/// Graphite paints on its own queue and the frames run on a Metal 4 queue,
/// which events order: a frame reads finished paintings, and a page is painted
/// on once the frames that show it are done. Only frames wait on external
/// textures. Both submissions belong to the serial allocated by RenderCore.
///
/// Whoever hosts it has the system show the pointer and scan out what clients
/// draw, so it draws neither a pointer nor a buffer that a display was given.
@safe package final class MetalFrameComposer: FrameComposer {
    package typealias Target = MetalFrameTarget
    private typealias Contents = PaintedImages<PaintImage>
    private typealias Drawing = FrameDrawing<any MTLTexture>
    private let painter: GraphitePainter
    let queue: CompositionQueue
    private let composer: Composer
    private let backing: CompositionMemory
    let stores: FrameStores<any MTLTexture, PaintImage>
    private var contents = Contents.Sources()
    private var draws = FrameDraws()
    private struct Conversion {
        let pipeline: OutputColorPipeline
        let conversion: OutputConversion
        let hold: ImageStorage.Hold
    }
    private var conversions: [UInt64: Conversion] = [:]
    /// What one submission alone draws into and reads.
    private var scratch = KeptImages<CompositionFormat, any MTLTexture>()
    /// The same for the steps of its blurs.
    private var steps = KeptImages<CompositionFormat, any MTLTexture>()
    private var rowMemories = RowMemories<RowMemory>()
    /// What a texture can have at most, on every GPU that this runs on.
    private static let longestSide: Int32 = 16_384

    package init?(_ gpu: MetalRenderGPU, _ driver: FrameDriver) {
        guard let queue = CompositionQueue(device: gpu.device),
            let composer = try? Composer(queue: queue)
        else { return nil }
        self.queue = queue
        self.composer = composer
        gpu.isCompositionIdle = { queue.isIdle(within: $0) }
        painter = GraphitePainter(gpu, driver)
        backing = CompositionMemory(device: gpu.device, storage: driver.storage)
        stores = FrameStores(storage: driver.storage, reuse: backing)
    }

    package var kept: any FrameKeeper { stores }

    /// Metal's pipeline states are already built when the composer is made.
    package func warmup() -> @Sendable () -> Int { { 0 } }

    package func upload(_ raster: bitmeadow.skia.RasterImage) -> MadeImage<SampledImage> {
        painter.upload(raster)
    }

    package func makeKept(_ format: CompositionFormat) -> MadeImage<AnyObject> {
        painter.make(format).map { PaintImage($0) }
    }

    /// The producer may have been the last submission if composition failed.
    var painted: UInt64 { painter.submitted }
    var composed: UInt64 { composer.submitted }

    /// What became of the recording for `serial`, of `drawing` if that was
    /// submitted and drew a frame.
    private func settle(_ serial: UInt64, isSubmitted: Bool, drawing: Drawing? = nil) {
        painter.sources = PaintSources()
        contents.removeAll(keepingCapacity: true)
        if !isSubmitted { painter.discard() }
        let isFull = stores.storage.deviceIsFull
        let isShort = stores.storage.isShort
        backing.settle(keeping: isSubmitted && !isShort)
        scratch.settle(submitted: isSubmitted, isShort: isShort)
        steps.settle(submitted: isSubmitted, isShort: isShort)
        if isSubmitted || isShort { rowMemories.settle(isShort: isShort) }
        stores.settle(
            submitted: isSubmitted ? serial : nil, painted: painted == serial ? serial : nil,
            drawing: drawing)
        if isFull { painter.driver.freeUnusedResources() }
    }

    package func render(
        _ frame: PreparedFrame, as serial: UInt64, into target: MetalFrameTarget,
        history: FinalPassHistory.Target?, copies: [ComposerCopy<MetalFrameTarget>],
        showing source: any ComposerSource
    ) throws(ComposerFailure) -> DrawnFrame {
        var submitted: Drawing?
        defer { settle(serial, isSubmitted: submitted != nil, drawing: submitted) }
        let start = ContinuousClock.now
        let format = frame.compositionFormat
        guard target.texture.width == format.width, target.texture.height == format.height else {
            throw ComposerFailure(.outdated, isPainted: false)
        }
        guard frame.cursor.image == nil, frame.cover == nil else {
            throw ComposerFailure(.unsupported("desktop planes"), isPainted: false)
        }
        let pending = painter.gpu.hasPendingAcquire(forClientSurface:)
        let shortages = stores.storage.shortages
        guard
            var drawing = stores.begin(
                frame, into: history, hasPendingAcquire: pending, makeFiltered: painter.makeStep,
                make: painter.make)
        else {
            throw ComposerFailure(
                stores.storage.shortages == shortages ? .outdated : .exhausted, isPainted: false)
        }
        let settled = ContinuousClock.now
        painter.paintingNs = 0
        // A stationary stack that lacks something must not be kept.
        if let group = drawing.scene.group,
            try resolve(
                group.materialize, content: frame.content, target: frame.target, source,
                retained: true)
                != .complete
        {
            stores.replay(&drawing)
        }
        guard
            try resolve(
                drawing.scene.composition, content: frame.content,
                target: frame.target, source) != .refused
        else { throw ComposerFailure(.exhausted, isPainted: false) }

        var (work, drawn) = ready(copies)
        let graph = drawing.graph(
            of: frame, target: frame.composition.output, copies: work.copies)
        try lendPictures(to: graph, on: frame.outputID, from: source)
        let clients = drawing.clients(
            of: frame, in: graph, hasImage: { contents.layouts[.texture($0)] != nil },
            hasPendingAcquire: pending)
        work.images[.composition] = drawing.composition
        work.images[.retained] = drawing.retained
        work.images[.filtered] = drawing.filtered
        work.conversion = try conversion(for: frame)
        work.paints = frame.content.paints
        work.scale = frame.target.fractionalScale
        var timings = RenderFrameTimings()
        timings.resolveNs = elapsedNanoseconds(settled, ContinuousClock.now)
        timings.paintingNs = painter.paintingNs
        stores.drew(drawing)
        try submit(
            graph, of: frame.plan, over: (0, 0, 0, 1), work, as: serial,
            into: target.presentation.map {
                .drawable(target.texture, residency: $0.residency, admit: $0.admit)
            } ?? .image(target.texture), timings: &timings)
        submitted = drawing
        timings.planNs = frame.planNs
        timings.damageNs = frame.damageNs
        timings.resourceSummaryNs = frame.plan.resourceSummaryConstructionNs
        timings.accumulatorNs = elapsedNanoseconds(start, settled)
        timings.totalNs = elapsedNanoseconds(start, ContinuousClock.now)
        return DrawnFrame(
            scene: drawing.scene, graph: graph, clients: clients, written: drawing.written,
            copies: drawn, timings: timings)
    }

    package func copy(
        _ copies: [ComposerCopy<MetalFrameTarget>], of subject: ComposerSubject,
        as serial: UInt64, showing source: any ComposerSource
    ) throws(ComposerFailure) -> DrawnCopies {
        var isSubmitted = false
        defer { settle(serial, isSubmitted: isSubmitted) }
        let shortages = stores.storage.shortages
        var (work, drawn) = ready(copies)
        func unavailable() -> ComposerFailure {
            ComposerFailure(
                stores.storage.shortages == shortages ? .outdated : .exhausted, isPainted: false)
        }
        guard !work.copies.isEmpty else { throw unavailable() }
        let graph: FrameGraph
        var plan = FramePlan()
        var ground: Float4 = (0, 0, 0, 1)
        switch subject {
        case .layers(let draft):
            // Drafted without a history, it composes everything.
            let composition = draft.repair.composition
            guard
                try resolve(
                    composition, content: draft.content, target: draft.target, source) != .refused
            else { throw unavailable() }
            graph = FrameGraph(composition, of: draft.plan, for: work.copies)
            try lendPictures(to: graph, on: UInt64(draft.target.outputId), from: source)
            guard let storage = graph.storage[.composition], let image = scratchTexture(storage)
            else { throw unavailable() }
            work.images[.composition] = image
            work.paints = draft.content.paints
            work.scale = draft.target.fractionalScale
            plan = draft.plan
            ground = (0, 0, 0, 0)
        case .output(let output):
            guard let (image, format) = stores.compositions.shown(by: output)
            else { throw unavailable() }
            work.images[.composition] = image
            graph = FrameGraph(
                work.copies,
                of: .composition(
                    RegionRect(x: 0, y: 0, width: format.width, height: format.height),
                    format.range))
        case .client(let id):
            let shown = PlanTextureReference(role: .content, handle: PlanTextureHandle(raw: id))
            guard try lend(shown, from: source) else { throw unavailable() }
            graph = FrameGraph(work.copies, of: .client(shown))
        case .scannedOut:
            throw ComposerFailure(.unsupported("desktop planes"), isPainted: false)
        }
        var timings = RenderFrameTimings()
        try submit(graph, of: plan, over: ground, work, as: serial, timings: &timings)
        isSubmitted = true
        return drawn
    }

    // MARK: - What a submission takes

    /// All of it but its graph.
    private struct Work {
        var copies: [FrameGraph.Copy] = []
        var readbacks: [Composer.Readback] = []
        var images: [FrameGraph.Resource: any MTLTexture] = [:]
        var conversion: OutputConversion?
        /// The paintings its graph was made with, and the pixels to a point.
        var paints: FramePaints = [:]
        var scale = 1.0
    }

    /// What `copies` take, but for those that lack an image of their size or
    /// room for their rows, or would show a pointer. Leaving one out costs the
    /// others and the frame nothing.
    private func ready(
        _ copies: [ComposerCopy<MetalFrameTarget>]
    ) -> (work: Work, drawn: DrawnCopies) {
        var work = Work()
        var drawn = DrawnCopies()
        for request in copies {
            let copy = request.copy
            if let pointer = copy.pointer, copy.pixels(showing: pointer) != nil {
                drawn.failed.insert(copy.id)
                continue
            }
            let image: (any MTLTexture)?
            switch request.destination {
            case .target(let target): image = target.texture
            case .kept(let kept): image = (kept as? PaintImage)?.texture
            case .rows:
                guard let read = scratchTexture(.init(bounds: copy.bounds, range: .standard)),
                    let rows = rows(copy.width, copy.height)
                else {
                    drawn.failed.insert(copy.id)
                    continue
                }
                work.images[.copy(copy.id)] = read
                work.readbacks.append((read, rows))
                work.copies.append(copy)
                drawn.rows[copy.id] = rows
                continue
            }
            guard let image, image.width == Int(copy.width), image.height == Int(copy.height),
                composer.canDraw(into: image)
            else {
                drawn.failed.insert(copy.id)
                continue
            }
            work.images[.copy(copy.id)] = image
            work.copies.append(copy)
        }
        return (work, drawn)
    }

    /// Memory for the rows of a copy; nil when there is none.
    private func rows(_ width: Int32, _ height: Int32) -> ImageRows? {
        let memory = try? rowMemories.take(ImageRows.bytes(width: width, height: height)) {
            bytes throws(CompositionError) in
            guard let memory = RowMemory(bytes, on: queue.device) else { throw .allocation }
            return memory
        }
        return memory.map { ImageRows(width, height, in: $0) }
    }

    /// A texture that holds all of `storage`, whose top left corner is its own,
    /// and that nothing else in the submission uses.
    private func scratchTexture(_ storage: FrameGraph.Storage) -> (any MTLTexture)? {
        scratch.scratch(
            Self.format(of: storage), longestSide: Self.longestSide, in: stores.storage,
            make: painter.make)
    }

    private static func format(of storage: FrameGraph.Storage) -> CompositionFormat {
        CompositionFormat(
            width: storage.bounds.width, height: storage.bounds.height,
            range: storage.range ?? .standard)
    }

    /// Submit what the painter drew, and then `graph`. A `target` is what its
    /// frame is for; copies alone have none.
    private func submit(
        _ graph: FrameGraph, of plan: FramePlan, over ground: Float4, _ work: Work,
        as serial: UInt64, into target: Composer.Target? = nil,
        timings: inout RenderFrameTimings
    ) throws(ComposerFailure) {
        // Wait for the imports the graph actually reads, independent of
        // which views the host tracks for presentation feedback.
        var waits: [CompositionQueue.Point] = []
        for id in graph.clientSurfaceIDs {
            guard let client = painter.gpu.composerClient(id),
                client.event.signaledValue < client.readyValue
            else { continue }
            waits.append((client.event, client.readyValue))
        }
        var images = work.images
        for level in graph.levels {
            guard
                let image = steps.scratch(
                    Self.format(of: level.storage), longestSide: Self.longestSide,
                    in: stores.storage, make: painter.makeStep)
            else { throw ComposerFailure(.exhausted, isPainted: false) }
            for resource in level.resources { images[resource] = image }
        }
        let started = ContinuousClock.now
        do throws(FrameDraws.Refusal) {
            try draws.draw(
                graph, of: plan, paints: work.paints, scale: work.scale, over: ground,
                copies: work.copies, paintings: contents.paintings
            ) { contents.layouts[$0] }
        } catch {
            throw ComposerFailure(.unsupported(String(describing: error)), isPainted: false)
        }
        let encoded = ContinuousClock.now
        try painter.submit(as: serial, after: queue.end)
        if let paintings = painter.gpu.unfinishedPaintings { waits.append(paintings) }
        let snapped = ContinuousClock.now
        do {
            try composer.submit(
                draws, as: serial, into: target, conversion: work.conversion,
                readbacks: work.readbacks, waits: waits
            ) { input in
                switch input {
                case .image(let resource): images[resource]
                case .page(let number): stores.paintings.page(number)?.texture
                case .glyphs(let index): stores.paintings.glyphPage(index)?.texture
                case .content(let content, let tile):
                    contents.image(content, tile: tile)?.texture
                }
            }
        } catch {
            let reason: ComposerFailure.Reason
            switch error {
            case CompositionError.allocation:
                stores.storage.deviceRefused()
                reason = .exhausted
            case CompositionError.refused: reason = .outdated
            default: reason = .device(String(describing: error))
            }
            throw ComposerFailure(
                reason, isPainted: painted == serial,
                isContextUsable: (error as? CompositionError) != .submissionFailed)
        }
        // The host can drain the queue without polling the core. The
        // encoder also retires what completed each time it takes a frame.
        painter.retire(through: composer.completed)
        timings.compositeNs = elapsedNanoseconds(started, encoded)
        timings.frameSnapNs = elapsedNanoseconds(encoded, snapped)
        timings.submitNs = elapsedNanoseconds(snapped, ContinuousClock.now)
    }

    // MARK: - What it samples

    private func show(
        _ texture: any MTLTexture, as content: FrameComposition.Content,
        decoding: ColorDecoding? = nil
    ) {
        contents.set(
            Contents.Shown(
                PaintImage(texture), width: Int32(texture.width), height: Int32(texture.height),
                decoding: decoding), for: content)
    }

    /// Have the submission sample the pictures that `graph` shows by themselves.
    private func lendPictures(
        to graph: FrameGraph, on output: UInt64, from source: any ComposerSource
    ) throws(ComposerFailure) {
        for handle in graph.imagesInPlace {
            guard let picture = source.picture(handle, outputID: output) else { continue }
            guard let image = picture.native as? PaintImage else {
                throw ComposerFailure(.unsupported("gain map"), isPainted: false)
            }
            show(image.texture, as: .image(handle))
        }
    }

    /// Have the submission sample what `reference` stands for. Returns whether
    /// that is anything.
    private func lend(
        _ reference: PlanTextureReference, from source: any ComposerSource
    ) throws(ComposerFailure) -> Bool {
        let id = reference.handle.raw
        switch reference.role {
        case .content:
            guard let client = painter.gpu.composerClient(id) else { return false }
            show(
                client.texture, as: .texture(reference),
                decoding: source.decoding(ofClientSurface: id, isOpaque: false))
        case .snapshot:
            guard let kept = source.snapshot(id) as? PaintImage else { return false }
            show(kept.texture, as: .texture(reference))
        case .paint, .remoteHost, .fill, .shell, .unknown:
            throw ComposerFailure(.unsupported("texture \(reference.role)"), isPainted: false)
        }
        return true
    }

    /// Find the images of all that `composition` samples, and have the painter
    /// draw those of its paintings that are missing.
    private func resolve(
        _ composition: FrameComposition, content: FrameContent,
        target: RenderTarget, _ source: any ComposerSource, retained: Bool = false
    ) throws(ComposerFailure) -> Contents.Resolution {
        painter.sources = painter.driver.paintSources(of: content)
        for handle in composition.images {
            painter.sources.show(
                source.picture(handle, outputID: UInt64(target.outputId)), for: handle)
        }
        var found = stores.paintings.resolve(
            composition, paints: content.paints, target: target, by: painter, into: &contents,
            retained: retained)
        for reference in composition.imports where try !lend(reference, from: source) {
            if found == .complete { found = .partial }
        }
        return found
    }

    private func conversion(
        for frame: PreparedFrame
    ) throws(ComposerFailure) -> OutputConversion? {
        let output = frame.outputID
        guard let pipeline = frame.colorPipeline else {
            conversions[output] = nil
            return nil
        }
        if let known = conversions[output], known.pipeline == pipeline {
            known.hold.read()
            return known.conversion
        }
        conversions[output] = nil
        let parameters = FinalPassParameters(pipeline)
        let tables = parameters.makeTables()
        let made = stores.storage.make(.table, bytes: tables.bytes, need: .required) {
            () -> MadeImage<OutputConversion> in
            guard let value = try? composer.makeConversion(parameters, tables: tables)
            else { return .unavailable }
            return .made(value)
        }
        guard let (value, lease) = made.image else {
            throw ComposerFailure(.exhausted, isPainted: false)
        }
        conversions[output] = Conversion(
            pipeline: pipeline, conversion: value,
            hold: ImageStorage.Hold(lease, in: stores.storage))
        return value
    }

    package func finished(through graphite: UInt64) -> UInt64 {
        painter.gpu.settlePaintings(through: graphite)
        // A failed command stays pending. The next submit reports it so the
        // core can replace the context without endorsing the failed writes.
        try? composer.retire()
        let finished = max(composer.completed, graphite)
        let safe = composer.firstPending.map { min(finished, $0 - 1) } ?? finished
        painter.retire(through: safe)
        return safe
    }

    package func takeTime(of serial: UInt64, with graphite: SubmissionTime) -> SubmissionTime {
        // The painter's time alone cannot stand for the whole frame.
        SubmissionTime()
    }

    package func forget(output: UInt64) {
        backing.trim()
        conversions[output] = nil
        stores.forget(output)
        composer.trim()
    }

    package func relieveMemory() {
        backing.trim()
        conversions.removeAll()
        scratch.removeAll()
        steps.removeAll()
        rowMemories.removeAll()
        composer.trim()
    }

    package func shutdown() {
        painter.discard()
        painter.retire(through: .max)
        stores.removeAll()
        relieveMemory()
    }
}
