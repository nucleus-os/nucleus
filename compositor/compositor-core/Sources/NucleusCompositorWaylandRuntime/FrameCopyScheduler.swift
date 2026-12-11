import NucleusDiagnostics
package import NucleusCompositorServer

/// The presentation that showed a copied frame.
package struct FrameCopyPresentation: Equatable, Sendable {
    /// The output's flip counter for the presentation.
    package var sequence: UInt64
    /// When the frame became visible, on `CLOCK_MONOTONIC`.
    package var presentationNs: UInt64

    package init(sequence: UInt64, presentationNs: UInt64) {
        self.sequence = sequence
        self.presentationNs = presentationNs
    }
}

/// A finished frame copy and the presentation of the frame it holds.
@MainActor
package struct DeliveredFrameCopy {
    /// The presentation that showed the frame; nil when the flip's time was
    /// unusable or the output had not presented yet.
    package var presentation: FrameCopyPresentation?
    /// Whether the frame was a client buffer scanned out directly.
    package var directScanout: Bool
    /// The rows of a copy into a `.pixels` destination.
    package var pixels: (any RenderFrameCopyPixels)?
    /// The output's number for the frame the copy holds; each frame shown
    /// is one more than the frame before.
    package var frame: UInt64
    /// What the frame changed since frame `frame - 1`, in output pixels;
    /// nil when unknown.
    var frameDamage: [RenderCaptureRegion]?

    /// What changed between frame `previous` of the same output and this
    /// copy's frame, in output pixels: nil when that is unknown, so a
    /// consumer must treat everything as changed.
    package func damage(since previous: UInt64?) -> [RenderCaptureRegion]? {
        guard let previous else { return nil }
        if previous == frame { return [] }
        return previous &+ 1 == frame ? frameDamage : nil
    }
}

