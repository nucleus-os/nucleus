package import NucleusRendering
import NucleusDiagnostics
package import CompositorServer
package import WaylandServer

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
/// accepted, and the reply to that frame's request names its submission: the
/// frame's number pairs them, however long the reply takes. The submission's
/// presentation, or its discard, then completes the copy once the GPU has.
@MainActor
package final class FrameCopyScheduler {
    private final class Copy {
        let outputID: UInt64
        let completion: @MainActor (DeliveredFrameCopy?) -> Void
        /// The cursor to draw when a cursor move releases the copy from
        /// waiting for a change; nil when the copy draws no cursor.
        var cursor: (@MainActor () -> OutputCursor?)?
        var image: OutputCursor?
        /// Called at the reply of the frame that took the copy.
        var taken: (@MainActor () -> Void)?
        var awaiting: SubmissionKey?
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
        var writeTo: WaylandShmBuffer?
        var cancelWrite: (@MainActor () -> Void)?
        var pixels: (any RenderFrameCopyPixels)?

        init(
            outputID: UInt64, waitsForChange: Bool,
            cursor: (@MainActor () -> OutputCursor?)?,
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
    /// Copies taken by frames the backend accepted whose reply has not come,
    /// per output, in the order the frames took them.
    private var awaitingReply: [UInt64: [Copy]] = [:]
    private var awaitingPresentation: [SubmissionKey: [Copy]] = [:]
    private var latest: [UInt64: FrameCopyPresentation] = [:]
    /// Copies of an unchanged output whose `taken` runs at the reply that
    /// says so, per output.
    private var unchangedCopies: [UInt64: [Copy]] = [:]

    package init(server: NucleusCompositorServer) {
        self.server = server
    }

    /// Copy `request.outputID`'s next frame, asking the output for one, or,
    /// when the request waits for a change, the next frame that changes what
    /// the output shows. A cursor move releases a waiting copy that draws the
    /// cursor: `cursor` gives the cursor drawn then. `taken` runs at the
    /// reply of the frame that took the copy, so a caller can ask for the
    /// frame after it. `completion` gets the copy, or nil when it fails;
    /// neither is called from this call. Returns an id for `cancel`, or nil
    /// when the renderer refuses the copy.
    @discardableResult
    package func copy(
        _ request: RenderFrameCopy,
        writeTo: WaylandShmBuffer? = nil,
        cursor: (@MainActor () -> OutputCursor?)? = nil,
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
            cursor: cursor, taken: taken, completion: completion)
        copy.image = request.cursor
        copy.writeTo = writeTo
        guard
            let id = service.requestFrameCopy(
                request,
                onEvent: { [weak self, weak copy] event in
                    if let copy { self?.handle(event, of: copy) }
                })
        else { return nil }
        copy.id = id
        copies[id] = copy
        if !request.waitsForChange { display.requestRedraw(.screencopy) }
        return id
    }

    /// A window is sampled now. Its timestamp belongs to the request and
    /// there is no output submission to pair, even if the write finishes later.
    func copyLayers(
        _ request: RenderLayerCopy, writeTo: WaylandShmBuffer?,
        completion: @escaping @MainActor (DeliveredFrameCopy?) -> Void
    ) -> UInt64? {
        let copy = Copy(
            outputID: request.outputID, waitsForChange: false, cursor: nil,
            taken: nil, completion: completion)
        copy.writeTo = writeTo
        copy.presentation = .some(nil)
        guard let service = server.renderService,
            let scene = server.scenePublisher?.publishCurrentScene(),
            let id = service.requestLayerCopy(
                request, of: scene,
                onEvent: {
                    [weak self, weak copy] event in
                    guard let copy else { return }
                    switch event {
                    case .copied, .failed: self?.handle(event, of: copy)
                    case .unchanged, .presented: break
                    }
                })
        else { return nil }
        copy.id = id
        copies[id] = copy
        return id
    }

    /// The cursor moved on `outputID` without a frame: copies that draw the
    /// cursor stop waiting for a change and take the output's next frame.
    package func cursorMoved(on outputID: UInt64) {
        if refreshCursor(on: outputID) {
            server.layout.display(id: outputID)?.requestRedraw(.screencopy)
        }
    }

    /// Freeze the same image the display pass sees, even for a copy
    /// requested while the pointer was hidden. Stop consulting the
    /// producer once the renderer has taken its copy.
    @discardableResult
    func refreshCursor(on outputID: UInt64) -> Bool {
        guard let service = server.renderService,
            server.layout.display(id: outputID) != nil
        else { return false }
        var released = false
        for copy in copies.values where copy.outputID == outputID {
            guard let cursor = copy.cursor else { continue }
            let image = cursor()
            guard image != copy.image,
                service.releaseWaitingFrameCopy(copy.id, cursor: image)
            else { continue }
            copy.image = image
            released = released || copy.waitsForChange
            copy.waitsForChange = false
        }
        return released
    }

    /// Drop the copy `id`: its completion is not called.
    package func cancel(_ id: UInt64) {
        guard let copy = copies.removeValue(forKey: id) else { return }
        forget(copy)
        copy.cancelWrite?()
        server.renderService?.cancelFrameCopy(id)
    }

    // MARK: Reply and presentation reports

    /// The backend accepted `submissionID` for `outputID`, showing the
    /// output's frame `frame`: pair the copies that frame took with it.
    package func noteSubmitted(outputID: UInt64, submissionID: UInt64, frame: UInt64) {
        let waiting = awaitingReply[outputID] ?? []
        guard let last = waiting.lastIndex(where: { $0.frame == frame }) else {
            runTaken(takeUnchanged(outputID))
            return
        }
        let answered = waiting[...last]
        let later = Array(waiting[(last + 1)...])
        awaitingReply[outputID] = later.isEmpty ? nil : later
        let key = SubmissionKey(outputID: outputID, submissionID: submissionID)
        let taken = answered.filter { $0.frame == frame }
        for copy in taken { copy.awaiting = key }
        awaitingPresentation[key, default: []].append(contentsOf: taken)
        // Replies on one output come in order, so a copy from an earlier
        // frame has none to come. This submission shows other pixels and
        // cannot time it.
        for copy in answered where copy.frame != frame { fail(copy) }
        runTaken(takeUnchanged(outputID) + taken)
    }

    /// `outputID`'s frame changed nothing.
    package func noteUnchanged(outputID: UInt64) {
        runTaken(takeUnchanged(outputID))
    }

    private func takeUnchanged(_ outputID: UInt64) -> [Copy] {
        unchangedCopies.removeValue(forKey: outputID) ?? []
    }

    /// A failure or an earlier callback can revoke a later one.
    private func runTaken(_ copies: [Copy]) {
        for copy in copies {
            let callback = copy.taken
            copy.taken = nil
            callback?()
        }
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
            guard copies[copy.id] === copy else { continue }
            server.renderService?.cancelFrameCopy(copy.id)
            fail(copy)
        }
    }

    // MARK: Copies

    private func handle(_ event: RenderFrameCopyEvent, of copy: Copy) {
        guard copies[copy.id] === copy else { return }
        switch event {
        case .presented(let directScanout, let frame, let damage):
            copy.cursor = nil
            copy.waitsForChange = false
            copy.directScanout = directScanout
            copy.frame = frame
            copy.frameDamage = damage
            awaitingReply[copy.outputID, default: []].append(copy)
        case .unchanged(let frame):
            copy.cursor = nil
            copy.waitsForChange = false
            copy.frame = frame
            copy.presentation = .some(latest[copy.outputID])
            if copy.taken != nil { unchangedCopies[copy.outputID, default: []].append(copy) }
        case .copied(let pixels):
            guard !copy.copied, copy.cancelWrite == nil else { return }
            if let destination = copy.writeTo {
                guard let pixels,
                    let cancel = destination.write(
                        width: pixels.width, height: pixels.height, sourceStride: pixels.rowBytes,
                        rows: { pixels.withRows($0) },
                        finished: { [weak self, weak copy] success in
                            guard let self, let copy, self.copies[copy.id] === copy else { return }
                            copy.cancelWrite = nil
                            guard success else { self.fail(copy); return }
                            copy.copied = true
                            self.deliverIfDone(copy)
                        })
                else { fail(copy); return }
                copy.cancelWrite = cancel
                return
            }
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
            copy.awaiting = nil
            copy.presentation = .some(presentation)
            deliverIfDone(copy)
        }
    }

    private func deliverIfDone(_ copy: Copy) {
        guard copies[copy.id] === copy, copy.copied, let presentation = copy.presentation else {
            return
        }
        // Disconnect can fall between write retirement and presentation.
        guard copy.writeTo?.disconnected != true else {
            fail(copy)
            return
        }
        copies[copy.id] = nil
        copy.completion(
            DeliveredFrameCopy(
                presentation: presentation, directScanout: copy.directScanout,
                pixels: copy.pixels, frame: copy.frame, frameDamage: copy.frameDamage))
    }

    private func fail(_ copy: Copy) {
        guard copies[copy.id] === copy else { return }
        forget(copy)
        if let cancel = copy.cancelWrite {
            // A failure also hands the buffer back. Wait until active I/O retires.
            cancel()
            return
        }
        copies[copy.id] = nil
        copy.completion(nil)
    }

    /// Remove `copy` from every list that waits on a report.
    private func forget(_ copy: Copy) {
        copy.taken = nil
        let outputID = copy.outputID
        awaitingReply[outputID]?.removeAll { $0 === copy }
        if awaitingReply[outputID]?.isEmpty == true { awaitingReply[outputID] = nil }
        if let key = copy.awaiting {
            copy.awaiting = nil
            awaitingPresentation[key]?.removeAll { $0 === copy }
            if awaitingPresentation[key]?.isEmpty == true { awaitingPresentation[key] = nil }
        }
    }
}
