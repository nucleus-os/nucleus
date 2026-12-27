package import FramePlanning
package import NucleusRendering
package import RenderModel
import SkiaGraphiteBridge
internal import NucleusGraphics

/// One frame given to an output's display: the token by which the display
/// names it in its answer, and the scene it shows once accepted.
package struct FrameOffer: Sendable, Hashable {
    package let outputID: UInt64
    /// For a composed frame, its GPU submission's serial.
    package let serial: UInt64
    /// The scene revision the frame shows.
    package let revision: UInt64
}

/// A frame recorded into the target its presenter acquired and submitted to
/// the GPU.
package struct RecordedFrame: Sendable {
    package let offer: FrameOffer
    /// What the frame's records name its GPU work by, and its presenter
    /// reports what became of it on screen by.
    package let submission: SubmissionIdentity
    /// Every client view the frame resolved, retained composition included,
    /// with the content each held when the recording read it.
    package let contributions: [FrameContribution]
    /// The client surfaces whose acquire fence this submission consumed.
    package let acquiredClientSurfaceIDs: [UInt64]
    /// The pixels that differ from the output's frame before; nil when all of
    /// them may.
    package let changed: Region?
    /// The pixels the frame wrote into its target, which already held the
    /// rest; nil when it was drawn whole.
    package let written: Region?
    /// The client whose buffer shows around what the frame drew; nil where
    /// the frame holds everything its output shows.
    package let cover: ClientCover?

    package var outputID: UInt64 { offer.outputID }
    package var serial: UInt64 { submission.serial }
}

/// What a presenter answers when it is handed a frame.
package enum PresentationAnswer: Sendable, Equatable {
    case accepted
    case refused
    /// The display decides later. The presenter then calls
    /// `RenderCore.settle` once, never from the call that handed it the
    /// frame, and the output takes no other frame until it does.
    case pending
}

/// What a presenter answers when it may scan a client's buffer out instead of
/// a composed frame.
package enum DirectScanoutAnswer: Sendable, Equatable {
    /// Nothing can be scanned out, or the display refused it: compose.
    case compose
    case accepted(clientSurfaceID: UInt64)
    /// As `PresentationAnswer.pending`. After a refusal the output shows the
    /// scene only once another attempt composes it.
    case pending(clientSurfaceID: UInt64)
}

/// What asking one output for a frame came to.
package struct OutputFrameReport {
    package let outputID: UInt64
    package let outcome: OutputRenderOutcome
    /// The copies the frame took. For an offered frame that counts once its
    /// display accepts it: a refused composition fails them, and a refused
    /// client buffer leaves them waiting.
    package var copies: TakenFrameCopies?
    /// How an offered or submitted composition was drawn; nil for a client
    /// buffer scanned out.
    package var telemetry: RenderFrameTelemetry?
}

/// The composed frame an output's display decides on.
struct ComposedFrame {
    let frame: RecordedFrame
    /// The copies drawn with the frame, by id.
    let copies: [UInt64]
    /// The frame's damage in output pixels; nil for all of it.
    let damage: [FrameCopyRegion]?
    let referencedCommitInstants: [UInt64: ContinuousClock.Instant]
}

/// A client buffer scanned out in place of a composed frame.
@safe struct DirectFrame {
    /// Whose buffer it is; nil where something lies over it.
    let clientSurfaceID: UInt64?
    // A later commit may retag the same allocation with another
    // color space. Preserve this output's accepted view.
    let image: nucleus.skia.Image?
    let source: ScanoutSource?
    /// What lies over the buffer, which no one image shows; nil where the
    /// buffer is all the output shows.
    let cover: ShownCover?

    init(clientSurfaceID: UInt64, image: nucleus.skia.Image?, source: ScanoutSource?) {
        self.clientSurfaceID = clientSurfaceID
        unsafe self.image = image
        self.source = source
        cover = nil
    }

    init(_ cover: ShownCover) {
        clientSurfaceID = nil
        unsafe image = nil
        source = nil
        self.cover = cover
    }
}

