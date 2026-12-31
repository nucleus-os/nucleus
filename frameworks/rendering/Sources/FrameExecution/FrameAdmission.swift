package import FramePlanning
package import NucleusGraphics
package import NucleusRendering
package import RenderModel

/// What a renderer holds of the content its frames draw, against which a
/// prepared frame is checked.
package protocol HeldContent {
    /// Advances when a decoded image that `outputID` draws arrives, goes or
    /// changes.
    func imageRevision(outputID: UInt64) -> UInt64
    /// The generation of each client surface's content, as a frame would
    /// sample it now; nil for one that has none.
    func clientGenerations(_ clientSurfaceIDs: some Sequence<UInt64>) -> [UInt64: UInt64?]
    /// The colors of everything `draft` draws, once decoded and imported.
    func contentRange(of draft: FrameDraft) -> ContentRange
    /// What `outputID`'s composition holds.
    func compositionHistory(outputID: UInt64) -> CompositionHistory
}

/// Decides which frame each output of a renderer takes next, and what
/// becomes of it. An output has one frame at a time: claimed while it is
/// prepared, then offered while its display decides on it. The display's one
/// answer settles what the frame was to show, the damage it repairs and the
/// attempt it was, or a withdrawal does, once.
///
/// It names no device and survives the loss of one. The renderer says what
/// it holds, and does to its own images what the answers here come to, so
/// every host follows the same rules.
package final class FrameAdmission {
    private struct Output {
        /// Nil until the output is attached. Its colors can come first.
        var target: RenderTarget?
        var color: (state: OutputColorState, targetBits: Int)?
        var adjustment = OutputColorAdjustment()
        /// What the output's host reports of the display it shows on, which
        /// its own color state cannot know: an application window's.
        var headroom: Float?
        /// `scanoutSpace`, once asked for.
        var scanoutSpace: SurfaceColorSpace??
        /// Whether the output must show a frame, whatever changed.
        var owesFrame = false
        var claim: HeldClaim?
        var offered: OfferedFrame?
        var shown = ShownContent.composition
        /// Counts the frames shown, which numbers frame copies.
        var shownFrames: UInt64 = 0

        var colorPipeline: OutputColorPipeline? {
            color.map {
                OutputColorPipeline(
                    color: $0.state, nightLightKelvin: adjustment.nightLightKelvin,
                    gammaRamp: adjustment.gammaRamp, targetBits: $0.targetBits)
            }
        }

        /// The headroom images with a gain map render to.
        var usedHeadroom: Float { headroom ?? Float(color?.state.headroom ?? 1) }
    }

    /// What is kept of a claim until its frame goes to its display or comes
    /// to nothing.
    private struct HeldClaim {
        let id: UInt64
        let binding: OutputPresentationLedger.Binding
        /// Whether the output owed a frame, which it still does if the claim
        /// comes to nothing.
        let owedFrame: Bool
        /// The attempt the claim is for, until it ends or its frame is
        /// offered; nil while nothing records.
        var attempt: FrameAttempt?
        /// The layers later scenes dropped. The frame can still draw them, and
        /// what is cached for them then goes after the frame.
        var dropped: Set<UInt64> = []
    }

    /// A frame whose display has not answered, with what its answer settles.
    private struct OfferedFrame {
        let offer: FrameOffer
        let binding: OutputPresentationLedger.Binding
        let attempt: FrameAttempt?
        /// Nil where nothing was drawn for the frame.
        let composed: ComposedFrame?
        /// What the output shows once the frame is accepted.
        let content: ShownContent
        let owedFrame: Bool
    }

    private var outputs: [UInt64: Output] = [:]
    private var ledger = OutputPresentationLedger()
    private var claims: UInt64 = 0
    /// Advances with each context the renderer draws with. A frame prepared
    /// for one names what no other holds.
    private var device: UInt64 = 0
    /// What becomes of each attempt, while something records it.
    package var frames = FrameRecorder()
    /// When each client surface was committed, until every output shows it.
    private var commits: [UInt64: ContinuousClock.Instant] = [:]
    private var commitsShown: [UInt64: ContinuousClock.Instant] = [:]

    /// The revision of the scene adopted last, and the contexts and layers
    /// each output enters it by.
    package private(set) var adoptedRevision: UInt64 = 0
    private var rootContexts: [UInt64: [ContextID]] = [:]
    private var rootLayers: [UInt64: [UInt64]] = [:]
    /// The contexts each output may show while the session is locked; nil
    /// while it is not. An output without an entry shows nothing. Every frame
    /// composes through it, so no unlocked pixel reaches a display whichever
    /// scene drew it. See `PresentationWalk`.
    package private(set) var lockComposition: [UInt64: Set<ContextID>]?
    /// Which lock composition that is. A lock can begin without damaging the
    /// scene, since what it hides stays in it. A change draws every output
    /// once more and revokes the frames prepared before it.
    package private(set) var lockGeneration: UInt64 = 0

    package init() {}

    // MARK: - Outputs

    /// The attached outputs.
    package var outputIDs: [UInt64] { outputs.filter { $0.value.target != nil }.map(\.key) }

    package func target(outputID: UInt64) -> RenderTarget? { outputs[outputID]?.target }

    /// Attach `outputID`, or start it over with `target`. Any frame it had was
    /// withdrawn, and its next is drawn whole. It keeps the colors it was
    /// given.
    package func attach(outputID: UInt64, target: RenderTarget) {
        var output = outputs[outputID] ?? Output()
        precondition(output.claim == nil && output.offered == nil, "its frame is withdrawn first")
        output.target = target
        output.owesFrame = true
        // No number it had earlier, here or in another renderer, names a
        // frame again.
        output.shownFrames = .random(in: 1...(.max >> 1))
        outputs[outputID] = output
        ledger.attach(outputID)
    }

    /// Move or rescale an attached output, which keeps its pixel size. Its
    /// next frame is drawn whole.
    package func updateTarget(outputID: UInt64, _ target: RenderTarget) {
        guard outputs[outputID]?.target != nil else { return }
        outputs[outputID]?.target = target
        outputs[outputID]?.owesFrame = true
    }

    /// Forget `outputID`, whose frame was withdrawn.
    package func detach(outputID: UInt64) {
        precondition(
            outputs[outputID]?.claim == nil && outputs[outputID]?.offered == nil,
            "its frame is withdrawn first")
        outputs[outputID] = nil
        ledger.detach(outputID)
        finishShownRevision()
    }

    /// Have every output draw whole next: what their images held is gone.
    package func oweEveryOutput() {
        for id in outputIDs { outputs[id]?.owesFrame = true }
    }

    // MARK: - Output color

    /// Convert `outputID`'s frames for a display showing `color`, into
    /// buffers of `targetBits` per component. Nil shows its composition as it
    /// is.
    package func setColor(
        outputID: UInt64, _ color: (state: OutputColorState, targetBits: Int)?
    ) {
        let current = outputs[outputID]?.color
        guard current?.state != color?.state || current?.targetBits != color?.targetBits else {
            return
        }
        change(outputID) { $0.color = color }
    }

    package func setAdjustment(outputID: UInt64, _ adjustment: OutputColorAdjustment) {
        guard outputs[outputID, default: Output()].adjustment != adjustment else { return }
        change(outputID) { $0.adjustment = adjustment }
    }

    /// Render images with a gain map on `outputID` for a display whose
    /// brightest color is `headroom` times standard white.
    package func setHeadroom(outputID: UInt64, _ headroom: Float) {
        let headroom = headroom.isFinite ? max(1, headroom) : 1
        guard outputs[outputID]?.headroom != headroom else { return }
        change(outputID) { $0.headroom = headroom }
    }

    /// The colors of `outputID`'s frames change, so its next is drawn whole.
    private func change(_ outputID: UInt64, _ body: (inout Output) -> Void) {
        var output = outputs[outputID] ?? Output()
        body(&output)
        output.scanoutSpace = nil
        output.owesFrame = true
        outputs[outputID] = output
    }

    /// What `outputID`'s final pass converts with; nil when it has none.
    package func colorPipeline(outputID: UInt64) -> OutputColorPipeline? {
        outputs[outputID]?.colorPipeline
    }

    package func headroom(outputID: UInt64) -> Float { outputs[outputID]?.usedHeadroom ?? 1 }

    /// `outputID`'s `OutputColorPipeline.scanoutSpace`; sRGB for an output
    /// without a final pass.
    package func scanoutSpace(outputID: UInt64) -> SurfaceColorSpace? {
        guard let output = outputs[outputID] else { return .sRGB }
        if let known = output.scanoutSpace { return known }
        let space: SurfaceColorSpace? =
            if let pipeline = output.colorPipeline { pipeline.scanoutSpace } else { .sRGB }
        outputs[outputID]?.scanoutSpace = .some(space)
        return space
    }

    // MARK: - The scene

    /// Take `scene` as what frames show from now on: the roots each output
    /// enters it by, its lock composition and its damage for every output.
    /// Every scene is adopted, also one for an output that cannot draw it, so
    /// none misses a revision's damage. Returns the layers it dropped.
    package func adopt(_ scene: RenderSnapshot) -> Set<UInt64> {
        for id in outputIDs
        where scene.rootContexts[id] != rootContexts[id] || scene.rootLayers[id] != rootLayers[id] {
            outputs[id]?.owesFrame = true
        }
        rootContexts = scene.rootContexts
        rootLayers = scene.rootLayers
        adoptedRevision = scene.revision
        lockComposition = scene.lockComposition
        lockGeneration = scene.lockGeneration
        ledger.publish(scene)
        let dropped = scene.changed.filter { !scene.tree.layers.contains($0) }
        for id in outputs.keys { outputs[id]?.claim?.dropped.formUnion(dropped) }
        return dropped
    }

    package func needsAnimation(_ id: UInt64, scene: RenderSnapshot, content: some HeldContent)
        -> Bool
    {
        guard outputs.count > 1, let target = outputs[id]?.target,
            let plan = content.compositionHistory(outputID: id).previous
        else { return true }
        return !plan.excludesMotion(in: scene, on: target, outputID: id)
    }

    /// Another frame can drain a decode before its wake is delivered.
    package func needsResources(_ id: UInt64, imageRevision: UInt64) -> Bool {
        ledger.needsResourceGeneration(
            ResourceGeneration(device: device, images: imageRevision), outputID: id)
    }

    /// A previously accepted window plan proves that this publication
    /// cannot affect its pixels. Consume only an adjacent delta, under
    /// the same binding and resource generations as the displayed frame.
    package func settleIndependentWindow(
        _ id: UInt64, scene: RenderSnapshot, content: some HeldContent
    ) -> Bool {
        guard let output = outputs[id], let target = output.target, !output.owesFrame,
            output.claim == nil, output.offered == nil, scene.lockComposition == nil,
            scene.revision == adoptedRevision, scene.lockGeneration == lockGeneration,
            let entry = ledger.entries[id], let binding = entry.binding,
            entry.offer == nil, !entry.fullRepair, entry.publishedRevision == scene.revision,
            entry.treeRevision == scene.baseRevision || entry.treeRevision == scene.revision,
            entry.lockGeneration == scene.lockGeneration,
            entry.resourceGeneration
                == ResourceGeneration(device: device, images: content.imageRevision(outputID: id)),
            let plan = content.compositionHistory(outputID: id).previous,
            plan.excludesChanges(in: scene, on: target, outputID: id, damaged: entry.damage.keys)
        else { return false }
        ledger.offer(
            binding, treeRevision: scene.revision, lockGeneration: scene.lockGeneration,
            resourceGeneration: entry.resourceGeneration)
        ledger.settle(binding, accepted: true)
        finishShownRevision()
        return true
    }

    /// Whether every output shows `revision`, the latest one adopted. No
    /// output at all shows nothing.
    package func everyOutputShows(_ revision: UInt64) -> Bool {
        revision == adoptedRevision && ledger.everyOutputShows(revision)
    }

    // MARK: - Client commits

    /// `clientSurfaceID` was committed at `instant`; nil forgets it.
    package func noteCommit(_ clientSurfaceID: UInt64, at instant: ContinuousClock.Instant?) {
        commits[clientSurfaceID] = instant
    }

    /// When each of `clientSurfaceIDs` was committed, of those that some
    /// output has yet to show.
    package func commits(
        of clientSurfaceIDs: some Sequence<UInt64>
    ) -> [UInt64: ContinuousClock.Instant] {
        clientSurfaceIDs.reduce(into: [:]) { $0[$1] = commits[$1] }
    }

    /// Removing the last output that lags can also finish the revision.
    private func finishShownRevision() {
        guard everyOutputShows(adoptedRevision) else { return }
        for (id, instant) in commitsShown where commits[id] == instant { commits[id] = nil }
        commitsShown.removeAll(keepingCapacity: true)
    }

    // MARK: - Starting a frame

    /// A frame an output takes now.
    package struct DueFrame {
        fileprivate let binding: OutputPresentationLedger.Binding
        fileprivate let attempt: FrameAttempt?
        fileprivate let resources: ResourceGeneration
        /// Whether the output owes a frame that changes nothing it shows.
        package let isForced: Bool
        /// Whether what the output lacks is not known, so that all of it is
        /// drawn.
        package let isWhole: Bool
    }

    package enum Start {
        /// The output takes no frame now.
        case none(OutputRenderOutcome)
        case due(DueFrame)
    }

    /// Whether `outputID` takes a frame of `scene` now. An output that shows
    /// all of it does only when it owes one or `wantsFrame`. While the
    /// session is locked each output draws continuously, and it draws once
    /// more when a lock begins or ends, whatever its display had to wait for.
    package func start(
        outputID: UInt64, scene: RenderSnapshot, imageRevision: UInt64,
        isReady: () -> Bool, wantsFrame: () -> Bool
    ) -> Start {
        let attempt = frames.start(output: outputID, revision: scene.revision)
        func none(_ outcome: OutputRenderOutcome, _ ending: FrameEnding) -> Start {
            frames.end(attempt, ending)
            return .none(outcome)
        }
        guard let output = outputs[outputID], output.claim == nil, output.offered == nil,
            let binding = ledger.entries[outputID]?.binding, isReady()
        else { return none(.blocked, .blocked) }
        // What changed since, and what may be seen, is known for the scene
        // adopted last alone.
        guard scene.revision == adoptedRevision, scene.lockGeneration == lockGeneration else {
            return none(.failed(.planning), .failed(.planning))
        }
        let resources = ResourceGeneration(device: device, images: imageRevision)
        let invalidation = ledger.invalidation(
            outputID: outputID, treeRevision: scene.revision,
            lockGeneration: scene.lockGeneration, resourceGeneration: resources)
        let isForced = scene.lockComposition != nil || invalidation.forceFullDamage
        guard
            invalidation.treeRevisionChanged || isForced || output.owesFrame || wantsFrame()
        else { return none(.unchanged, .unchanged) }
        return .due(
            DueFrame(
                binding: binding, attempt: attempt, resources: resources,
                isForced: isForced, isWhole: invalidation.forceFullDamage))
    }

    /// An attempt at a frame that found no renderer to draw with.
    package func noteUnavailable(outputID: UInt64, revision: UInt64) {
        frames.end(frames.start(output: outputID, revision: revision), .failed(.unavailable))
    }

    /// What the renderer adds to a claim.
    package struct ClaimFacts {
        /// The scene the claim is of, compiled.
        package var scene: CompiledView
        package var resourceHost: SwiftResourceHost
        /// The first content generation not yet given out.
        package var nextContentGeneration: UInt64
        /// The waiting copies the frame may serve.
        package var copies: [UInt64]
        /// The pointer drawn over the composition.
        package var cursor: CursorComposition
        /// Whether the display may show a client's buffer under the frame.
        package var scansOut: Bool
        /// See `FramePlanRequest.drawnApart`.
        package var drawnApart: Set<UInt64>

        package init(
            scene: CompiledView, resourceHost: SwiftResourceHost, nextContentGeneration: UInt64,
            copies: [UInt64], cursor: CursorComposition, scansOut: Bool,
            drawnApart: Set<UInt64> = []
        ) {
            self.drawnApart = drawnApart
            self.scene = scene
            self.resourceHost = resourceHost
            self.nextContentGeneration = nextContentGeneration
            self.copies = copies
            self.cursor = cursor
            self.scansOut = scansOut
        }
    }

    /// Claim `outputID`'s next frame of the adopted `publication` before any
    /// target exists, for `due` or, without it, as an attempt of its own.
    /// `isWhole` draws all of it. The frame takes the output's damage. Nil,
    /// with the attempt ended, where the output takes no frame now or the
    /// renderer has no context to hold content with. `facts` is asked for only
    /// where it does, and brings what the renderer holds up to the scene.
    package func claim(
        outputID: UInt64, _ due: DueFrame? = nil, of publication: ScenePublication,
        isWhole: Bool = false, holding content: (some HeldContent)?, facts: () -> ClaimFacts
    ) -> FrameClaim? {
        let scene = publication.scene
        let attempt =
            if let due { due.attempt } else {
                frames.start(output: outputID, revision: scene.revision)
            }
        guard let content, let output = outputs[outputID], output.claim == nil,
            output.offered == nil, let shown = frameOutput(outputID),
            let pending = ledger.entries[outputID], let binding = pending.binding
        else {
            frames.end(attempt, .failed(.planning))
            return nil
        }
        let facts = facts()
        let owed = output.owesFrame
        let target = shown.target
        let request = FramePlanRequest(
            snapshot: scene, damage: pending.damage, target: target,
            frame: FrameInfo(
                outputId: outputID, width: target.pixelSize.width,
                height: target.pixelSize.height, scale: target.scale,
                fullDamage: isWhole || due?.isWhole == true || pending.fullRepair || owed),
            publicationNs: publication.elapsedNs,
            history: content.compositionHistory(outputID: outputID), cursor: facts.cursor,
            drawnApart: facts.drawnApart)
        // Compiling the scene can have changed the images it draws since the
        // frame was due.
        ledger.offer(
            binding, treeRevision: scene.revision, lockGeneration: scene.lockGeneration,
            resourceGeneration: ResourceGeneration(
                device: device, images: content.imageRevision(outputID: outputID)))
        claims &+= 1
        outputs[outputID]?.owesFrame = false
        outputs[outputID]?.claim = HeldClaim(
            id: claims, binding: binding, owedFrame: owed, attempt: attempt)
        return FrameClaim(
            id: claims, request: request, scene: facts.scene, resourceHost: facts.resourceHost,
            output: shown, device: device, nextContentGeneration: facts.nextContentGeneration,
            isForced: due?.isForced == true || owed,
            scansOut: facts.scansOut && scene.lockComposition == nil, copies: facts.copies)
    }

    // MARK: - A claimed frame

    /// Whether an output's frame is being prepared.
    package var preparesFrame: Bool { outputs.values.contains { $0.claim != nil } }

    /// Whether `outputID`'s frame is being prepared.
    package func preparesFrame(outputID: UInt64) -> Bool { outputs[outputID]?.claim != nil }

    /// Whether `claim` still is its output's, and has not come to nothing.
    package func holds(_ claim: FrameClaim) -> Bool {
        outputs[claim.outputID]?.claim?.id == claim.id
    }

    /// `draft` as the frame of `claim`, with the content the renderer holds.
    /// `displayConverts` says whether the display converts a composition of
    /// the colors it is given, in place of the output's final pass.
    /// `targetHolds` says whether a frame of those colors can be drawn into
    /// the display's image itself. Nil once the claim came to nothing or what
    /// the frame may show moved on.
    package func finish(
        _ draft: FrameDraft, of claim: FrameClaim, holding content: some HeldContent,
        displayConverts: (ContentRange) -> Bool, targetHolds: (ContentRange) -> Bool
    ) -> PreparedFrame? {
        guard holds(claim) else { return nil }
        let scene = claim.request.snapshot
        let range = content.contentRange(of: draft)
        let prepared = draft.prepared(
            with: FrameDraft.Facts(
                generations: FrameGenerations(
                    scene: scene.revision, lock: scene.lockGeneration, output: claim.output,
                    images: content.imageRevision(outputID: claim.outputID),
                    clients: content.clientGenerations(
                        draft.plan.resourceSummary.clientSurfaceIDs),
                    device: claim.device),
                contentRange: range,
                colorPipeline: claim.output.colorPipeline.flatMap {
                    displayConverts(range) ? nil : $0
                },
                copies: claim.copies, targetHoldsComposition: targetHolds(range)))
        return staleness(of: prepared, holding: content) == nil ? prepared : nil
    }

    /// How `outputID` shows its frames now; nil once it is gone.
    private func frameOutput(_ outputID: UInt64) -> FrameOutput? {
        guard let output = outputs[outputID], var target = output.target else { return nil }
        target.headroom = output.usedHeadroom
        return FrameOutput(
            binding: ledger.entries[outputID]?.binding, target: target,
            colorPipeline: output.colorPipeline)
    }

    /// Why `frame` may no longer be drawn; nil while nothing that decides
    /// what it may show, or what its composition lacks, has moved on. A
    /// renderer without a context holds no content.
    package func staleness(
        of frame: PreparedFrame, holding content: (some HeldContent)?
    ) -> FrameGenerations.Staleness? {
        guard let content else { return .device }
        return frame.generations.staleness(
            against: FrameGenerations(
                scene: adoptedRevision, lock: lockGeneration, output: frameOutput(frame.outputID),
                images: content.imageRevision(outputID: frame.outputID),
                clients: content.clientGenerations(frame.generations.clients.keys),
                device: device,
                history: content.compositionHistory(outputID: frame.outputID).generation))
    }

    /// The renderer draws with another context, or with none.
    package func contextChanged() { device &+= 1 }

    /// The device's queue took the work of `outputID`'s claimed frame.
    package func noteSubmission(outputID: UInt64, as submission: SubmissionIdentity) {
        frames.submit(outputs[outputID]?.claim?.attempt, as: submission)
    }

    /// The attempt of `outputID`'s claim ends, whatever becomes of the claim.
    /// The first ending counts.
    package func endAttempt(outputID: UInt64, _ ending: FrameEnding) {
        guard let attempt = outputs[outputID]?.claim?.attempt.take() else { return }
        frames.end(attempt, ending)
    }

    /// The claimed frame of `outputID` comes to nothing, if it has one: the
    /// output still lacks what it was to show. `ending` is how its attempt
    /// ends, unless it has. Returns the layers later scenes dropped, which
    /// nothing draws any more.
    package func release(outputID: UInt64, as ending: FrameEnding = .withdrawn) -> Set<UInt64> {
        endAttempt(outputID: outputID, ending)
        guard let claim = outputs[outputID]?.claim.take() else { return [] }
        ledger.settle(claim.binding, accepted: false)
        if claim.owedFrame { outputs[outputID]?.owesFrame = true }
        return claim.dropped
    }

    /// The output already shows what its claimed frame would. Returns what
    /// `release` does.
    package func settleUnchanged(outputID: UInt64) -> Set<UInt64> {
        endAttempt(outputID: outputID, .unchanged)
        let claim = outputs[outputID]?.claim.take()
        ledger.settle(claim?.binding, accepted: true)
        finishShownRevision()
        return claim?.dropped ?? []
    }

    // MARK: - An offered frame

    /// Whether an output's frame is being prepared or decided on.
    package var awaitsFrame: Bool {
        outputs.values.contains { $0.claim != nil || $0.offered != nil }
    }

    /// The frame `outputID`'s display decides on.
    package func offer(outputID: UInt64) -> FrameOffer? { outputs[outputID]?.offered?.offer }

    /// Whether that frame was drawn, in whole or as what covers a client.
    package func offersComposition(outputID: UInt64) -> Bool {
        outputs[outputID]?.offered?.composed != nil
    }

    /// The claimed frame goes to its output's display as `offer`. Until
    /// `settle`, the output shows what it did, and what changed since the
    /// claim is damage for the frame after this one. `cover` says what lies
    /// over the client it shows, if it shows one. Returns what `release`
    /// does.
    package func present(
        _ offer: FrameOffer, composed: ComposedFrame?, cover: ShownCover?
    ) -> Set<UInt64> {
        guard var output = outputs[offer.outputID], let claim = output.claim,
            output.offered == nil
        else { preconditionFailure("an output decides on one frame at a time") }
        output.claim = nil
        output.offered = OfferedFrame(
            offer: offer, binding: claim.binding, attempt: claim.attempt, composed: composed,
            content: cover.map { .covered($0) } ?? .composition, owedFrame: claim.owedFrame)
        outputs[offer.outputID] = output
        return claim.dropped
    }

    /// `client`'s buffer goes to its output's display as `offer`'s frame of
    /// `scene`, which nothing prepares.
    package func present(
        _ offer: FrameOffer, client: UInt64, for due: DueFrame, of scene: RenderSnapshot
    ) {
        guard var output = outputs[offer.outputID], output.claim == nil, output.offered == nil
        else { preconditionFailure("an output decides on one frame at a time") }
        output.offered = OfferedFrame(
            offer: offer, binding: due.binding, attempt: due.attempt, composed: nil,
            content: .client(client), owedFrame: output.owesFrame)
        output.owesFrame = false
        outputs[offer.outputID] = output
        ledger.offer(
            due.binding, treeRevision: offer.revision, lockGeneration: scene.lockGeneration,
            resourceGeneration: due.resources)
    }

    /// What an answer came to, for the renderer to do the same to its images
    /// and copies.
    package struct Settlement {
        package let isAccepted: Bool
        package let composed: ComposedFrame?
        /// What the output shows now, where the frame was accepted.
        package let content: ShownContent
    }

    /// The display's one answer to `offer`, or the end the renderer made of
    /// it. Nil, changing nothing, for a frame no longer offered, because its
    /// output went away.
    package func settle(_ offer: FrameOffer, as ending: FrameEnding) -> Settlement? {
        let outputID = offer.outputID
        guard var output = outputs[outputID], let offered = output.offered, offered.offer == offer
        else { return nil }
        let isAccepted = ending == .accepted
        output.offered = nil
        if isAccepted {
            output.shown = offered.content
            output.shownFrames &+= 1
        } else if offered.owedFrame {
            output.owesFrame = true
        }
        outputs[outputID] = output
        frames.end(offered.attempt, ending)
        ledger.settle(offered.binding, accepted: isAccepted)
        if isAccepted {
            commitsShown.merge(offered.composed?.commits ?? [:]) { _, newest in newest }
            finishShownRevision()
        }
        return Settlement(
            isAccepted: isAccepted, composed: offered.composed, content: offered.content)
    }

    // MARK: - What an output shows

    package func shown(outputID: UInt64) -> ShownContent {
        outputs[outputID]?.shown ?? .composition
    }

    /// The number the copies of `outputID`'s latest shown frame carry, one
    /// more than the frame before.
    package func shownFrame(outputID: UInt64) -> UInt64 { outputs[outputID]?.shownFrames ?? 0 }

    /// The copies `outputID`'s offered frame took, as they are once its
    /// display accepts it: those drawn with it, or `waiting` for a client's
    /// buffer to show.
    package func copiesTakenByOffer(outputID: UInt64, waiting: [UInt64]) -> TakenFrameCopies? {
        guard let output = outputs[outputID], let offered = output.offered else { return nil }
        return TakenFrameCopies(
            ids: offered.composed?.copies ?? waiting, frame: output.shownFrames &+ 1,
            damage: changesOfNextFrame(outputID: outputID, offered.composed?.damage))
    }

    /// What `outputID`'s next frame changes of what it shows, where it
    /// changes `damage` of its composition; nil for all of it. After a frame
    /// scanned out, it changes everything the client's buffer showed.
    package func changesOfNextFrame(
        outputID: UInt64, _ damage: [FrameCopyRegion]?
    ) -> [FrameCopyRegion]? {
        if case .composition = shown(outputID: outputID) { damage } else { nil }
    }

    // MARK: - Teardown

    /// What the displays show came from images that are gone. The next frame
    /// of each output is compared with none of it.
    package func forgetShownClients() {
        for id in outputs.keys { outputs[id]?.shown = .composition }
    }

    /// End every frame and forget every output: the renderer goes.
    package func shutDown() {
        for id in outputs.keys {
            frames.end(outputs[id]?.offered.take()?.attempt, .withdrawn)
            frames.end(outputs[id]?.claim.take()?.attempt, .withdrawn)
        }
        frames.abandon()
        outputs.removeAll()
        ledger.removeAll()
        commits.removeAll()
        commitsShown.removeAll()
    }
}