/// Copies outputs' next frames and delivers each with the presentation of the
/// frame it holds. The renderer reports a copy as taken by a frame the backend
/// accepted, and the backend reports that frame's submission, in the same
/// render pass but in either order: the pass's end pairs them. The
/// submission's presentation, or its discard, then completes the copy once the
/// GPU has.
@MainActor
package final class FrameCopyScheduler {
    private final class Copy {
        let outputID: UInt64
        let completion: @MainActor (DeliveredFrameCopy?) -> Void
        /// The cursor to draw when a cursor move releases the copy from
        /// waiting for a change; nil when the copy draws no cursor.
        let cursor: (@MainActor () -> RenderCaptureCursor?)?
        /// Called at the end of the render pass whose frame took the copy.
        let taken: (@MainActor () -> Void)?
        var id: UInt64 = 0
        /// Whether the copy still waits for a frame that changes the output.
        var waitsForChange: Bool
        var directScanout = false
        var frame: UInt64 = 0
        var frameDamage: [RenderCaptureRegion]?
        /// The presentation, once known: `.some(nil)` for a frame whose
        /// presentation has no usable time.
        var presentation: FrameCopyPresentation??
        var copied = false
        var pixels: (any RenderFrameCopyPixels)?

        init(
            outputID: UInt64, waitsForChange: Bool,
            cursor: (@MainActor () -> RenderCaptureCursor?)?,
            taken: (@MainActor () -> Void)?,
            completion: @escaping @MainActor (DeliveredFrameCopy?) -> Void
        ) {
            self.outputID = outputID
            self.waitsForChange = waitsForChange
            self.cursor = cursor
            self.taken = taken
            self.completion = completion
        }
    }

    private struct SubmissionKey: Hashable {
        var outputID: UInt64
        var submissionID: UInt64
    }

    private static let log = NucleusLogger(subsystem: "capture")
    private let server: NucleusCompositorServer
    private var copies: [UInt64: Copy] = [:]
    /// Copies taken this pass by frames the backend accepted, per output.
    private var takenThisPass: [UInt64: [Copy]] = [:]
    /// Copies whose frame's submission was not reported in their pass; the
    /// output's next submission is that frame's.
    private var awaitingSubmission: [UInt64: [Copy]] = [:]
    private var submittedThisPass: [UInt64: UInt64] = [:]
    private var awaitingPresentation: [SubmissionKey: [Copy]] = [:]
    private var latest: [UInt64: FrameCopyPresentation] = [:]
    /// Copies a frame took this pass whose `taken` runs at its end.
    private var takenCallbacks: [@MainActor () -> Void] = []
    /// Runs at the end of every render pass, after the copies taken in it
    /// are paired with their submissions.
    package var afterRenderPass: (@MainActor () -> Void)?

    package init(server: NucleusCompositorServer) {
        self.server = server
    }

    /// Copy `request.outputID`'s next frame, asking the output for one, or,
    /// when the request waits for a change, the next frame that changes what
    /// the output shows. A cursor move releases a waiting copy that draws the
    /// cursor: `cursor` gives the cursor drawn then. `taken` runs at the end
    /// of the render pass whose frame took the copy, so a caller can ask for
    /// the frame after it. `completion` gets the copy, or nil when it fails;
    /// neither is called from this call. Returns an id for `cancel`, or nil
    /// when the renderer refuses the copy.
    @discardableResult
    package func copy(
        _ request: RenderFrameCopy,
        cursor: (@MainActor () -> RenderCaptureCursor?)? = nil,
        taken: (@MainActor () -> Void)? = nil,
        completion: @escaping @MainActor (DeliveredFrameCopy?) -> Void
    ) -> UInt64? {
        guard let service = server.renderService else {
            Self.log.warning("refused a frame copy of output \(request.outputID): no renderer")
            return nil
        }
        guard let display = server.layout.display(id: request.outputID) else {
            Self.log.warning("refused a frame copy of output \(request.outputID): no display")
            return nil
        }
        let copy = Copy(
            outputID: request.outputID, waitsForChange: request.waitsForChange,
            cursor: request.cursor == nil ? nil : cursor, taken: taken, completion: completion)
        guard
            let id = service.requestFrameCopy(
                request,
                onEvent: { [weak self, copy] event in
                    self?.handle(event, of: copy)
                })
        else { return nil }
        copy.id = id
        copies[id] = copy
        if !request.waitsForChange { display.requestRedraw(.screencopy) }
        return id
    }

    /// The cursor moved on `outputID` without a frame: copies that draw the
    /// cursor stop waiting for a change and take the output's next frame.
    package func cursorMoved(on outputID: UInt64) {
        guard let service = server.renderService,
            let display = server.layout.display(id: outputID)
        else { return }
        var released = false
        for copy in copies.values
        where copy.outputID == outputID && copy.waitsForChange {
            guard let cursor = copy.cursor else { continue }
            copy.waitsForChange = false
            released = service.releaseWaitingFrameCopy(copy.id, cursor: cursor()) || released
        }
        if released { display.requestRedraw(.screencopy) }
    }

    /// Drop the copy `id`: its completion is not called.
    package func cancel(_ id: UInt64) {
        guard let copy = copies.removeValue(forKey: id) else { return }
        server.renderService?.cancelFrameCopy(id)
        forget(copy)
    }

    // MARK: Render pass and presentation reports

    /// The backend accepted `submissionID` for `outputID`.
    package func noteSubmitted(outputID: UInt64, submissionID: UInt64) {
        if let waiting = awaitingSubmission.removeValue(forKey: outputID) {
            awaitingPresentation[
                SubmissionKey(outputID: outputID, submissionID: submissionID), default: []
            ].append(contentsOf: waiting)
        }
        submittedThisPass[outputID] = submissionID
    }

    /// The render pass ended: pair the copies its frames took with the
    /// submissions it reported.
    package func renderPassEnded() {
        for (outputID, taken) in takenThisPass {
            if let submissionID = submittedThisPass[outputID] {
                awaitingPresentation[
                    SubmissionKey(outputID: outputID, submissionID: submissionID), default: []
                ].append(contentsOf: taken)
            } else {
                awaitingSubmission[outputID, default: []].append(contentsOf: taken)
            }
        }
        takenThisPass.removeAll()
        submittedThisPass.removeAll()
        let callbacks = takenCallbacks
        takenCallbacks.removeAll()
        for callback in callbacks { callback() }
        afterRenderPass?()
    }

    /// `submissionID` reached the screen on `outputID`.
    package func notePresented(
        outputID: UInt64, submissionID: UInt64, presentationNs: UInt64, sequence: UInt64
    ) {
        let presentation = FrameCopyPresentation(
            sequence: sequence, presentationNs: presentationNs)
        latest[outputID] = presentation
        settle(SubmissionKey(outputID: outputID, submissionID: submissionID), presentation)
    }

    /// `submissionID` flipped on `outputID` without a usable time.
    package func noteDiscarded(outputID: UInt64, submissionID: UInt64) {
        settle(SubmissionKey(outputID: outputID, submissionID: submissionID), nil)
    }

    /// `outputID` is gone: its copies fail.
    package func outputRemoved(_ outputID: UInt64) {
        latest[outputID] = nil
        for copy in Array(copies.values) where copy.outputID == outputID {
            server.renderService?.cancelFrameCopy(copy.id)
            fail(copy)
        }
    }

    // MARK: Copies

    private func handle(_ event: RenderFrameCopyEvent, of copy: Copy) {
        guard copies[copy.id] === copy else { return }
        switch event {
        case .presented(let directScanout, let frame, let damage):
            copy.waitsForChange = false
            copy.directScanout = directScanout
            copy.frame = frame
            copy.frameDamage = damage
            takenThisPass[copy.outputID, default: []].append(copy)
            if let taken = copy.taken { takenCallbacks.append(taken) }
        case .unchanged(let frame):
            copy.waitsForChange = false
            copy.frame = frame
            copy.presentation = .some(latest[copy.outputID])
            if let taken = copy.taken { takenCallbacks.append(taken) }
        case .copied(let pixels):
            copy.copied = true
            copy.pixels = pixels
        case .failed:
            fail(copy)
            return
        }
        deliverIfDone(copy)
    }

    private func settle(_ key: SubmissionKey, _ presentation: FrameCopyPresentation?) {
        for copy in awaitingPresentation.removeValue(forKey: key) ?? [] {
            copy.presentation = .some(presentation)
            deliverIfDone(copy)
        }
    }

    private func deliverIfDone(_ copy: Copy) {
        guard copy.copied, let presentation = copy.presentation else { return }
        copies[copy.id] = nil
        copy.completion(
            DeliveredFrameCopy(
                presentation: presentation, directScanout: copy.directScanout,
                pixels: copy.pixels, frame: copy.frame, frameDamage: copy.frameDamage))
    }

    private func fail(_ copy: Copy) {
        guard copies.removeValue(forKey: copy.id) != nil else { return }
        forget(copy)
        copy.completion(nil)
    }

    /// Remove `copy` from every list that waits on a report.
    private func forget(_ copy: Copy) {
        let outputID = copy.outputID
        takenThisPass[outputID]?.removeAll { $0 === copy }
        awaitingSubmission[outputID]?.removeAll { $0 === copy }
        for key in awaitingPresentation.keys where key.outputID == outputID {
            awaitingPresentation[key]?.removeAll { $0 === copy }
        }
    }
}
