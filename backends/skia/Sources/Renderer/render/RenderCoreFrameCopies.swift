internal import FrameExecution
internal import FramePlanning
import NucleusDiagnostics
internal import NucleusGraphics
package import NucleusRendering
import RenderModel
import SkiaGraphiteBridge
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

/// A copy drawn into its destination surface, whose submission has not yet
/// completed.
@safe final class InFlightFrameCopy {
    @safe enum Stage {
        /// Drawn at `serial` with a frame its display has not answered. The
        /// copy holds a frame shown only once the display accepts it.
        case offered(serial: UInt64, readsBack: Bool, memory: FrameCopyMemory?)
        /// Drawn into a target; done when the GPU completes `serial`.
        case target(serial: UInt64)
        /// Drawn into an offscreen surface the GPU reads back.
        case readback(nucleus.skia.SurfaceReadback, memory: FrameCopyMemory?)
        /// Read back; a worker is writing the rows into memory.
        case writing(FrameCopyPixels)
    }

    let id: UInt64
    /// Its place among all the copies the core has drawn.
    let sequence: UInt64
    var stage: Stage
    var surface: nucleus.skia.Surface?
    var backing: AnyObject?
    let width: Int
    let height: Int
    /// When the wait for the GPU began: the display's decision is none of it.
    var startedAt: ContinuousClock.Instant
    let report: FrameCopyReport

    /// `copy`, whose recording was submitted at `serial`.
    init(
        _ copy: ReadyFrameCopy, sequence: UInt64, serial: UInt64,
        startedAt: ContinuousClock.Instant
    ) {
        let work = copy.target.copy
        id = work.id
        self.sequence = sequence
        stage = .offered(serial: serial, readsBack: work.readsBack, memory: copy.memory)
        unsafe surface = copy.target.surface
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

    /// Release the surface before the backing it wraps.
    func releaseSurface() {
        unsafe surface = nil
        backing = nil
    }

    deinit { releaseSurface() }
}

/// A copy whose destination can be drawn into, by a recording that has not
/// been submitted yet.
struct ReadyFrameCopy {
    let target: FrameCopyTarget
    let backing: AnyObject?
    let memory: FrameCopyMemory?
    let report: FrameCopyReport

