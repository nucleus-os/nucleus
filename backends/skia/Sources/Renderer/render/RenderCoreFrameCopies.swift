internal import FrameExecution
internal import FramePlanning
import NucleusDiagnostics
internal import NucleusGraphics
package import NucleusRendering
import RenderModel
import Tracy

/// The consumer of one copy, whichever stage the copy is at. It hears one
/// outcome: a later one, or any after it is cancelled, reaches nobody.
final class FrameCopyReport {
    private var consumer: ((FrameCopyOutcome) -> Void)?

    init(_ consumer: @escaping (FrameCopyOutcome) -> Void) { self.consumer = consumer }

    /// Whether an outcome would still reach the consumer.
    var isAwaited: Bool { consumer != nil }

    func send(_ outcome: FrameCopyOutcome) {
        // The consumer can end other copies, or ask about this one.
        let consumer = consumer
        self.consumer = nil
        consumer?(outcome)
    }

    func cancel() { consumer = nil }
}

/// A copy that is not drawn yet.
struct PendingFrameCopy<Target> {
    let id: UInt64
    var request: FrameCopyRequest<Target>
    let report: FrameCopyReport
}

extension Array {
    /// Make the copy `id` take any frame, with `cursor` drawn over it.
    fileprivate mutating func release<Target>(_ id: UInt64, cursor: OutputCursor?)
    where Element == PendingFrameCopy<Target> {
        guard let index = firstIndex(where: { $0.id == id }) else { return }
        self[index].request.waitsForChange = false
        self[index].request.cursor = cursor
    }
}

/// A copy drawn into its destination, whose submission has not yet completed.
@safe final class InFlightFrameCopy {
    enum Stage {
        /// Drawn at `serial` with a frame its display has not answered. The
        /// copy holds a frame shown only once the display accepts it. `rows`
        /// are those of one that the CPU reads; any other copy's submission
        /// gives its target to whoever reads that.
        case offered(serial: UInt64, rows: PendingRows?, memory: FrameCopyMemory?)
        /// Drawn into a target; done when the GPU completes `serial`.
        case target(serial: UInt64)
        /// Drawn into memory of the GPU's, for the CPU to read.
        case readback(PendingRows, memory: FrameCopyMemory?)
        /// Read back; a worker is writing the rows into memory.
        case writing(FrameCopyPixels)
    }

    let id: UInt64
    /// Its place among all the copies the core has drawn.
    let sequence: UInt64
    var stage: Stage
    /// What lives as long as its target.
    var backing: AnyObject?
    let width: Int
    let height: Int
    /// When the wait for the GPU began: the display's decision is none of it.
    var startedAt: ContinuousClock.Instant
    let report: FrameCopyReport

    /// `copy`, which was submitted at `serial`. `rows` are those that the
    /// submission writes by itself.
    init<Target>(
        _ copy: ReadyFrameCopy<Target>, rows: (any CopiedRows)?, sequence: UInt64,
        serial: UInt64, startedAt: ContinuousClock.Instant
    ) {
        let work = copy.composed.copy
        id = work.id
        self.sequence = sequence
        stage = .offered(
            serial: serial, rows: rows.map { PendingRows(rows: $0, serial: serial) },
            memory: copy.memory)
        backing = copy.backing
        width = Int(work.width)
        height = Int(work.height)
        self.startedAt = startedAt
        report = copy.report
    }

    /// Whether the copy waits for its frame's display rather than the GPU.
    var awaitsDisplay: Bool {
        if case .offered = stage { true } else { false }
    }

    /// Let go of the target, which the GPU no longer writes.
    func releaseTarget() { backing = nil }
}

/// A copy that a submission still to be made can draw.
struct ReadyFrameCopy<Target> {
    let composed: ComposerCopy<Target>
    /// What lives as long as the destination.
    let backing: AnyObject?
    let memory: FrameCopyMemory?
    let report: FrameCopyReport

    var id: UInt64 { composed.copy.id }
}

extension RenderCore {
    // MARK: - Requests

