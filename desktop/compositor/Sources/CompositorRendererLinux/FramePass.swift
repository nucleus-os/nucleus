internal import NucleusGraphics
internal import RenderModel
internal import Renderer

/// What became of one request for a frame.
struct FrameAnswer: Sendable {
    let result: OutputRenderResult
    /// The display's answer; nil where no drawn frame reached it.
    var display: ScanoutAnswer?

    var accepted: AcceptedScanout? {
        if case .accepted(let accepted) = display { accepted } else { nil }
    }
    /// See `ScanoutRefusal.refusedCursor`.
    var refusedCursor: UInt64? {
        if case .refused(let refusal) = display { refusal.refusedCursor } else { nil }
    }
}

/// One frame on its way from the desktop's request to its answer. The renderer
/// starts it, the pool prepares it, the renderer draws it, the display commits
/// it, and the renderer hears what became of it, each on its own thread and
/// without the desktop between them.
///
/// Whichever thread ends first lets go of the pass, and with it goes the
/// answer it was made with.
struct FramePass: Sendable {
    let request: ScanoutFrameRequest
    let publication: ScenePublication
    let colorAdjustment: OutputColorAdjustment
    let commit: FrameCommit
    let decision: ScanoutDecision
    let copiesFrames: Bool
    let preparation: PreparationPool
    let renderer: RenderOwner
    let display: DisplayOwner
    let answer: OwedAnswer<FrameAnswer>

    func start() {
        renderer.post { frames in
            proceed(
                frames.start(request, of: publication, colorAdjustment: colorAdjustment))
        }
    }

    /// Go on from what the renderer started: show it, or have it prepared
    /// first, while the renderer serves other displays. `reason` says why it
    /// is not a client's buffer, where the renderer does not know.
    private func proceed(_ step: ScanoutStep, reason: String? = nil) {
        switch step {
        case .drawn(let drawing): show(drawing, reason: reason ?? drawing.scanoutReason)
        case .preparing(let frame):
            preparation.prepare(outputID: request.outputID, targetNs: request.targetNs) {
                let draft = frame.claim.draft()
                renderer.post { frames in
                    let drawing = frames.complete(request, of: publication, frame, draft: draft)
                    show(drawing, reason: reason ?? drawing.scanoutReason)
                }
            }
        }
    }

    /// Hand the display what the renderer drew. `reason` says why it is not a
    /// client's buffer.
    private func show(_ drawing: ScanoutDrawing, reason: String) {
        var result = OutputRenderResult(
            outcome: drawing.outcome, copies: drawing.copies, decision: decision)
        result.decision?.reason = reason
        guard let offer = drawing.offer else {
            display.post { [request] device in
                device.frameCameToNothing(
                    outputID: request.outputID, generation: request.generation)
            }
            answer.give(FrameAnswer(result: result))
            return
        }
        display.post { [result] device in
            device.show(offer, as: commit) { shown in
                settle(offer, shown: shown, drawing: drawing, result: result)
            }
        }
    }

    /// Settle the frame by what the display said of `offer`, on its thread.
    private func settle(
        _ offer: ScanoutOffer, shown: ScanoutAnswer, drawing: ScanoutDrawing,
        result: OutputRenderResult
    ) {
        var result = result
        switch shown {
        case .accepted(let accepted):
            renderer.post { $0.settle(offer, accepted: true) }
            result.outcome = .submitted
            result.accepted = AcceptedOutputFrame(
                submissionID: accepted.submissionID, frameSerial: offer.composedSerial,
                acceptedNs: accepted.acceptedNs, contributions: offer.contributions)
            result.telemetry = drawing.telemetry
            result.decision?.copy = !offer.isClientBuffer && copiesFrames
            result.decision?.planeConversion = offer.planeColor.map { !$0.showsSignal } ?? false
            result.decision?.cursorPlane = accepted.showsCursorOnPlane
            result.decision?.overlayPlane = offer.cover != nil
            answer.give(FrameAnswer(result: result, display: shown))
        case .refused(let refusal):
            guard offer.isClientBuffer else {
                renderer.post { $0.settle(offer, accepted: false) }
                result.outcome = .rejected
                result.copies = nil
                answer.give(FrameAnswer(result: result, display: shown))
                return
            }
            // The composed frame carries the same capture and cursor.
            renderer.post { frames in
                frames.settle(offer, accepted: false)
                proceed(frames.compose(request, of: publication), reason: refusal.reason)
            }
        }
    }
}
