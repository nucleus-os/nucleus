#if os(Linux) || os(Android) || os(Windows)
package import FrameExecution
package import FramePlanning
import NucleusGraphics
package import NucleusRendering
package import RenderModel
package import Vulkan
import VulkanC

/// Finds the images a frame's content is shown by.
package protocol FrameInputs: AnyObject {
    /// The image that shows `content`; nil while nothing does.
    func image(of content: FrameComposition.Content) -> CompositionImage?
    /// What a submission that samples the client surface has to wait for; nil
    /// once its producer is done.
    func acquire(ofClientSurfaceID id: UInt64) -> ClientAcquire?
}

/// A client's content that its producer may not have finished.
package struct ClientAcquire {
    package let point: Composer.SemaphorePoint
    /// Keeps the semaphore.
    package let owner: AnyObject

    package init(_ point: Composer.SemaphorePoint, of owner: AnyObject) {
        self.point = point
        self.owner = owner
    }
}

/// Draws what the shared owners prepared with one device's composer. A frame,
/// what its display is given and the copies of it are one submission.
///
/// What cannot be drawn is not submitted in part: every image then holds what
/// it did, and the next frame of the output is drawn whole.
///
/// Only the thread that owns the device's queue uses it.
package final class FrameRenderer {
    /// The display's image, and how it changes hands.
    package struct Target {
        package let image: CompositionImage
        /// What it is used for next; nil to leave it as it was drawn.
        package let handoff: ImageUse?
        package let waits: [Composer.SemaphorePoint]
        package let signals: [Composer.SemaphorePoint]

        package init(
            _ image: CompositionImage, handoff: ImageUse? = nil,
            waits: [Composer.SemaphorePoint] = [], signals: [Composer.SemaphorePoint] = []
        ) {
            self.image = image
            self.handoff = handoff
            self.waits = waits
            self.signals = signals
        }
    }

    /// A copy, and the image it is drawn into.
    package struct CopyTarget {
        package let copy: FrameGraph.Copy
        package let image: CompositionImage
        /// The pointer `copy` says is drawn over it.
        package let cursor: OutputCursor?
        package let handoff: ImageUse?

        package init(
            _ copy: FrameGraph.Copy, into image: CompositionImage, cursor: OutputCursor? = nil,
            handoff: ImageUse? = nil
        ) {
            self.copy = copy
            self.image = image
            self.cursor = cursor
            self.handoff = handoff
        }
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
        case device(CompositionError)
    }

    /// A submitted frame.
    package struct Rendered {
        package let graph: FrameGraph
        package let scene: FrameGraph.Scene
        /// What was written into the display's image; nil for all of it.
        package let written: Region?
        package let clients: FrameClients
        /// The copies that were left out, for want of their pointer.
        package let failedCopies: Set<UInt64>
    }

    package let composer: Composer
    package let stores: FrameStores<CompositionImage, CompositionImage>

    private struct Conversion {
        let pipeline: OutputColorPipeline
        let conversion: OutputConversion
        let hold: ImageStorage.Hold
    }

    /// What each output's colors are converted with.
    private var conversions: [UInt64: Conversion] = [:]
    /// The pointer's pictures. Outputs of different scales show different ones,
    /// and one that moves shows the same few again and again.
    private var pointers = KeptImages<OutputCursor>()
    /// What one submission alone draws into and reads.
    private var scratch = KeptImages<Void>()

    // A submission's own, kept for their storage.
    private var draws = FrameDraws()
    private var contents: [FrameComposition.Content: CompositionImage] = [:]
    /// Why the device could not make an image, where that was no lack of
    /// memory.
    private var fault: CompositionError?

    /// `limits` bound the images it makes. `cachedPipelines` is what
    /// `Composer.pipelineCache` held in an earlier run.
    package init(
        _ device: VulkanDeviceLifetime, limits: ImageStorage.Limits, cachedPipelines: [UInt8] = []
    ) throws(CompositionError) {
        composer = try Composer(device, cachedPipelines: cachedPipelines)
        stores = FrameStores(limits: limits)
    }

    // MARK: - Drawing

    /// Draw `frame` into `target`, and `copies` of it, and submit them as
    /// `serial`. `history` knows what the display's image holds; without it,
    /// all of that is drawn.
    package func render(
        _ frame: PreparedFrame, as serial: UInt64, into target: Target,
        history: FinalPassHistory.Target? = nil, copies: [CopyTarget] = [],
        inputs: some FrameInputs
    ) throws(Failure) -> Rendered {
        precondition(copies.isEmpty || !frame.isDirect, "a frame with copies keeps a composition")
        let isPending = { (id: UInt64) in inputs.acquire(ofClientSurfaceID: id) != nil }
        let begun = stores.begin(frame, into: history, hasPendingAcquire: isPending) { format in
            made { () throws(CompositionError) in
                try composer.makeImage(
                    width: format.width, height: format.height,
                    format: Self.format(of: format.range))
            }
        }
        guard var drawing = begun else { throw discarded(.unavailable) }
        if let group = drawing.scene.group, !Self.supplies(inputs, group.materialize) {
            stores.replay(&drawing)
        }
        var (work, failed) = ready(copies)
        let graph = drawing.graph(
            of: frame,
            target: RegionRect(x: 0, y: 0, width: target.image.width, height: target.image.height),
            copies: work.copies)
        let clients = drawing.clients(
            of: frame, in: graph, hasImage: { inputs.image(of: .texture($0)) != nil },
            hasPendingAcquire: isPending)

        work.images[.composition] = drawing.composition
        work.images[.retained] = drawing.retained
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
        if let use = target.handoff { work.handoffs.append((target.image, use)) }
        work.waits = target.waits
        work.signals = target.signals

        stores.drew(drawing)
        do throws(Failure) {
            try submit(graph, of: frame.plan, over: (0, 0, 0, 1), work, as: serial, inputs)
        } catch { throw discarded(error) }
        settle(submitted: serial, drawing: drawing)
        return Rendered(
            graph: graph, scene: drawing.scene, written: drawing.written, clients: clients,
            failedCopies: failed)
    }

    /// Draw `draft` over transparency and `copies` of that, and submit them as
    /// `serial`. Returns the copies that were left out.
    package func renderOffscreen(
        _ draft: FrameDraft, as serial: UInt64, copies: [CopyTarget], inputs: some FrameInputs
    ) throws(Failure) -> Set<UInt64> {
        // Drafted without a history, it composes everything.
        var (work, failed) = ready(copies)
        let graph = FrameGraph(draft.repair.composition, of: draft.plan, for: work.copies)
        guard let storage = graph.storage[.composition], let image = scratchImage(storage)
        else { throw discarded(.unavailable) }
        work.images[.composition] = image
        do throws(Failure) {
            try submit(graph, of: draft.plan, over: (0, 0, 0, 0), work, as: serial, inputs)
        } catch { throw discarded(error) }
        settle(submitted: serial)
        return failed
    }

    /// Draw `copies` of what is shown between frames, and submit them as
    /// `serial`. Returns those that were left out.
    package func copy(
        _ copies: [CopyTarget], of shown: Shown, as serial: UInt64, inputs: some FrameInputs
    ) throws(Failure) -> Set<UInt64> {
        var (work, failed) = ready(copies)
        let graph: FrameGraph
        switch shown {
        case .client(let buffer): graph = FrameGraph(work.copies, of: .client(buffer))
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
        do throws(Failure) {
            try submit(graph, of: FramePlan(), over: (0, 0, 0, 1), work, as: serial, inputs)
        } catch { throw discarded(error) }
        settle(submitted: serial)
        return failed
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
        stores.storage.relieve()
    }

    // MARK: - Submitting

    /// What a submission takes besides its graph.
    private struct Work {
        var copies: [FrameGraph.Copy] = []
        var images: [FrameGraph.Resource: CompositionImage] = [:]
        var conversion: OutputConversion?
        var waits: [Composer.SemaphorePoint] = []
        var signals: [Composer.SemaphorePoint] = []
        var handoffs: [(image: CompositionImage, use: ImageUse)] = []
    }

    /// The images `copies` take, but for those whose pointer has no picture.
    /// Leaving one out costs the frame nothing.
    private func ready(_ copies: [CopyTarget]) -> (work: Work, failed: Set<UInt64>) {
        var work = Work()
        var failed: Set<UInt64> = []
        for target in copies {
            let copy = target.copy
            if let pointer = copy.pointer, copy.pixels(showing: pointer) != nil {
                guard let cursor = target.cursor, let picture = picture(of: cursor) else {
                    failed.insert(copy.id)
                    continue
                }
                work.images[.copyPointer(copy.id)] = picture
            }
            work.copies.append(copy)
            work.images[.copy(copy.id)] = target.image
            if let use = target.handoff { work.handoffs.append((target.image, use)) }
        }
        return (work, failed)
    }

    private func submit(
        _ graph: FrameGraph, of plan: FramePlan, over background: Float4, _ work: Work,
        as serial: UInt64, _ inputs: some FrameInputs
    ) throws(Failure) {
        defer { contents.removeAll(keepingCapacity: true) }
        for reference in graph.imports {
            contents[.texture(reference)] = inputs.image(of: .texture(reference))
        }
        for producer in graph.producers {
            contents[producer.content] = inputs.image(of: producer.content)
        }
        var waits = work.waits
        var retained: [AnyObject] = []
        for id in graph.clientSurfaceIDs {
            guard contents[.texture(.init(role: .content, handle: .init(raw: id)))] != nil,
                let acquire = inputs.acquire(ofClientSurfaceID: id)
            else { continue }
            waits.append(acquire.point)
            retained.append(acquire.owner)
        }
        do throws(FrameDraws.Refusal) {
            try draws.draw(graph, of: plan, over: background, copies: work.copies) {
                contents[$0].map { .init(width: $0.width, height: $0.height) }
            }
        } catch { throw .refused(error) }
        do throws(CompositionError) {
            try composer.submit(
                draws, as: serial, conversion: work.conversion, waits: waits,
                signals: work.signals, handoffs: work.handoffs, retaining: retained
            ) { source in
                switch source {
                case .content(let content): contents[content]
                case .image(let image): work.images[image]
                }
            }
        } catch {
            guard error == .outOfMemory else { throw .device(error) }
            stores.storage.deviceRefused()
            throw .unavailable
        }
    }

    /// Nothing was submitted. Returns why.
    private func discarded(_ failure: Failure) -> Failure {
        settle(submitted: nil)
        return fault.take().map(Failure.device) ?? failure
    }

    private func settle(
        submitted serial: UInt64?, drawing: FrameDrawing<CompositionImage>? = nil
    ) {
        let isShort = stores.storage.isShort
        pointers.settle(submitted: serial != nil, isShort: isShort)
        scratch.settle(submitted: serial != nil, isShort: isShort)
        stores.settle(submitted: serial, drawing: drawing)
    }

    // MARK: - Images

    private static func format(of range: ContentRange) -> VkFormat {
        switch range {
        case .standard: VK_FORMAT_B8G8R8A8_UNORM
        case .extended: VK_FORMAT_R16G16B16A16_SFLOAT
        }
    }

    /// Whether everything a stationary stack samples is there. One that lacks
    /// something must not be kept.
    private static func supplies(_ inputs: some FrameInputs, _ stack: FrameComposition) -> Bool {
        stack.imports.allSatisfy { inputs.image(of: .texture($0)) != nil }
            && stack.producers.allSatisfy { inputs.image(of: $0.content) != nil }
    }

    private func made<Value>(
        _ make: () throws(CompositionError) -> Value
    ) -> MadeImage<Value> {
        do throws(CompositionError) { return .made(try make()) } catch {
            switch error {
            case .unsupportedSize: return .unsupported
            case .outOfMemory: return .unavailable
            case .missingCommands, .deviceLost, .failed, .missingImage:
                fault = error
                return .unavailable
            }
        }
    }

    /// An image that holds all of `storage`, whose top left corner is its own,
    /// and that nothing else in the submission uses. Its size is rounded up, so
    /// that one of nearly the same size can take its place.
    private func scratchImage(_ storage: FrameGraph.Storage) -> CompositionImage? {
        let (width, height) = (storage.bounds.width, storage.bounds.height)
        let range = storage.range ?? .standard
        let format = Self.format(of: range)
        let kept = scratch.use { _, image, isUsed in
            !isUsed && image.format == format && image.width >= width && image.height >= height
        }
        if let kept { return kept }
        func rounded(_ length: Int32) -> Int32 {
            max(length, min((length + 63) & ~63, composer.longestSide))
        }
        let size = CompositionFormat(width: rounded(width), height: rounded(height), range: range)
        let made = stores.storage.make(.scratch, bytes: size.bytes, need: .required) {
            self.made { () throws(CompositionError) in
                try composer.makeImage(
                    width: size.width, height: size.height, format: format, isScratch: true)
            }
        }
        guard let (image, lease) = made.image else { return nil }
        scratch.add(image, for: (), ImageStorage.Hold(lease, in: stores.storage))
        return image
    }

    /// The image of `cursor`'s pixels, wherever it lies.
    private func picture(of cursor: OutputCursor) -> CompositionImage? {
        // One that shares a kept picture's storage compares without reading.
        let kept = pointers.use { known, _, _ in
            known.width == cursor.width && known.height == cursor.height
                && known.pixels == cursor.pixels
        }
        if let kept { return kept }
        let size = CompositionFormat(width: cursor.width, height: cursor.height, range: .standard)
        precondition(cursor.pixels.count == size.bytes, "a pointer of other than its own size")
        let made = stores.storage.make(.pointer, bytes: size.bytes, need: .required) {
            self.made { () throws(CompositionError) in
                try composer.makeImage(
                    width: size.width, height: size.height, format: Self.format(of: .standard),
                    pixels: cursor.pixels)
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