    var id: UInt64 { target.copy.id }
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
            } else if composer != nil {
                "only Graphite draws copies"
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
        guard !isStalled, frameDriver != nil, composer == nil,
            admission.target(outputID: outputID) != nil, request.width > 0, request.height > 0,
            takesFrameCopies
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

    /// Make the destination of `copy`, for the recording `driver` is making to
    /// fill from an image of `bounds`. One that holds an earlier frame of
    /// `shown` gets only what it lacks. Nil when the destination cannot be
    /// made or the image does not hold all that the copy shows.
    func readyFrameCopy(
        _ copy: PendingFrameCopy<GPU.FrameTarget>, from bounds: RegionRect,
        showing shown: FrameCopySource?, driver: FrameDriver
    ) -> ReadyFrameCopy? {
        let request = copy.request
        let source =
            request.source.map {
                RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
            } ?? bounds
        guard !source.isEmpty, source.intersection(bounds) == source else { return nil }
        var memory: FrameCopyMemory?
        var readsBack = true
        switch request.destination {
        case .target:
            readsBack = false
        case .memory(let mapped):
            guard mapped.stride >= Int(request.width) * 4, mapped.height >= Int(request.height)
            else { return nil }
            memory = mapped
        case .pixels:
            break
        }
        guard let (surface, backing) = unsafe copySurface(for: request, driver: driver),
            unsafe surface.isValid(),
            unsafe surface.width() == request.width && surface.height() == request.height
        else { return nil }
        return unsafe ReadyFrameCopy(
            target: FrameCopyTarget(
                copy: FrameGraph.Copy(
                    id: copy.id, source: source, width: request.width, height: request.height,
                    repair: request.repair(copying: shown),
                    pointer: request.cursor.map {
                        RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                    }, readsBack: readsBack),
                surface: surface, cursor: request.cursor),
            backing: backing, memory: memory, report: copy.report)
    }

    /// `readyFrameCopy` for each of `copies`. Those it cannot make fail.
    func readyFrameCopies(
        _ copies: [PendingFrameCopy<GPU.FrameTarget>], from bounds: RegionRect,
        showing shown: FrameCopySource?, driver: FrameDriver
    ) -> [ReadyFrameCopy] {
        copies.compactMap { copy in
            let ready = readyFrameCopy(copy, from: bounds, showing: shown, driver: driver)
            if ready == nil { copy.report.send(.failed) }
            return ready
        }
    }

    /// The surface a copy draws into, and what lives as long as it: its
    /// target, or for memory and pixels an offscreen surface the GPU reads
    /// back.
    private func copySurface(
        for request: FrameCopyRequest<GPU.FrameTarget>, driver: FrameDriver
    ) -> (surface: nucleus.skia.Surface, backing: AnyObject?)? {
        switch request.destination {
        case .target(let target, let retaining):
            return unsafe gpu.makeSurface(for: target, recorder: driver.recorder).map {
                unsafe ($0, retaining)
            }
        case .memory, .pixels:
            return unsafe driver.captureSurface(width: request.width, height: request.height).map {
                unsafe ($0.surface, $0.hold)
            }
        }
    }

    /// Hold copies whose recording was submitted at `serial`, until
    /// `showFrameCopies` or `abandonFrameCopies` says whether what they hold
    /// was shown. Those in `failed` were not drawn in full: they fail now, and
    /// the GPU may still write their destinations. Returns the others' ids.
    func trackFrameCopies(
        _ copies: [ReadyFrameCopy], failed: Set<UInt64>, serial: UInt64
    ) -> [UInt64] {
        let startedAt = telemetryClock.now
        for copy in copies {
            frameCopySequence &+= 1
            inFlightFrameCopies[copy.id] = InFlightFrameCopy(
                copy, sequence: frameCopySequence, serial: serial, startedAt: startedAt)
        }
        abandonFrameCopies(copies.map(\.id).filter(failed.contains))
        publishCaptureQueueTelemetry()
        return copies.map(\.id).filter { !failed.contains($0) }
    }

    /// What giving a copy's drawn target to the client that reads it came to.
    /// Only the first two let the client read it.
    private enum CopyHandOver {
        /// The client reads the target where the renderer drew it.
        case notNeeded
        /// The client can read the target once the GPU completes `serial`.
        case submitted(serial: UInt64)
        /// The target is still the renderer's. The failure can have cost the
        /// core its renderer or its device, which failed every copy still
        /// owed one.
        case failed
    }

    /// Give a copy's drawn target to the client that reads it. The display has
    /// taken the frame by now, so a failure costs only copies, and whatever a
    /// lost renderer costs between two frames.
    private func handOver(_ target: nucleus.skia.Surface) -> CopyHandOver {
        guard GPU.handsOverCopies else { return .notNeeded }
        guard let driver = frameDriver else { return .failed }
        let submitted = unsafe submitRecording(of: driver) { recording, serial in
            unsafe gpu.handOver(target, recording: recording, submissionSerial: serial)
        }
        return submitted.map { .submitted(serial: $0) } ?? .failed
    }

    /// What the tracked copies `ids` hold was shown: give the targets to the
    /// clients that read them, read back the copies whose destination is
    /// memory, and complete them all as the GPU does.
    func showFrameCopies(_ ids: [UInt64]) {
        guard !ids.isEmpty else { return }
        let startedAt = telemetryClock.now
        for id in ids {
            // The failure of an earlier one can have ended this one.
            guard let copy = inFlightFrameCopies[id],
                case .offered(let serial, let readsBack, let memory) = copy.stage
            else { continue }
            copy.startedAt = startedAt
            // Nobody reads a cancelled copy, which only waits for the GPU.
            guard copy.report.isAwaited, let surface = unsafe copy.surface else {
                copy.stage = .target(serial: serial)
                continue
            }
            guard readsBack else {
                switch unsafe handOver(surface) {
                case .notNeeded: copy.stage = .target(serial: serial)
                case .submitted(let serial): copy.stage = .target(serial: serial)
                case .failed: abandonFrameCopies([id])
                }
                continue
            }
            let readback = unsafe context.beginSurfaceReadbackBGRA(surface)
            guard unsafe readback.isValid() else {
                inFlightFrameCopies[id] = nil
                copy.report.send(.failed)
                continue
            }
            copy.stage = unsafe .readback(readback, memory: memory)
        }
        capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
        publishCaptureQueueTelemetry()
    }

    /// Fail those of the tracked copies `ids` that nobody was given yet: their
    /// frame will not show, or they cannot be delivered. Their destinations
    /// stay alive until the GPU completes the frame.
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
        guard let driver = frameDriver, hasQueueRoom else { return fail() }
        let image: nucleus.skia.Image
        let shown: FrameGraph.Shown
        var source: ScanoutSource?
        switch admission.shown(outputID: outputID) {
        case .covered:
            // No one image holds what the output shows. A frame with copies
            // to serve is composed whole.
            return restoreFrameCopies(copies, outputID: outputID)
        case .client(let id):
            guard let buffer = scannedOutBuffers[outputID], buffer.source != nil,
                let pixels = unsafe buffer.image
            else { return fail() }
            unsafe image = pixels
            source = buffer.source
            shown = .client(
                PlanTextureReference(role: .content, handle: PlanTextureHandle(raw: id)))
        case .composition:
            if let kept = driver.stores.compositions.shown(by: outputID) {
                unsafe image = kept.image.presentationImage()
                shown = .composition(
                    RegionRect(x: 0, y: 0, width: kept.format.width, height: kept.format.height),
                    kept.format.range)
            } else if driver.stores.compositions.drawsDirectly(outputID) {
                // Only the display's images hold what it shows. The next frame
                // keeps a composition for the copies.
                return restoreFrameCopies(copies, outputID: outputID)
            } else {
                // A rejected offer may already have overwritten the last
                // composed image. Never deliver those unaccepted pixels.
                return fail()
            }
        }
        guard unsafe image.isValid() else { return fail() }
        let ready = unsafe readyFrameCopies(
            copies, from: RegionRect(x: 0, y: 0, width: image.width(), height: image.height()),
            showing: FrameCopySource(frame: admission.shownFrame(outputID: outputID)),
            driver: driver)
        guard !ready.isEmpty else { return }
        let failed = unsafe driver.draw(ready.map(\.target), of: shown, from: image)
        guard failed.count < ready.count else {
            driver.discardRecording()
            return fail()
        }
        // A client import replaced from now on retires after this copy.
        let submitted = unsafe submitRecording(of: driver) { recording, serial in
            if let source { return unsafe source.submit(recording, serial) }
            return unsafe gpu.submitOffscreen(
                recording, waitingOnClientSurfaces: [], submissionSerial: serial)
        }
        guard let submitted else { return fail() }
        showFrameCopies(trackFrameCopies(ready, failed: failed, serial: submitted))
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
            copy.releaseSurface()
            copy.report.send(written ? .copied(nil) : .failed)
        }
        // Each read is asked for itself. One the GPU finishes just after an
        // earlier one was found unfinished waits for the next poll with it.
        var readsFinished = true
        for copy in drawnFrameCopies {
            switch copy.stage {
            case .offered:
                continue
            case .target(let serial):
                guard serial <= completedSerial else { continue }
                inFlightFrameCopies[copy.id] = nil
                madeProgress = true
                plotFrameCopyLatency(copy)
                copy.releaseSurface()
                copy.report.send(.copied(nil))
            case .readback(let readback, let memory):
                readsFinished = unsafe readsFinished && readback.isComplete()
                guard readsFinished else { continue }
                madeProgress = true
                let pixels = unsafe FrameCopyPixels(
                    readback: readback, width: copy.width, height: copy.height)
                // The readback holds the rows; the surface is no longer read.
                copy.releaseSurface()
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
