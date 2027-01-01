package import CompositorDisplayPlanning
package import BitmeadowRendering
import BitmeadowDiagnostics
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
/// frame it holds. The reply to a frame's request names the copies the frame
/// took. The submission's presentation, or its discard, then completes a copy
/// once its pixels are in place, which the renderer reports by itself and can
/// come before the reply.
@MainActor
package final class FrameCopyScheduler {
    private final class Copy {
        let id: UInt64
        let outputID: UInt64
        let completion: @MainActor (DeliveredFrameCopy?) -> Void
        /// The cursor to draw when a cursor move releases the copy from
        /// waiting for a change; nil when the copy draws no cursor.
        var cursor: (@MainActor () -> OutputCursor?)?
        var image: OutputCursor?
        /// Called at the reply of the frame that took the copy.
        var taken: (@MainActor () -> Void)?
        var awaiting: DisplaySubmissionID?
        /// Whether the copy still waits for a frame that changes the output.
        var waitsForChange: Bool
        var directScanout = false
        var frame: UInt64 = 0
        var frameDamage: [RenderCaptureRegion]?
        /// A discarded submission settles with `.some(nil)`.
        var presentation: FrameCopyPresentation??
        var copied = false
        var writeTo: WaylandShmBuffer?
        var cancelWrite: (@MainActor () -> Void)?
        var pixels: (any RenderFrameCopyPixels)?

        init(
            id: UInt64, outputID: UInt64, waitsForChange: Bool,
            cursor: (@MainActor () -> OutputCursor?)?,
            taken: (@MainActor () -> Void)?,
            completion: @escaping @MainActor (DeliveredFrameCopy?) -> Void
        ) {
            self.id = id
            self.outputID = outputID
            self.waitsForChange = waitsForChange
            self.cursor = cursor
            self.taken = taken
            self.completion = completion
        }
    }

    private static let log = BitmeadowLogger(subsystem: "capture")
    private let server: BitmeadowCompositorServer
    private var copies: [UInt64: Copy] = [:]
    private var awaitingPresentation: [DisplaySubmissionID: [Copy]] = [:]
    private var bindings: [UInt64: UInt64]?
    private var latest: [UInt64: FrameCopyPresentation] = [:]

    package init(server: BitmeadowCompositorServer) {
        self.server = server
    }

    /// Copy `request.outputID`'s next frame, asking the output for one, or,
    /// when the request waits for a change, the next frame that changes what
    /// the output shows. A cursor move releases a waiting copy that draws the
    /// cursor: `cursor` gives the cursor drawn then. `taken` runs at the
    /// reply of the frame that took the copy, so a caller can ask for the
    /// frame after it. `completion` gets the copy, or nil when it fails or
    /// the renderer refuses it; neither is called from this call. Returns an
    /// id for `cancel`, or nil when there is no renderer or output to copy.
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
            id: server.makeRenderRequestID(), outputID: request.outputID,
            waitsForChange: request.waitsForChange,
            cursor: cursor, taken: taken, completion: completion)
        copy.image = request.cursor
        copy.writeTo = writeTo
        copies[copy.id] = copy
        // The output's frame on its way may show a scene from before a lock.
        var request = request
        request.lockGeneration = server.scenePublisher?.currentLockGeneration() ?? 0
        service.requestFrameCopy(copy.id, request) { [weak self, weak copy] outcome in
            if let copy { self?.finish(copy, outcome) }
        }
        if !request.waitsForChange { display.requestRedraw(.screencopy) }
        return copy.id
    }

    /// A window is sampled now. Its timestamp belongs to the request and
    /// there is no output submission to pair, even if the write finishes later.
    func copyLayers(
        _ request: RenderLayerCopy, writeTo: WaylandShmBuffer?,
        completion: @escaping @MainActor (DeliveredFrameCopy?) -> Void
    ) -> UInt64? {
        guard let service = server.renderService,
            let scene = server.scenePublisher?.publishCurrentScene()
        else { return nil }
        let copy = Copy(
            id: server.makeRenderRequestID(), outputID: request.outputID,
            waitsForChange: false, cursor: nil, taken: nil, completion: completion)
        copy.writeTo = writeTo
        copy.presentation = .some(nil)
        copies[copy.id] = copy
        service.requestLayerCopy(copy.id, request, of: scene) { [weak self, weak copy] outcome in
            if let copy { self?.finish(copy, outcome) }
        }
        return copy.id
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
            guard image != copy.image else { continue }
            service.releaseWaitingFrameCopy(copy.id, cursor: image)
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

    /// A copy without a new submission holds what its output already showed.
    package func noteTaken(
        _ taken: RenderTakenCopies, submission: DisplaySubmissionID?, directScanout: Bool
    ) {
        // A copy that failed or was cancelled meanwhile is no longer known.
        let holding = taken.ids.compactMap { copies[$0] }
        for copy in holding {
            copy.cursor = nil
            copy.waitsForChange = false
            copy.directScanout = directScanout
            copy.frame = taken.frame
            copy.frameDamage = taken.damage
            if let key = submission {
                precondition(key.outputID == copy.outputID)
                copy.awaiting = key
                awaitingPresentation[key, default: []].append(copy)
            } else {
                copy.presentation = .some(latest[copy.outputID])
            }
        }
        // One callback can cancel a later copy, whose own then never runs.
        for copy in holding {
            let callback = copy.taken
            copy.taken = nil
            callback?()
        }
        for copy in holding { deliverIfDone(copy) }
    }

    /// A late presentation can settle a held copy for its own generation.
    /// It cannot supply the time of an unchanged copy on another binding.
    package func notePresented(
        _ id: DisplaySubmissionID, presentationNs: UInt64, sequence: UInt64
    ) {
        let presentation = FrameCopyPresentation(
            sequence: sequence, presentationNs: presentationNs)
        if bindings == nil || bindings?[id.outputID] == id.outputGeneration {
            latest[id.outputID] = presentation
        }
        settle(id, presentation)
    }

    package func noteDiscarded(_ id: DisplaySubmissionID) {
        settle(id, nil)
    }

    func applyBindings(_ next: [UInt64: UInt64]) {
        latest = latest.filter { next[$0.key] != nil && next[$0.key] == bindings?[$0.key] }
        bindings = next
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

    /// The renderer is done with `copy`. Its pixels still reach the client's
    /// memory here where the client gave some.
    private func finish(_ copy: Copy, _ outcome: RenderFrameCopyOutcome) {
        guard copies[copy.id] === copy else { return }
        switch outcome {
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
            deliverIfDone(copy)
        case .failed:
            fail(copy)
        }
    }

    private func settle(_ key: DisplaySubmissionID, _ presentation: FrameCopyPresentation?) {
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

    /// Stop `copy` from waiting for its frame's reply and presentation.
    private func forget(_ copy: Copy) {
        copy.taken = nil
        if let key = copy.awaiting {
            copy.awaiting = nil
            awaitingPresentation[key]?.removeAll { $0 === copy }
            if awaitingPresentation[key]?.isEmpty == true { awaitingPresentation[key] = nil }
        }
    }
}