    /// Copy `request.outputID`'s next frame. The output renders for it even
    /// when nothing on it changed, and the report on the frame that takes the
    /// copy names it. `completion` gets the outcome, never from this call.
    /// The caller names the copy, and keeps `id` apart from its other requests
    /// under way. Returns whether the copy is accepted; `completion` never
    /// hears of one that is not.
    package func requestFrameCopy(
        _ id: UInt64, _ request: FrameCopyRequest<GPU.FrameTarget>,
        completion: @escaping (FrameCopyOutcome) -> Void
    ) -> Bool {
        let refusal: String? =
            if isStalled {
                "the device stalled"
            } else if frameDriver == nil {
                "no frame driver"
            } else if admission.target(outputID: request.outputID) == nil {
                "no such output"
            } else if request.width <= 0 || request.height <= 0 {
                "an empty size"
            } else if !takesFrameCopies {
                "\(RenderCaptureLimits.maximumFrameCopies) copies outstanding"
            } else if let source = request.source,
                source.x < 0 || source.y < 0 || source.width <= 0 || source.height <= 0
            {
                "an invalid source region"
            } else {
                nil
            }
        if let refusal {
            NucleusLogger(subsystem: "capture").warning(
                "refused a frame copy of output \(request.outputID): \(refusal)")
            rejectCapture()
            return false
        }
        pendingFrameCopies[request.outputID, default: []].append(
            PendingFrameCopy(id: id, request: request, report: FrameCopyReport(completion)))
        publishCaptureQueueTelemetry()
        return true
    }

    /// Copy what `request.outputID` shows now, in a submission of its own,
    /// without waiting for a frame: the client buffer it scans out directly,
    /// or its composited image. While the display decides on a composed frame,
    /// whose pixels the composition already holds, the copy waits for its
    /// answer. `completion` can hear of a failure from this call. Returns
    /// whether the copy is accepted; see `requestFrameCopy` for `id`.
    package func copyShownFrame(
        _ id: UInt64, _ request: FrameCopyRequest<GPU.FrameTarget>,
        completion: @escaping (FrameCopyOutcome) -> Void
    ) -> Bool {
        let outputID = request.outputID
        guard !isStalled, frameDriver != nil, admission.target(outputID: outputID) != nil,
            request.width > 0, request.height > 0, takesFrameCopies
        else {
            rejectCapture()
            return false
        }
        let copy = PendingFrameCopy(
            id: id, request: request, report: FrameCopyReport(completion))
        if admission.offersComposition(outputID: outputID),
            case .composition = admission.shown(outputID: outputID)
        {
            awaitingAnswer[outputID, default: AwaitingAnswer()].shownFrameCopies.append(copy)
        } else {
            copyShownFrame([copy], outputID: outputID)
        }
        return true
    }

    /// Drop a copy's consumer, which hears nothing more of it. GPU work
    /// already submitted for it still completes before its destination is
    /// released.
    package func cancelFrameCopy(_ id: UInt64) {
        for (outputID, copies) in pendingFrameCopies {
            guard copies.contains(where: { $0.id == id }) else { continue }
            pendingFrameCopies[outputID] = copies.filter { $0.id != id }
            publishCaptureQueueTelemetry()
            return
        }
        for outputID in awaitingAnswer.keys {
            awaitingAnswer[outputID]?.shownFrameCopies.removeAll { $0.id == id }
            awaitingAnswer[outputID]?.directCopies.removeAll { $0.id == id }
        }
        inFlightFrameCopies[id]?.report.cancel()
    }

    /// Make the waiting copy `id` take its output's next frame, changed or
    /// not, drawing `cursor` over it. One already drawn keeps the cursor it
    /// had.
    package func releaseWaitingFrameCopy(_ id: UInt64, cursor: OutputCursor?) {
        for outputID in pendingFrameCopies.keys {
            pendingFrameCopies[outputID]?.release(id, cursor: cursor)
        }
        // It waits again if the display refuses the client's buffer.
        for outputID in awaitingAnswer.keys {
            awaitingAnswer[outputID]?.directCopies.release(id, cursor: cursor)
        }
    }

    /// Whether `outputID` has copies that ask for its next frame; copies that
    /// wait for a change do not.
    func hasPendingFrameCopies(_ outputID: UInt64) -> Bool {
        pendingFrameCopies[outputID]?.contains { !$0.request.waitsForChange } ?? false
    }

    var pendingFrameCopyCount: Int {
        pendingFrameCopies.values.reduce(0) { $0 + $1.count }
            + awaitingAnswer.values.reduce(0) {
                $0 + $1.directCopies.count + $1.shownFrameCopies.count
            }
    }

