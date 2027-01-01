package import RenderModel

/// What one device context keeps from frame to frame, within one bound on
/// memory: what its outputs show, the stationary stack beneath what changes,
/// and the images of paintings.
///
/// Every device draws a frame in the same order. `begin` settles which images
/// take part and what each lacks. The device then finds all that the scene
/// samples, records the passes of the graph and submits them, and `settle`
/// takes what became of the recording.
///
/// `Surface` is whatever the device draws compositions into, and `Sampled`
/// whatever it samples paintings from. Neither outlives the context.
package final class FrameStores<Surface, Sampled> {
    /// What the images may take of the device's memory. What clients lend is
    /// theirs.
    package let storage: ImageStorage
    package let paintings: PaintedImages<Sampled>
    package let compositions: CompositionStore<Surface>
    package let retainedGroup: RetainedGroup<Surface>

    package convenience init(limits: ImageStorage.Limits) {
        self.init(storage: ImageStorage(limits: limits))
    }

    /// `storage` can bound other images of the same device as well.
    package init(storage: ImageStorage, reuse: (any CompositionReuse<Surface>)? = nil) {
        self.storage = storage
        paintings = PaintedImages(storage: storage)
        compositions = CompositionStore(storage: storage, reuse: reuse)
        retainedGroup = RetainedGroup(storage: storage)
    }

    // MARK: - Drawing a frame

    /// Settle how `frame` is drawn into `target`, the display's image, before
    /// anything is made for it; a target without a history is drawn whole.
    /// From here on the frame follows from what it was prepared from and the
    /// images it was given. `hasPendingAcquire` says whether a client's
    /// content still waits for its producer.
    ///
    /// `make` makes every image the drawing keeps, but for the one its materials
    /// are filtered into on a device whose `makeFiltered` makes that.
    ///
    /// Nil when the frame cannot be drawn now, or was prepared for more than
    /// its composition still holds. The recording is then discarded.
    package func begin(
        _ frame: PreparedFrame, into target: FinalPassHistory.Target?,
        hasPendingAcquire: (UInt64) -> Bool,
        makeFiltered: ((CompositionFormat) -> MadeImage<Surface>)? = nil,
        make: (CompositionFormat) -> MadeImage<Surface>
    ) -> FrameDrawing<Surface>? {
        let isFilteredReady =
            if let makeFiltered {
                compositions.prepareFiltered(for: frame, make: makeFiltered)
            } else {
                compositions.prepareFiltered(for: frame, make: make)
            }
        guard isFilteredReady else { return nil }
        let composition: Surface?
        switch compositions.begin(frame, make: make) {
        case .kept(let surface): composition = surface
        case .target: composition = nil
        case nil: return nil
        }
        // The display's image lacks what changed since it was last drawn
        // into, which can be more than the last frame lacks.
        let written: Region?
        var replay = frame.composition
        if frame.cover != nil {
            // Neither image is asked for anything it held, and neither holds
            // a whole frame afterwards.
            written = target?.beginCover(frame.damage.presented) ?? frame.damage.presented
        } else {
            written = target?.begin(
                pipeline: frame.colorPipeline,
                damage: frame.damage.full ? nil : frame.damage.presented)
            if frame.isDirect {
                replay = replay.repairing(written, of: frame.plan, paints: frame.content.paints)
            }
        }
        let group = retainedGroup.prepare(
            frame, hasPendingAcquire: hasPendingAcquire, make: make)
        return FrameDrawing(
            composition: composition,
            filtered: replay.drawsMaterials
                ? compositions.filteredImage(of: frame.outputID) : nil,
            retained: group?.image,
            scene: group.map { .retained($0.work) } ?? .replayed(replay), written: written,
            replay: replay, target: target, outputID: frame.outputID, history: .init(frame.plan))
    }

    /// Something the stationary stack samples is missing. Draw the frame
    /// without it, and never bake the absence into the image it is kept in.
    package func replay(_ drawing: inout FrameDrawing<Surface>) {
        retainedGroup.discard()
        drawing.retained = nil
        drawing.scene = .replayed(drawing.replay)
    }

    /// The recording draws every pass of `drawing`.
    package func drew(_ drawing: FrameDrawing<Surface>) {
        if drawing.scene.composition.repair == nil { compositions.drewWhole(drawing.outputID) }
    }

    /// What became of the recording made since the last one: the device's
    /// queue took it as `serial`, or it was discarded when that is nil, and
    /// filled nothing. `drawing` is the frame it drew, if it drew one. Other
    /// owners of `storage` settle first.
    ///
    /// A device that draws paintings in a submission of their own can have
    /// `painted` them, and still discard what was to show them.
    package func settle(
        submitted serial: UInt64?, painted: UInt64? = nil,
        drawing: FrameDrawing<Surface>? = nil
    ) {
        let isSubmitted = serial != nil
        retainedGroup.settle(submitted: isSubmitted)
        compositions.settle(submitted: isSubmitted)
        paintings.settle(submitted: serial ?? painted)
        // What the owners let go of is accounted for by now.
        storage.settle(submitted: serial ?? painted)
        if isSubmitted, let drawing {
            drawing.target?.submitted()
            compositions.submitted(
                drawing.history, filtered: drawing.scene.composition.filtered, to: drawing.outputID)
        }
    }

    // MARK: - What becomes of an output

    /// `output`'s display accepted the frame submitted last.
    package func accept(_ output: UInt64) { compositions.accept(output) }

    /// `output`'s display never showed the frame submitted last, or shows a
    /// client's buffer in place of any composition.
    package func refuse(_ output: UInt64) {
        retainedGroup.discard(output: output)
        compositions.refuse(output)
    }

    /// Let go of what is kept for `output`, which is gone.
    package func forget(_ output: UInt64) {
        retainedGroup.discard(output: output)
        compositions.forget(output)
        paintings.dropOutput(output)
    }

    /// The device's context is gone, with every image made in it.
    package func removeAll() {
        paintings.removeAll()
        compositions.removeAll()
        retainedGroup.discard()
    }
}

