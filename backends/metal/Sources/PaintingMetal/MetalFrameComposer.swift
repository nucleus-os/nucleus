internal import CompositionMetal
package import FrameExecution
internal import FramePlanning
internal import Metal
internal import NucleusGraphics
internal import RenderModel
package import Renderer
package import RendererMetal
import SkiaGraphiteBridge

/// Graphite paints on its own queue and the frames run on a Metal 4 queue,
/// which events order: a frame reads finished paintings, and a page is painted
/// on once the frames that show it are done. Only frames wait on external
/// textures. Both submissions belong to the serial allocated by RenderCore.
@safe package final class MetalFrameComposer: FrameComposer {
    package typealias Target = MetalFrameTarget
    private typealias Contents = PaintedImages<PaintImage>
    private typealias Drawing = FrameDrawing<any MTLTexture>
    private let painter: GraphitePainter
    let queue: CompositionQueue
    private let composer: Composer
    let stores: FrameStores<any MTLTexture, PaintImage>
    private var contents: [FrameComposition.Content: Contents.Shown] = [:]
    private var draws = FrameDraws()
    private struct Conversion {
        let pipeline: OutputColorPipeline
        let conversion: OutputConversion
        let hold: ImageStorage.Hold
    }
    private var conversions: [UInt64: Conversion] = [:]
    /// What one submission alone draws into and reads.
    private var scratch = KeptImages<CompositionFormat, any MTLTexture>()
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
        stores = FrameStores(storage: driver.storage, sharesPages: true)
    }

    package var kept: any FrameKeeper { stores }

    /// Metal's pipeline states are already built when the composer is made.
    package func warmup() -> @Sendable () -> Int { { 0 } }

    package func upload(_ raster: nucleus.skia.RasterImage) -> MadeImage<SampledImage> {
        painter.upload(raster)
    }

    /// The producer may have been the last submission if composition failed.
    var painted: UInt64 { painter.submitted }
    var composed: UInt64 { composer.submitted }

    package func render(
        _ frame: PreparedFrame, as serial: UInt64, into target: MetalFrameTarget,
        history: FinalPassHistory.Target?, showing source: any ComposerSource
    ) throws(ComposerFailure) -> DrawnFrame {
        var submitted: Drawing?
        defer {
            painter.sources = PaintSources()
            contents.removeAll(keepingCapacity: true)
            if submitted == nil { painter.discard() }
            let full = stores.storage.deviceIsFull
            scratch.settle(submitted: submitted != nil, isShort: stores.storage.isShort)
            stores.settle(
                submitted: submitted == nil ? nil : serial,
                painted: painted == serial ? serial : nil, drawing: submitted)
            if full { painter.driver.freeUnusedResources() }
        }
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
                frame, into: history, hasPendingAcquire: pending, make: painter.make)
        else {
            throw ComposerFailure(
                stores.storage.shortages == shortages ? .outdated : .exhausted, isPainted: false)
        }
        let settled = ContinuousClock.now
        painter.sources = painter.driver.paintSources(of: frame.content)
        if let group = drawing.scene.group,
            try resolve(group.materialize, frame: frame, source: source) != .complete
        {
            stores.replay(&drawing)
        }
        guard try resolve(drawing.scene.composition, frame: frame, source: source) != .refused
        else { throw ComposerFailure(.exhausted, isPainted: false) }

        let graph = drawing.graph(of: frame, target: frame.composition.output)
        for handle in graph.images {
            guard let picture = source.picture(handle, outputID: frame.outputID) else { continue }
            guard let image = picture.native as? PaintImage else {
                throw ComposerFailure(.unsupported("gain map"), isPainted: false)
            }
            show(image, as: .image(handle))
        }
        let clients = drawing.clients(
            of: frame, in: graph,
            hasImage: { painter.gpu.composerClient($0.handle.raw) != nil },
            hasPendingAcquire: pending)
        // Wait for the imports the graph actually reads, independent of
        // which views the host tracks for presentation feedback.
        var waits: [(event: any MTLSharedEvent, value: UInt64)] = []
        for id in graph.clientSurfaceIDs {
            guard let client = painter.gpu.composerClient(id),
                client.event.signaledValue < client.readyValue
            else { continue }
            waits.append((client.event, client.readyValue))
        }
        let conversion = try conversion(for: frame)
        var levels: [FrameGraph.Resource: any MTLTexture] = [:]
        for level in graph.levels {
            let size = CompositionFormat(
                width: level.storage.bounds.width, height: level.storage.bounds.height,
                range: level.storage.range ?? .standard)
            guard
                let image = scratch.scratch(
                    size, longestSide: Self.longestSide, in: stores.storage, make: painter.make)
            else { throw ComposerFailure(.exhausted, isPainted: false) }
            for resource in level.resources { levels[resource] = image }
        }
        let resolved = ContinuousClock.now
        do throws(FrameDraws.Refusal) {
            try draws.draw(
                graph, of: frame.plan, paints: frame.content.paints,
                scale: frame.target.fractionalScale, over: (0, 0, 0, 1)
            ) { contents[$0]?.layout }
        } catch {
            throw ComposerFailure(.unsupported(String(describing: error)), isPainted: false)
        }
        let encoded = ContinuousClock.now
        stores.drew(drawing)
        try painter.submit(as: serial, after: queue.end)
        if let paintings = painter.gpu.unfinishedPaintings { waits.append(paintings) }
        let snapped = ContinuousClock.now
        do {
            try composer.submit(
                draws, as: serial,
                into: target.presentation.map {
                    .drawable(target.texture, residency: $0.residency, admit: $0.admit)
                } ?? .image(target.texture),
                conversion: conversion, waits: waits
            ) { input in
                switch input {
                case .image(.composition): drawing.composition
                case .image(.retained): drawing.retained
                case .image(.filtered): drawing.filtered
                case .image(let resource): levels[resource]
                case .page(let number): stores.paintings.page(number)?.texture
                case .content(let content, let tile):
                    contents[content].flatMap {
                        $0.parts.indices.contains(tile) ? $0.parts[tile].image.texture : nil
                    }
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
        submitted = drawing
        // The host can drain the queue without polling the core. The
        // encoder also retires what completed each time it takes a frame.
        painter.retire(through: composer.completed)
        let finished = ContinuousClock.now
        var timings = RenderFrameTimings()
        timings.planNs = frame.planNs
        timings.damageNs = frame.damageNs
        timings.resourceSummaryNs = frame.plan.resourceSummaryConstructionNs
        timings.accumulatorNs = elapsedNanoseconds(start, settled)
        timings.resolveNs = elapsedNanoseconds(settled, resolved)
        timings.compositeNs = elapsedNanoseconds(resolved, encoded)
        timings.frameSnapNs = elapsedNanoseconds(encoded, snapped)
        timings.submitNs = elapsedNanoseconds(snapped, finished)
        timings.totalNs = elapsedNanoseconds(start, finished)
        return DrawnFrame(
            scene: drawing.scene, graph: graph, clients: clients, written: drawing.written,
            timings: timings)
    }

    private func show(_ image: PaintImage, as content: FrameComposition.Content) {
        contents[content] = Contents.Shown(
            image, width: Int32(image.texture.width), height: Int32(image.texture.height))
    }

    private func resolve(
        _ composition: FrameComposition, frame: PreparedFrame, source: any ComposerSource
    ) throws(ComposerFailure) -> Contents.Resolution {
        for handle in composition.images {
            painter.sources.show(source.picture(handle, outputID: frame.outputID), for: handle)
        }
        var found = stores.paintings.resolve(
            composition, of: frame.plan, paints: frame.content.paints, target: frame.target,
            by: painter, into: &contents)
        for reference in composition.imports {
            let id = reference.handle.raw
            guard reference.role == .content else {
                throw ComposerFailure(.unsupported("texture \(reference.role)"), isPainted: false)
            }
            guard let client = painter.gpu.composerClient(id) else {
                if found == .complete { found = .partial }
                continue
            }
            let color = source.color(ofClientSurface: id)
            guard color.space == .sRGB, color.alpha == .premultiplied else {
                throw ComposerFailure(.unsupported("client color"), isPainted: false)
            }
            show(PaintImage(client.texture), as: .texture(reference))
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
        conversions[output] = nil
        stores.forget(output)
        composer.trim()
    }

    package func relieveMemory() {
        conversions.removeAll()
        composer.trim()
    }

    package func shutdown() {
        painter.discard()
        painter.retire(through: .max)
        conversions.removeAll()
        scratch.removeAll()
        stores.removeAll()
        composer.trim()
    }
}