    /// Whether another copy is taken beside those under way.
    var takesFrameCopies: Bool {
        pendingFrameCopyCount + inFlightFrameCopies.count < RenderCaptureLimits.maximumFrameCopies
    }

    /// Take `outputID`'s waiting copies for the frame that serves them: those
    /// `named`, or all of them for nil, as far as `isServed` agrees. One
    /// cancelled since the frame was prepared is gone, and one asked for since
    /// waits for the next.
    func takeFrameCopies(
        _ outputID: UInt64, _ named: [UInt64]?,
        where isServed: (FrameCopyRequest<GPU.FrameTarget>) -> Bool = { _ in true }
    ) -> [PendingFrameCopy<GPU.FrameTarget>] {
        guard let waiting = pendingFrameCopies.removeValue(forKey: outputID) else { return [] }
        let names = named.map(Set.init)
        var taken: [PendingFrameCopy<GPU.FrameTarget>] = []
        var left: [PendingFrameCopy<GPU.FrameTarget>] = []
        for copy in waiting {
            if names?.contains(copy.id) != false, isServed(copy.request) {
                taken.append(copy)
            } else {
                left.append(copy)
            }
        }
        if !left.isEmpty { pendingFrameCopies[outputID] = left }
        return taken
    }

    /// Take every copy not yet drawn: those waiting for a frame, and those
    /// waiting to see which one a display shows.
    func takeWaitingFrameCopies() -> [PendingFrameCopy<GPU.FrameTarget>] {
        var waiting = pendingFrameCopies.values.flatMap { $0 }
        pendingFrameCopies.removeAll()
        for outputID in awaitingAnswer.keys {
            waiting += awaitingAnswer[outputID]?.shownFrameCopies ?? []
            waiting += awaitingAnswer[outputID]?.directCopies ?? []
            awaitingAnswer[outputID]?.shownFrameCopies = []
            awaitingAnswer[outputID]?.directCopies = []
        }
        return waiting
    }

    /// Return copies a frame took but could not serve; they wait for the
    /// output's next frame.
    func restoreFrameCopies(_ copies: [PendingFrameCopy<GPU.FrameTarget>], outputID: UInt64) {
        guard !copies.isEmpty else { return }
        pendingFrameCopies[outputID, default: []].insert(contentsOf: copies, at: 0)
    }

    /// Fail `outputID`'s waiting copies: the output is gone.
    func failFrameCopies(outputID: UInt64) {
        for copy in takeFrameCopies(outputID, nil) { copy.report.send(.failed) }
    }

    // MARK: - Recording

    /// Make the destination of `copy`, for the next submission to fill from an
    /// image of `bounds`. One that holds an earlier frame of `shown` gets only
    /// what it lacks. Nil when the destination cannot be made or the image does
    /// not hold all that the copy shows.
    func readyFrameCopy(
        _ copy: PendingFrameCopy<GPU.FrameTarget>, from bounds: RegionRect,
        showing shown: FrameCopySource?
    ) -> ReadyFrameCopy<GPU.FrameTarget>? {
        let request = copy.request
        let source =
            request.source.map {
                RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
            } ?? bounds
        guard !source.isEmpty, source.intersection(bounds) == source else { return nil }
        var destination = ComposerCopy<GPU.FrameTarget>.Destination.rows
        var backing: AnyObject?
        var memory: FrameCopyMemory?
        switch request.destination {
        case .target(let target, let retaining):
            destination = .target(target)
            backing = retaining
        case .memory(let mapped):
            guard mapped.stride >= Int(request.width) * 4, mapped.height >= Int(request.height)
            else { return nil }
            memory = mapped
        case .pixels:
            break
        }
        let readsBack = if case .rows = destination { true } else { false }
        return ReadyFrameCopy(
            composed: ComposerCopy(
                FrameGraph.Copy(
                    id: copy.id, source: source, width: request.width, height: request.height,
                    repair: request.repair(copying: shown),
                    pointer: request.cursor.map {
                        RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                    }, readsBack: readsBack),
                into: destination, cursor: request.cursor),
            backing: backing, memory: memory, report: copy.report)
    }

