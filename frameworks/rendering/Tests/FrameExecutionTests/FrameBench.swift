import NucleusGraphics
import NucleusRendering
import RenderModel
import Testing

@testable import FrameExecution
@testable import FramePlanning

/// The shared owners driven as a device's renderer drives them, without a
/// device: a scene, the outputs that show it, and compositions whose images
/// hold nothing until a `SymbolicDevice` draws them.
@MainActor final class FrameBench {
    /// What a device would draw into.
    final class Image {
        let format: CompositionFormat
        /// What each pixel holds, by rows; see `SymbolicDevice`.
        var symbols: [UInt64] = []

        init(_ format: CompositionFormat) { self.format = format }
    }

    /// What the bench holds of the content its frames draw.
    final class Content: HeldContent {
        var images: [UInt64: UInt64] = [:]
        var clients: [UInt64: UInt64] = [:]
        var range = ContentRange.standard
        private(set) var stores: FrameStores<Image, Image>
        var storage: ImageStorage { stores.storage }
        var compositions: CompositionStore<Image> { stores.compositions }

        private let sharesPages: Bool

        init(limits: ImageStorage.Limits, sharesPages: Bool) {
            self.sharesPages = sharesPages
            stores = FrameStores(limits: limits, sharesPages: sharesPages)
        }

        /// The context is gone, and a new one starts with nothing.
        func loseContext() {
            stores.removeAll()
            stores = FrameStores(limits: storage.limits, sharesPages: sharesPages)
        }

        func imageRevision(outputID: UInt64) -> UInt64 { images[outputID] ?? 0 }

        func clientGenerations(
            _ clientSurfaceIDs: some Sequence<UInt64>
        ) -> [UInt64: UInt64?] {
            clientSurfaceIDs.reduce(into: [:]) { $0[$1] = .some(clients[$1]) }
        }

        func contentRange(of draft: FrameDraft) -> ContentRange { range }

        func compositionHistory(outputID: UInt64) -> CompositionHistory {
            compositions.history(of: outputID)
        }
    }

    /// The client under the scene's stationary layers.
    nonisolated static let client: UInt64 = 41

    let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
    let admission = FrameAdmission()
    let content: Content
    let scene = CompiledScene()
    private(set) var submissions = SubmissionLedger()
    private(set) var publication: ScenePublication
    /// The layers the scene adopted last dropped.
    private(set) var dropped: Set<UInt64> = []
    private(set) var records: [FrameRecord] = []

    /// A client's surface, a translucent layer over all of it and a small
    /// translucent one that moves, on `outputs` of `side` pixels, `scale` to a
    /// point, whose images take no more than `limits`. Small paintings share
    /// pages where `sharesPages`.
    init(
        outputs: [UInt64] = [1], side: UInt32 = 64, scale: Double = 1,
        limits: ImageStorage.Limits = .init(deviceBytes: 0, stackSaving: 1),
        sharesPages: Bool = false
    ) throws {
        content = Content(limits: limits, sharesPages: sharesPages)
        var setup = Transaction(contextId: compositorContextId)
        let extent = Float(side)
        var base = Self.layer(1, w: extent, h: extent)
        base.initialContent = .external(ClientSurfaceID(raw: UInt32(Self.client)))
        var middle = Self.layer(2, w: extent, h: extent)
        middle.visualStyle = VisualStyle(backgroundColor: Color(0.2, 0.4, 0.6, 0.4))
        var window = Self.layer(3, x: 4, y: 8, w: 24, h: 28)
        window.visualStyle = VisualStyle(backgroundColor: Color(0.8, 0.2, 0.4, 0.6))
        setup.created = [base, middle, window]
        setup.inserted = (1...3).map { LayerInserted(nodeId: $0, parentId: 0, index: .max) }
        try store.ingest(setup).get()
        publication = ScenePublication(scene: try #require(store.publish()), elapsedNs: 0)
        content.clients[Self.client] = 1
        admission.frames.listener = { [weak self] record in
            MainActor.assumeIsolated { self?.records.append(record) }
        }
        for output in outputs {
            admission.attach(
                outputID: output, target: Self.target(output, side: side, scale: scale))
        }
        dropped = admission.adopt(publication.scene)
    }

    nonisolated static func layer(
        _ id: UInt64, x: Float = 0, y: Float = 0, w: Float, h: Float
    ) -> LayerCreated {
        LayerCreated(
            nodeId: id, kind: .container, position: Point2D(x: x, y: y),
            anchorPoint: Point2D(x: 0, y: 0), opacity: 1, bounds: Bounds(w: w, h: h))
    }

    nonisolated static func target(
        _ output: UInt64, side: UInt32 = 64, scale: Double = 1
    ) -> RenderTarget {
        var target = RenderTargetAssembly.make(
            .init(
                outputId: output,
                logicalRect: .init(width: Double(side) / scale, height: Double(side) / scale),
                pixelSize: .init(width: side, height: side), fractionalScale: scale))
        // A material takes in a part of so small an output, and not all of it.
        target.materialBlur = DualKawase(levels: 1, offset: 1)
        return target
    }

    // MARK: - The scene

    /// Publish the scene with `edits` and adopt it.
    func publish(
        lock: [UInt64: Set<ContextID>]? = nil, lockGeneration: UInt64 = 0,
        _ edits: (inout Transaction) -> Void = { _ in }
    ) throws {
        var change = Transaction(contextId: compositorContextId)
        edits(&change)
        try store.ingest(change).get()
        let scene = try #require(
            store.publish(lockComposition: lock, lockGeneration: lockGeneration))
        publication = ScenePublication(scene: scene, elapsedNs: 0)
        dropped = admission.adopt(scene)
    }

