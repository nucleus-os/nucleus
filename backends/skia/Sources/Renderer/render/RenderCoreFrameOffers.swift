package import FrameExecution
internal import FramePlanning
internal import NucleusRendering
internal import RenderModel
import SkiaGraphiteBridge

/// A client's buffer scanned out in place of a composed frame.
@safe struct ScannedOutBuffer {
    // A later commit may retag the same allocation with another
    // color space. Preserve this output's accepted view.
    let image: nucleus.skia.Image?
    let source: ScanoutSource?
    let color: ClientSurfaceColor?

    init(image: nucleus.skia.Image?, source: ScanoutSource?, color: ClientSurfaceColor?) {
        unsafe self.image = image
        self.source = source
        self.color = color
    }
}

/// What waits for a display to answer the frame it was offered.
struct AwaitingAnswer<Target> {
    /// The client's buffer, where the frame is one.
    var buffer: ScannedOutBuffer?
    /// The copies a client buffer's frame took, drawn once it shows. A
    /// composed frame already drew its own.
    var directCopies: [PendingFrameCopy<Target>] = []
    /// Copies of what the output shows, asked for while its composition
    /// already held this frame. The answer decides which frame that is.
    var shownFrameCopies: [PendingFrameCopy<Target>] = []
}

extension RenderCore {
    /// The claimed frame `offer` goes to its output's display. Until
    /// `settle`, the output shows what it did, and what changed since the
    /// claim is damage for the frame after this one.
    /// `cover` says what lies over the client it shows, if it shows one.
    func beginOffer(_ offer: FrameOffer, composed: ComposedFrame?, cover: ShownCover? = nil) {
        evict(admission.present(offer, composed: composed, cover: cover))
    }

    /// A client's buffer goes to its output's display as `offer`'s frame of
    /// `scene`, which nothing prepares.
    func beginOffer(
        _ offer: FrameOffer, client: UInt64, source: ScanoutSource?,
        for due: FrameAdmission.DueFrame, of scene: RenderSnapshot
    ) {
        admission.present(offer, client: client, for: due, of: scene)
        awaitingAnswer[offer.outputID] = unsafe AwaitingAnswer(
            buffer: ScannedOutBuffer(
                image: frameDriver?.clients.image(of: client), source: source,
                color: clientColors[client]),
            directCopies: takeFrameCopies(offer.outputID, nil) {
                $0.lockGeneration <= scene.lockGeneration
            })
    }

    /// The copies `outputID`'s offered frame took, as they are once its
    /// display accepts it.
    func copiesTakenByOffer(outputID: UInt64) -> TakenFrameCopies? {
        admission.copiesTakenByOffer(
            outputID: outputID,
            waiting: awaitingAnswer[outputID]?.directCopies.map(\.id) ?? [])
    }

    /// The display's one answer to `offer`. An answer about a frame that is no
    /// longer offered, because its output went away, changes nothing.
    package func settle(_ offer: FrameOffer, accepted: Bool) {
        settle(offer, as: accepted ? .accepted : .refused)
    }

    /// `ending` is how the offered frame's attempt ends.
    func settle(_ offer: FrameOffer, as ending: FrameEnding) {
        let outputID = offer.outputID
        guard let settled = admission.settle(offer, as: ending) else { return }
        let waiting = awaitingAnswer.removeValue(forKey: outputID)
        if settled.isAccepted {
            scannedOutBuffers[outputID] = waiting?.buffer
            if case .composition = settled.content {
                frameDriver?.kept.accept(outputID)
            } else {
                // The output shows no composition. What the last one held
                // cannot prove the next frame unchanged.
                frameDriver?.kept.refuse(outputID)
            }
            showFrameCopies(settled.composed?.copies ?? [])
            copyShownFrame(waiting?.directCopies ?? [], outputID: outputID)
        } else {
            if let composed = settled.composed {
                frameDriver?.kept.refuse(outputID)
                abandonFrameCopies(composed.copies)
            }
            restoreFrameCopies(waiting?.directCopies ?? [], outputID: outputID)
        }
        copyShownFrame(waiting?.shownFrameCopies ?? [], outputID: outputID)
    }

    /// Take `outputID`'s offered frame back: its display goes away, and no
    /// answer to the frame counts anymore. One still prepared comes to
    /// nothing.
    func withdrawFrame(outputID: UInt64) {
        releaseClaim(outputID: outputID)
        guard let offer = admission.offer(outputID: outputID) else { return }
        settle(offer, as: .withdrawn)
    }
}