    /// `readyFrameCopy` for each of `copies`. Those it cannot make fail.
    func readyFrameCopies(
        _ copies: [PendingFrameCopy<GPU.FrameTarget>], from bounds: RegionRect,
        showing shown: FrameCopySource?
    ) -> [ReadyFrameCopy<GPU.FrameTarget>] {
        let ready = copies.compactMap { copy in
            let ready = readyFrameCopy(copy, from: bounds, showing: shown)
            if ready == nil { copy.report.send(.failed) }
            return ready
        }
        // When every request failed there is no submission to report the drained queue.
        if ready.isEmpty && !copies.isEmpty { publishCaptureQueueTelemetry() }
        return ready
    }

    /// Hold copies that were submitted at `serial`, until `showFrameCopies` or
    /// `abandonFrameCopies` says whether what they hold was shown. `drawn` says
    /// what the submission did for them. Those it did not draw in full fail now,
    /// and the GPU may still write their destinations. Returns the others' ids.
    func trackFrameCopies(
        _ copies: [ReadyFrameCopy<GPU.FrameTarget>], drawn: DrawnCopies, serial: UInt64
    ) -> [UInt64] {
        guard !copies.isEmpty else { return [] }
        let startedAt = telemetryClock.now
        var failed: [UInt64] = []
        var tracked: [UInt64] = []
        for copy in copies {
            frameCopySequence &+= 1
            inFlightFrameCopies[copy.id] = InFlightFrameCopy(
                copy, rows: drawn.rows[copy.id], sequence: frameCopySequence, serial: serial,
                startedAt: startedAt)
            if drawn.failed.contains(copy.id) {
                failed.append(copy.id)
            } else {
                tracked.append(copy.id)
            }
        }
        abandonFrameCopies(failed)
        publishCaptureQueueTelemetry()
        return tracked
    }

    /// What the tracked copies `ids` hold was shown: complete them as the GPU
    /// does.
    func showFrameCopies(_ ids: [UInt64]) {
        guard !ids.isEmpty else { return }
        let startedAt = telemetryClock.now
        for id in ids {
            guard let copy = inFlightFrameCopies[id],
                case .offered(let serial, let rows, let memory) = copy.stage
            else { continue }
            copy.startedAt = startedAt
            // Nobody reads a cancelled copy, which only waits for the GPU.
            if let rows, copy.report.isAwaited {
                copy.stage = .readback(rows, memory: memory)
            } else {
                copy.stage = .target(serial: serial)
            }
        }
        capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
        publishCaptureQueueTelemetry()
    }

    /// Fail those of the tracked copies `ids` that nobody was given yet: their
    /// frame will not show, or drew them only in part. Their destinations stay
    /// alive until the GPU completes the frame.
    func abandonFrameCopies(_ ids: [UInt64]) {
        guard !ids.isEmpty else { return }
        let startedAt = telemetryClock.now
        for id in ids {
            guard let copy = inFlightFrameCopies[id],
                case .offered(let serial, _, _) = copy.stage
            else { continue }
            copy.startedAt = startedAt
            copy.stage = .target(serial: serial)
            copy.report.send(.failed)
        }
        capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
    }

    /// Copy what `outputID` shows into `copies` in a submission of their own:
    /// the client attachment it scans out directly, waiting
    /// on its acquire when one is pending, or else the output's composited
    /// image.
    func copyShownFrame(_ copies: [PendingFrameCopy<GPU.FrameTarget>], outputID: UInt64) {
        guard !copies.isEmpty else { return }
        func fail() { for copy in copies { copy.report.send(.failed) } }
        guard let composer, hasQueueRoom else { return fail() }
        let shown: ShownImage
        switch admission.shown(outputID: outputID) {
        case .covered:
            // No one image holds what the output shows. A frame with copies
            // to serve is composed whole.
            return restoreFrameCopies(copies, outputID: outputID)
        case .client(let id):
            guard let buffer = scannedOutBuffers[outputID], let source = buffer.source,
                let format = buffer.format
            else { return fail() }
            shown = .client(id, format, source, buffer.color)
        case .composition:
            if let format = composer.kept.formatShown(by: outputID) {
                shown = .composition(outputID, format)
            } else if composer.kept.drawsDirectly(outputID) {
                // Only the display's images hold what it shows. The next frame
                // keeps a composition for the copies.
                return restoreFrameCopies(copies, outputID: outputID)
            } else {
                // A rejected offer may already have overwritten the last
                // composed image. Never deliver those unaccepted pixels.
                return fail()
            }
        }
        let ready = readyFrameCopies(
            copies, from: shown.bounds,
            showing: FrameCopySource(frame: admission.shownFrame(outputID: outputID)))
        guard !ready.isEmpty else { return }
        guard let submitted = compose(ready.map(\.composed), of: shown.subject, with: composer)
        else { return fail() }
        showFrameCopies(
            trackFrameCopies(ready, drawn: submitted.drawn, serial: submitted.serial))
    }

