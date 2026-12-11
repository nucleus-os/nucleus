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
        var id: UInt64 = 0
        var directScanout = false
        /// The presentation, once known: `.some(nil)` for a frame whose
        /// presentation has no usable time.
        var presentation: FrameCopyPresentation??
        var copied = false
        var pixels: (any RenderFrameCopyPixels)?

        init(outputID: UInt64, completion: @escaping @MainActor (DeliveredFrameCopy?) -> Void) {
            self.outputID = outputID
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

    package init(server: NucleusCompositorServer) {
        self.server = server
    }

    /// Copy `request.outputID`'s next frame, asking the output for one.
    /// `completion` gets the copy, or nil when it fails; it is never called
    /// from this call. Returns an id for `cancel`, or nil when the renderer
    /// refuses the copy.
    @discardableResult
    package func copy(
        _ request: RenderFrameCopy,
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
        let copy = Copy(outputID: request.outputID, completion: completion)
        guard
            let id = service.requestFrameCopy(
                request,
                onEvent: { [weak self, copy] event in
                    self?.handle(event, of: copy)
                })
        else { return nil }
        copy.id = id
        copies[id] = copy
        display.requestRedraw(.screencopy)
        return id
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
        case .presented(let directScanout):
            copy.directScanout = directScanout
            takenThisPass[copy.outputID, default: []].append(copy)
        case .unchanged:
            copy.presentation = .some(latest[copy.outputID])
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
                pixels: copy.pixels))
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