/// What a display shows over a client's buffer, and the frame it was part of.
struct ShownCover {
    let cover: ClientCover
    let layers: [LayerAppearance: DrawnAppearance]
    let contentRange: ContentRange
    let colorPipeline: OutputColorPipeline?

    init(_ cover: ClientCover, of frame: PreparedFrame) {
        self.cover = cover
        layers = frame.plan.drawn
        contentRange = frame.contentRange
        colorPipeline = frame.generations.topology?.colorPipeline
    }

    /// What `frame` changes of the output; nil where its cover must be drawn
    /// again. A client that changes only where its cover hides it leaves the
    /// cover as it is.
    func damage(to frame: PreparedFrame, under cover: ClientCover) -> FrameDamage? {
        guard cover == self.cover, frame.contentRange == contentRange,
            frame.generations.topology?.colorPipeline == colorPipeline
        else { return nil }
        let damage = frame.plan.damage(since: layers, preservesContents: true)
        guard !damage.full else { return nil }
        if damage.repair.intersection(cover.composed).isEmpty { return damage }
        guard let client = frame.plan.clientDraws.first?.view, let layer = client.layerID,
            !client.backdropInput, client.visible.intersection(cover.composed).isEmpty
        else { return nil }
        let hidden = LayerAppearance(layer: layer)
        let above = FrameDamage.plan(
            drawn: frame.plan.drawn.filter { $0.key != hidden },
            previous: layers.filter { $0.key != hidden },
            backdrops: frame.plan.resourceSummary.backdrops, forceFull: false,
            width: frame.plan.frame.width, height: frame.plan.frame.height)
        return above.repair.intersection(cover.composed).isEmpty ? damage : nil
    }
}

/// A frame whose display has not answered, with what its answer settles.
struct OfferedFrame<Target> {
    let offer: FrameOffer
    let binding: OutputPresentationLedger.Binding
    /// The attempt the answer ends; nil while nothing records.
    let attempt: FrameAttempt?
    /// Nil where nothing was drawn for the frame. One with `direct` as well
    /// drew what covers the client.
    let composed: ComposedFrame?
    let direct: DirectFrame?
    /// Whether the output had to show a frame, which a refusal leaves owed.
    let neededInitialFrame: Bool
    /// The copies a client buffer's frame took, drawn once it shows. A
    /// composed frame already drew its own.
    var directCopies: [PendingFrameCopy<Target>] = []
    /// Copies of what the output shows, asked for while its composition
    /// already held this frame. The answer decides which frame that is.
    var shownFrameCopies: [PendingFrameCopy<Target>] = []
}

extension RenderCore {
    /// Whether `outputID`'s display still decides on a frame.
    package func hasOfferedFrame(outputID: UInt64) -> Bool { offeredFrames[outputID] != nil }

    /// The claimed frame `offer` goes to its output's display. Until
    /// `settle`, the output shows what it did, and what changed since the
    /// claim is damage for the frame after this one.
    /// `cover` says what lies over the client it shows, if it shows one.
    func beginOffer(_ offer: FrameOffer, composed: ComposedFrame?, cover: ShownCover? = nil) {
        let outputID = offer.outputID
        guard let claim = endClaim(outputID: outputID), let binding = claim.binding,
            offeredFrames[outputID] == nil
        else { preconditionFailure("an output decides on one frame at a time") }
        offeredFrames[outputID] = OfferedFrame(
            offer: offer, binding: binding, attempt: claim.attempt, composed: composed,
            direct: cover.map { DirectFrame($0) },
            neededInitialFrame: claim.neededInitialFrame)
    }