    /// The one image that holds what an output shows.
    private enum ShownImage {
        /// The composition it keeps.
        case composition(UInt64, CompositionFormat)
        /// The client's buffer that its display was given, and the colors its
        /// client declared then.
        case client(UInt64, CompositionFormat, ScanoutSource, ClientSurfaceColor?)

        var bounds: RegionRect {
            switch self {
            case .composition(_, let format), .client(_, let format, _, _):
                RegionRect(x: 0, y: 0, width: format.width, height: format.height)
            }
        }

        /// The image as a composer finds it.
        var subject: ComposerSubject {
            switch self {
            case .composition(let output, _): .output(output)
            case .client(let id, _, let source, let color):
                .scannedOut(
                    ScannedOutClient(surface: id, source: source) { isOpaque in
                        color?.decoding(isOpaque: isOpaque)
                    })
            }
        }
    }

    /// Have `composer` draw `copies` of `subject`, whose pictures `lease` holds,
    /// in a submission of their own. Nil when nothing was submitted.
    func compose(
        _ copies: [ComposerCopy<GPU.FrameTarget>], of subject: ComposerSubject,
        holding lease: SnapshotLease? = nil, with composer: any FrameComposer<GPU.FrameTarget>
    ) -> (drawn: DrawnCopies, serial: UInt64)? {
        let submission = submit("a copy") { serial throws(ComposerFailure) in
            try composer.copy(
                copies, of: subject, as: serial,
                showing: RenderCoreComposerSource(owner: self, lease: lease))
        }
        guard case .submitted(let drawn, let serial) = submission else { return nil }
        return (drawn, serial)
    }

    // MARK: - Completion

    /// The copies in flight, in the order they were drawn.
    var drawnFrameCopies: [InFlightFrameCopy] {
        inFlightFrameCopies.values.sorted { $0.sequence < $1.sequence }
    }

    /// Complete the copies whose GPU work or memory write finished. What the
    /// GPU finished completes in the order it was drawn. Writes into clients'
    /// memory run side by side, so that a slow one holds back no other
    /// client, and complete as they finish.
    func pollFrameCopies(completedSerial: UInt64) -> Bool {
        var madeProgress = false
        for (id, written) in frameCopyWriter.takeFinished() {
            guard let copy = inFlightFrameCopies.removeValue(forKey: id) else { continue }
            madeProgress = true
            plotFrameCopyLatency(copy)
            copy.report.send(written ? .copied(nil) : .failed)
        }
        for copy in drawnFrameCopies {
            switch copy.stage {
            case .offered:
                continue
            case .target(let serial):
                guard serial <= completedSerial else { continue }
                inFlightFrameCopies[copy.id] = nil
                madeProgress = true
                plotFrameCopyLatency(copy)
                copy.releaseTarget()
                copy.report.send(.copied(nil))
            case .readback(let pending, let memory):
                guard pending.serial <= completedSerial else { continue }
                madeProgress = true
                let pixels = FrameCopyPixels(
                    pending.rows, width: copy.width, height: copy.height)
                if let memory, copy.report.isAwaited {
                    copy.stage = .writing(pixels)
                    frameCopyWriter.write(pixels, into: memory, id: copy.id)
                } else {
                    inFlightFrameCopies[copy.id] = nil
                    plotFrameCopyLatency(copy)
                    copy.report.send(.copied(pixels))
                }
            case .writing:
                continue
            }
        }
        return madeProgress
    }

    private func plotFrameCopyLatency(_ copy: InFlightFrameCopy) {
        Trace.plot(
            "swift.nucleus.renderer.capture.frame_copy_ns",
            elapsedNanoseconds(copy.startedAt, telemetryClock.now))
    }
}
