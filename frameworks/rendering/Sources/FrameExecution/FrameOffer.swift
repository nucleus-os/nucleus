package import FramePlanning
package import NucleusRendering
package import RenderModel

/// One frame given to an output's display: the token by which the display
/// names it in its answer, and the scene it shows once accepted.
package struct FrameOffer: Sendable, Hashable {
    package let outputID: UInt64
    /// For a composed frame, its GPU submission's serial.
    package let serial: UInt64
    /// The scene revision the frame shows.
    package let revision: UInt64

    package init(outputID: UInt64, serial: UInt64, revision: UInt64) {
        self.outputID = outputID
        self.serial = serial
        self.revision = revision
    }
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

    package init(
        offer: FrameOffer, submission: SubmissionIdentity, contributions: [FrameContribution],
        acquiredClientSurfaceIDs: [UInt64], changed: Region?, written: Region?, cover: ClientCover?
    ) {
        self.offer = offer
        self.submission = submission
        self.contributions = contributions
        self.acquiredClientSurfaceIDs = acquiredClientSurfaceIDs
        self.changed = changed
        self.written = written
        self.cover = cover
    }
}

/// What a presenter answers when it is handed a frame.
package enum PresentationAnswer: Sendable, Equatable {
    case accepted
    case refused
    /// The display decides later. The presenter then settles the offer with
    /// the renderer once, never from the call that handed it the frame, and
    /// the output takes no other frame until it does.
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

/// The copies one frame took, and what they hold: that frame, once its
/// display accepts it, or what the output already showed, where the frame
/// drew nothing new. Each copy still reports its own outcome.
package struct TakenFrameCopies: Sendable, Equatable {
    /// The names the requests gave their copies.
    package let ids: [UInt64]
    /// The number of the frame they hold. It counts the output's frames: one
    /// more than the frame shown before.
    package let frame: UInt64
    /// What that frame changed since the one before, in output pixels; nil
    /// when it may have changed everything.
    package let damage: [FrameCopyRegion]?

    /// Nil for a frame that took no copies.
    package init?(ids: [UInt64], frame: UInt64, damage: [FrameCopyRegion]?) {
        guard !ids.isEmpty else { return nil }
        self.ids = ids
        self.frame = frame
        self.damage = damage
    }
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

    package init(
        outputID: UInt64, outcome: OutputRenderOutcome, copies: TakenFrameCopies? = nil,
        telemetry: RenderFrameTelemetry? = nil
    ) {
        self.outputID = outputID
        self.outcome = outcome
        self.copies = copies
        self.telemetry = telemetry
    }
}