    /// Move the small layer to `x`.
    func move(to x: Float) throws {
        try publish { change in
            var update = LayerPropertyUpdate(nodeId: 3)
            update.position = Point2D(x: x, y: 8)
            change.propertyUpdates = [update]
        }
    }

    // MARK: - Frames

    func start(
        _ output: UInt64 = 1, isReady: Bool = true, wantsFrame: Bool = false
    ) -> FrameAdmission.Start {
        admission.start(
            outputID: output, scene: publication.scene,
            imageRevision: content.imageRevision(outputID: output), isReady: { isReady },
            wantsFrame: { wantsFrame })
    }

    func claim(
        _ output: UInt64 = 1, for due: FrameAdmission.DueFrame? = nil, isWhole: Bool = false,
        copies: [UInt64] = []
    ) -> FrameClaim? {
        admission.claim(
            outputID: output, due, of: publication, isWhole: isWhole, holding: content
        ) {
            scene.update(publication.scene, paints: store.resourceHost.paintContents)
            return FrameAdmission.ClaimFacts(
                scene: scene.view, resourceHost: store.resourceHost, nextContentGeneration: 2,
                copies: copies, cursor: CursorComposition(), scansOut: false)
        }
    }

    /// `isDirect` says the display's images hold what is drawn into them.
    func finish(_ claim: FrameClaim, isDirect: Bool = false) -> PreparedFrame? {
        admission.finish(
            claim.draft(), of: claim, holding: content, displayConverts: { _ in false },
            targetHolds: { _ in isDirect })
    }

    func prepare(
        _ output: UInt64 = 1, isWhole: Bool = false, copies: [UInt64] = [],
        isDirect: Bool = false
    ) throws -> PreparedFrame {
        let claim = try #require(claim(output, isWhole: isWhole, copies: copies))
        return try #require(finish(claim, isDirect: isDirect))
    }

    /// Submit what was drawn for `frame`, as `drawing` if the stores began it,
    /// and give it to its display.
    @discardableResult func offer(
        _ frame: PreparedFrame, drawing: FrameDrawing<Image>? = nil,
        commits: [UInt64: ContinuousClock.Instant] = [:]
    ) -> (offer: FrameOffer, dropped: Set<UInt64>) {
        let output = frame.outputID
        let serial = submissions.allocate()
        let submission = SubmissionIdentity(context: 1, serial: serial)
        submissions.submitted(serial, at: .now)
        content.stores.settle(submitted: serial, drawing: drawing)
        if drawing == nil { content.compositions.submitted(frame.plan.drawn, to: output) }
        admission.noteSubmission(outputID: output, as: submission)
        let offer = FrameOffer(
            outputID: output, serial: serial, revision: frame.generations.scene)
        let recorded = RecordedFrame(
            offer: offer, submission: submission, contributions: [], acquiredClientSurfaceIDs: [],
            changed: nil, written: nil, cover: nil)
        let dropped = admission.present(
            offer,
            composed: ComposedFrame(
                frame: recorded, copies: frame.copies, damage: [], commits: commits),
            cover: nil)
        return (offer, dropped)
    }

    /// The display's answer to `offer`.
    @discardableResult func answer(
        _ offer: FrameOffer, _ ending: FrameEnding = .accepted
    ) -> FrameAdmission.Settlement? {
        guard let settled = admission.settle(offer, as: ending) else { return nil }
        if settled.isAccepted {
            content.stores.accept(offer.outputID)
        } else {
            content.stores.refuse(offer.outputID)
        }
        return settled
    }

    /// What was recorded since the last submission is not submitted.
    func discardRecording() { content.stores.settle(submitted: nil) }

    /// Of what was recorded, only the paintings are submitted. Returns as what.
    func submitPaintings() -> UInt64 {
        let serial = submissions.allocate()
        submissions.submitted(serial, at: .now)
        content.stores.settle(submitted: nil, painted: serial)
        return serial
    }

    /// The device finishes what it was given through `serial`, or all of it.
    func finishWork(through serial: UInt64? = nil) {
        content.storage.finished(
            through: submissions.finished(through: serial ?? submissions.lastSubmitted))
    }

    /// Prepare a frame, draw it into the composition it asks for and have it
    /// accepted.
    @discardableResult func show(
        _ output: UInt64 = 1, copies: [UInt64] = [], isDirect: Bool = false
    ) throws -> PreparedFrame {
        let frame = try prepare(output, copies: copies, isDirect: isDirect)
        _ = try #require(content.compositions.begin(frame) { .made(Image($0)) })
        if frame.damage.full { content.compositions.drewWhole(output) }
        answer(offer(frame).offer)
        return frame
    }
}