/// What becomes of the images a device context keeps, whatever images those
/// are: all that anyone but the one who draws with them asks of
/// `FrameStores`.
package protocol FrameKeeper: AnyObject {
    var storage: ImageStorage { get }

    /// What `output`'s composition holds for its next frame to build on.
    func history(of output: UInt64) -> CompositionHistory
    /// `frame` draws nothing new, so the output shows it already.
    func adoptUnchanged(_ frame: PreparedFrame)
    func accept(_ output: UInt64)
    func refuse(_ output: UInt64)
    func forget(_ output: UInt64)
    /// Nothing the stationary stack holds may be shown any more.
    func discardRetained()

    /// The pixels of the image that holds all of what `output` shows; nil when
    /// none does.
    func formatShown(by output: UInt64) -> CompositionFormat?
    /// Whether `output`'s last frame was drawn into the display's image.
    func drawsDirectly(_ output: UInt64) -> Bool

    /// What was painted since this was last asked.
    func takePaintWork() -> PaintWork
    /// Let go of all that was painted for a layer.
    func releasePaintings(ofLayer layer: UInt64)
    func removeAll()
}

extension FrameStores: FrameKeeper {
    package func history(of output: UInt64) -> CompositionHistory {
        compositions.history(of: output)
    }

    package func adoptUnchanged(_ frame: PreparedFrame) { compositions.adoptUnchanged(frame) }

    package func discardRetained() { retainedGroup.discard() }

    package func formatShown(by output: UInt64) -> CompositionFormat? {
        compositions.formatShown(by: output)
    }

    package func drawsDirectly(_ output: UInt64) -> Bool { compositions.drawsDirectly(output) }

    package func takePaintWork() -> PaintWork { paintings.takeWork() }

    package func releasePaintings(ofLayer layer: UInt64) {
        paintings.releasePaintings(ofLayer: layer)
    }
}

/// How one frame is drawn: the images that take part, and what each lacked
/// when it was begun.
package struct FrameDrawing<Surface> {
    /// Nil for a frame drawn into the display's image itself.
    package let composition: Surface?
    /// What the output keeps filtered for its materials; nil for a frame that
    /// draws none.
    package let filtered: Surface?
    /// The image of the stationary stack; nil for a scene that uses none.
    package fileprivate(set) var retained: Surface?
    package fileprivate(set) var scene: FrameGraph.Scene
    /// What is written into the display's image; nil for all of it.
    package let written: Region?
    /// The scene without a stationary stack.
    fileprivate let replay: FrameComposition
    fileprivate let target: FinalPassHistory.Target?
    fileprivate let outputID: UInt64
    fileprivate let history: CompositionHistory.Drawing

    /// Every pass that draws `frame`, which this was begun for, into the
    /// display's image, whose pixels are `target`, and serves `copies`.
    package func graph(
        of frame: PreparedFrame, target: RegionRect, copies: [FrameGraph.Copy] = []
    ) -> FrameGraph {
        FrameGraph(
            .init(
                scene, range: frame.compositionRange,
                route: frame.isDirect
                    ? .direct
                    : .composed(
                        repair: written, converts: frame.colorPipeline != nil, copies: copies),
                target: target,
                pointer: frame.cursor.image.map {
                    RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                }, isCover: frame.cover != nil),
            of: frame.plan)
    }

    /// What `frame` shows of its clients when `graph`, which this gave for it,
    /// draws it. `hasImage` says whether the device has an image of a client's
    /// content, and `hasPendingAcquire` whether that waits for its producer.
    package func clients(
        of frame: PreparedFrame, in graph: FrameGraph, hasImage: (PlanTextureReference) -> Bool,
        hasPendingAcquire: (UInt64) -> Bool
    ) -> FrameClients {
        let composed = scene.composition.clientOperations
        let stacked = scene.group?.materialize.clientOperations ?? []
        let contributions = frame.plan.clientDraws.compactMap { draw -> FrameContribution? in
            var view = draw.view
            let content = PlanTextureHandle(raw: view.clientSurfaceID)
            guard hasImage(PlanTextureReference(role: .content, handle: content)) else {
                return nil
            }
            if !composed.contains(draw.operation), !stacked.contains(draw.operation) {
                // An image still shows what an earlier frame drew of it.
                view.path = .retained
            }
            return view
        }
        // A client can appear more than once, each time with a view and a
        // time of its own. It is sampled as one image.
        let drawn = Set(contributions.lazy.filter { $0.path == .sampled }.map(\.clientSurfaceID))
        let sampled = graph.clientSurfaceIDs.filter(drawn.contains)
        return FrameClients(
            contributions: contributions, sampled: sampled,
            acquired: sampled.filter(hasPendingAcquire))
    }
}

/// What a frame shows of its clients.
package struct FrameClients: Sendable {
    /// Each appearance, in the order of the plan.
    package let contributions: [FrameContribution]
    /// The surfaces the recording samples, in the order it first does.
    package let sampled: [UInt64]
    /// Those of them whose producers the submission has to wait for.
    package let acquired: [UInt64]
}