    /// A client's buffer goes to its output's display as `offer`'s frame of
    /// `publication`, which nothing prepares.
    func beginOffer(
        _ offer: FrameOffer, binding: OutputPresentationLedger.Binding, attempt: FrameAttempt?,
        direct: DirectFrame, publication: ScenePublication, resourceGeneration: UInt64
    ) {
        let outputID = offer.outputID
        precondition(offeredFrames[outputID] == nil, "an output decides on one frame at a time")
        offeredFrames[outputID] = OfferedFrame(
            offer: offer, binding: binding, attempt: attempt, composed: nil, direct: direct,
            neededInitialFrame: outputsNeedingInitialFrame.remove(outputID) != nil,
            directCopies: takeFrameCopies(outputID, nil) {
                $0.lockGeneration <= publication.scene.lockGeneration
            })
        outputPresentationLedger.offer(
            binding, treeRevision: offer.revision,
            lockGeneration: publication.scene.lockGeneration,
            resourceGeneration: resourceGeneration)
    }

    /// The copies `outputID`'s offered frame took, as they are once its
    /// display accepts it.
    func copiesTakenByOffer(outputID: UInt64) -> TakenFrameCopies? {
        guard let offered = offeredFrames[outputID] else { return nil }
        // A frame after a scanned-out one changes everything the client
        // buffer showed, whatever the composition's own damage says.
        let followsScanout = directFrames[outputID] != nil
        return TakenFrameCopies(
            ids: offered.composed?.copies ?? offered.directCopies.map(\.id),
            frame: shownFrame(outputID: outputID) &+ 1,
            damage: followsScanout ? nil : offered.composed?.damage)
    }

    /// The display's one answer to `offer`. An answer about a frame that is no
    /// longer offered, because its output went away, changes nothing.
    package func settle(_ offer: FrameOffer, accepted: Bool) {
        settle(offer, as: accepted ? .accepted : .refused)
    }

    /// `ending` is how the offered frame's attempt ends.
    func settle(_ offer: FrameOffer, as ending: FrameEnding) {
        let accepted = ending == .accepted
        let outputID = offer.outputID
        guard let offered = offeredFrames[outputID], offered.offer == offer else { return }
        offeredFrames[outputID] = nil
        frames.end(offered.attempt, ending)
        outputPresentationLedger.settle(offered.binding, accepted: accepted)
        if !accepted, offered.neededInitialFrame { outputsNeedingInitialFrame.insert(outputID) }
        if let composed = offered.composed {
            settle(composed, accepted: accepted, over: offered.direct)
        } else if accepted, let direct = offered.direct {
            // Direct frames bypass composition. Its old snapshot
            // cannot prove the next replacement unchanged.
            frameDriver?.discardSubmittedSnapshot(output: outputID)
            directFrames[outputID] = direct
            countShownFrame(outputID)
            copyShownFrame(offered.directCopies, outputID: outputID)
        } else {
            restoreFrameCopies(offered.directCopies, outputID: outputID)
        }
        copyShownFrame(offered.shownFrameCopies, outputID: outputID)
        if accepted { finishPresentedRevision() }
    }

    /// Take `outputID`'s offered frame back: its display goes away, and no
    /// answer to the frame counts anymore. One still prepared comes to
    /// nothing.
    func withdrawFrame(outputID: UInt64) {
        releaseClaim(outputID: outputID)
        guard let offer = offeredFrames[outputID]?.offer else { return }
        settle(offer, as: .withdrawn)
    }

    /// `direct` is the client's buffer around what the frame drew, if any.
    private func settle(
        _ composed: ComposedFrame, accepted: Bool, over direct: DirectFrame?
    ) {
        let outputID = composed.frame.outputID
        guard accepted else {
            frameDriver?.discardSubmittedSnapshot(output: outputID)
            abandonFrameCopies(composed.copies)
            return
        }
        if direct == nil {
            frameDriver?.commitSubmittedSnapshot(output: outputID)
        } else {
            frameDriver?.discardSubmittedSnapshot(output: outputID)
        }
        directFrames[outputID] = direct
        countShownFrame(outputID)
        showFrameCopies(composed.copies)
        presentedCommitsAwaitingRevisionAck.merge(
            composed.referencedCommitInstants, uniquingKeysWith: { _, newest in newest })
    }

    private func countShownFrame(_ outputID: UInt64) {
        shownFrameCounts[outputID, default: 0] &+= 1
    }
}
