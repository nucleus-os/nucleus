package import NucleusRendering
import NucleusDiagnostics
import SkiaGraphiteBridge
import Tracy

/// A copy that is not drawn yet.
struct PendingFrameCopy<Target> {
    let id: UInt64
    var request: FrameCopyRequest<Target>
    let completion: (FrameCopyOutcome) -> Void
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
    var stage: Stage
    var surface: nucleus.skia.Surface?
    var backing: AnyObject?
    let width: Int
    let height: Int
    /// When the wait for the GPU began: the display's decision is none of it.
    var startedAt: ContinuousClock.Instant
    /// Nil once the copy reported its outcome or its consumer cancelled it.
    var completion: ((FrameCopyOutcome) -> Void)?

    init(
        id: UInt64, stage: Stage, surface: nucleus.skia.Surface, backing: AnyObject?,
        width: Int, height: Int, startedAt: ContinuousClock.Instant,
        completion: @escaping (FrameCopyOutcome) -> Void
    ) {
        self.id = id
        self.stage = stage
        unsafe self.surface = unsafe surface
        self.backing = backing
        self.width = width
        self.height = height
        self.startedAt = startedAt
        self.completion = completion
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

/// A copy drawn into a recording that has not been submitted yet.
@safe struct RecordedFrameCopy {
    let id: UInt64
    let surface: nucleus.skia.Surface
    let backing: AnyObject?
    let memory: FrameCopyMemory?
    let readsBack: Bool
    let width: Int
    let height: Int
    let completion: (FrameCopyOutcome) -> Void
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
            } else if outputTargets[request.outputID] == nil {
                "no such output"
            } else if request.width <= 0 || request.height <= 0 {
                "an empty size"
            } else if pendingFrameCopyCount + inFlightFrameCopies.count
                >= RenderCaptureLimits.maximumFrameCopies
            {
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
            PendingFrameCopy(id: id, request: request, completion: completion))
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
        guard !isStalled, frameDriver != nil, outputTargets[outputID] != nil,
            request.width > 0, request.height > 0
        else {
            rejectCapture()
            return false
        }
        let copy = PendingFrameCopy(id: id, request: request, completion: completion)
        if offeredFrames[outputID]?.composed != nil, directFrames[outputID] == nil {
            offeredFrames[outputID]?.shownFrameCopies.append(copy)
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
        for outputID in offeredFrames.keys {
            offeredFrames[outputID]?.shownFrameCopies.removeAll { $0.id == id }
            offeredFrames[outputID]?.directCopies.removeAll { $0.id == id }
        }
        inFlightFrameCopies[id]?.completion = nil
    }

    /// Make the waiting copy `id` take its output's next frame, changed or
    /// not, drawing `cursor` over it. One already drawn keeps the cursor it
    /// had.
    package func releaseWaitingFrameCopy(_ id: UInt64, cursor: OutputCursor?) {
        for outputID in pendingFrameCopies.keys {
            pendingFrameCopies[outputID]?.release(id, cursor: cursor)
        }
        // It waits again if the display refuses the client's buffer.
        for outputID in offeredFrames.keys {
            offeredFrames[outputID]?.directCopies.release(id, cursor: cursor)
        }
    }

    /// Whether `outputID` has copies that ask for its next frame; copies that
    /// wait for a change do not.
    func hasPendingFrameCopies(_ outputID: UInt64) -> Bool {
        pendingFrameCopies[outputID]?.contains { !$0.request.waitsForChange } ?? false
    }

    var pendingFrameCopyCount: Int {
        pendingFrameCopies.values.reduce(0) { $0 + $1.count }
            + offeredFrames.values.reduce(0) { $0 + $1.directCopies.count }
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
        for outputID in offeredFrames.keys {
            waiting += offeredFrames[outputID]?.shownFrameCopies ?? []
            waiting += offeredFrames[outputID]?.directCopies ?? []
            offeredFrames[outputID]?.shownFrameCopies = []
            offeredFrames[outputID]?.directCopies = []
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
        for copy in takeFrameCopies(outputID, nil) { copy.completion(.failed) }
    }

    // MARK: - Recording

    /// Draw each copy of `source` into its destination in the recording
    /// `driver` is making. A destination that holds an earlier frame of
    /// `shown` gets only what it lacks. Copies whose destination cannot be
    /// made fail at once.
    func drawFrameCopies(
        _ copies: [PendingFrameCopy<GPU.FrameTarget>], from source: nucleus.skia.Image,
        showing shown: FrameCopySource?, driver: FrameDriver
    ) -> [RecordedFrameCopy] {
        let recorder = unsafe driver.recorder
        guard unsafe source.isValid() else {
            for copy in copies { copy.completion(.failed) }
            return []
        }
        var recorded: [RecordedFrameCopy] = []
        for copy in copies {
            let request = copy.request
            var backing: AnyObject?
            var memory: FrameCopyMemory?
            var readsBack = true
            switch request.destination {
            case .target(_, let retaining):
                backing = retaining
                readsBack = false
            case .memory(let mapped):
                guard mapped.stride >= Int(request.width) * 4, mapped.height >= Int(request.height)
                else {
                    copy.completion(.failed)
                    continue
                }
                memory = mapped
            case .pixels:
                break
            }
            guard let surface = unsafe copySurface(for: request, recorder: recorder),
                unsafe surface.isValid()
            else {
                copy.completion(.failed)
                continue
            }
            var region: nucleus.skia.RectF?
            if let source = request.source {
                var rect = nucleus.skia.RectF()
                rect.x = Float(source.x)
                rect.y = Float(source.y)
                rect.width = Float(source.width)
                rect.height = Float(source.height)
                region = rect
            }
            func draw() -> Bool {
                guard unsafe FramePlanRenderer.present(source, source: region, onto: surface)
                else { return false }
                guard let cursor = request.cursor else { return true }
                return unsafe driver.drawCursor(
                    cursor, onto: surface, source: request.source,
                    sourceWidth: source.width(), sourceHeight: source.height())
            }
            let drawn =
                if let repair = request.repair(copying: shown) {
                    repair.rectangles.allSatisfy {
                        unsafe FramePlanRenderer.clipped(surface.getCanvas(), to: $0, draw)
                    }
                } else { draw() }
            guard drawn else {
                copy.completion(.failed)
                continue
            }
            unsafe recorded.append(
                RecordedFrameCopy(
                    id: copy.id, surface: surface, backing: backing, memory: memory,
                    readsBack: readsBack, width: Int(request.width),
                    height: Int(request.height), completion: copy.completion))
        }
        return recorded
    }

    /// The surface a copy draws into: its target, or for memory and pixels an
    /// offscreen surface the GPU reads back. Captures hold 8-bit sRGB, so the
    /// offscreen surface does too.
    private func copySurface(
        for request: FrameCopyRequest<GPU.FrameTarget>, recorder: nucleus.skia.Recorder
    ) -> nucleus.skia.Surface? {
        switch request.destination {
        case .target(let target, _):
            return unsafe gpu.makeSurface(for: target, recorder: recorder)
        case .memory, .pixels:
            return unsafe recorder.makeOffscreenSurface(request.width, request.height, .standard)
        }
    }

    /// Hold copies whose recording was submitted at `serial`, until
    /// `showFrameCopies` or `abandonFrameCopies` says whether what they hold
    /// was shown. Returns their ids.
    func trackFrameCopies(_ copies: [RecordedFrameCopy], serial: UInt64) -> [UInt64] {
        let startedAt = telemetryClock.now
        for copy in copies {
            let serial = unsafe copy.readsBack ? serial : handOver(copy.surface) ?? serial
            inFlightFrameCopies[copy.id] = unsafe InFlightFrameCopy(
                id: copy.id,
                stage: .offered(serial: serial, readsBack: copy.readsBack, memory: copy.memory),
                surface: copy.surface, backing: copy.backing,
                width: copy.width, height: copy.height, startedAt: startedAt,
                completion: copy.completion)
        }
        publishCaptureQueueTelemetry()
        return copies.map(\.id)
    }

    /// Give a copy's drawn target to the client that reads it. Returns the
    /// submission after which the client can; nil when nothing had to run.
    private func handOver(_ target: nucleus.skia.Surface) -> UInt64? {
        guard GPU.handsOverCopies, let driver = frameDriver else { return nil }
        let serial = allocateSubmissionSerial()
        let result = unsafe driver.submitRecording {
            unsafe gpu.handOver(target, recording: $0, submissionSerial: serial)
        }
        guard let result, acceptGraphiteSubmission(result) else { return nil }
        lastSubmittedSerial = serial
        return serial
    }

    /// What the tracked copies `ids` hold was shown: complete them as the GPU
    /// does, reading back the ones whose destination is memory.
    func showFrameCopies(_ ids: [UInt64]) {
        guard !ids.isEmpty else { return }
        let startedAt = telemetryClock.now
        for id in ids {
            guard let copy = inFlightFrameCopies[id],
                case .offered(let serial, let readsBack, let memory) = copy.stage
            else { continue }
            copy.startedAt = startedAt
            // Nobody reads a cancelled copy, which only waits for the GPU.
            guard readsBack, copy.completion != nil, let surface = unsafe copy.surface else {
                copy.stage = .target(serial: serial)
                continue
            }
            let readback = unsafe context.beginSurfaceReadbackBGRA(surface)
            guard unsafe readback.isValid() else {
                inFlightFrameCopies[id] = nil
                copy.completion?(.failed)
                continue
            }
            copy.stage = unsafe .readback(readback, memory: memory)
        }
        capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
        publishCaptureQueueTelemetry()
    }

    /// Fail the tracked copies `ids` of a frame that will not show; their
    /// destinations stay alive until the GPU completes it.
    func abandonFrameCopies(_ ids: [UInt64]) {
        guard !ids.isEmpty else { return }
        let startedAt = telemetryClock.now
        for id in ids {
            guard let copy = inFlightFrameCopies[id],
                case .offered(let serial, _, _) = copy.stage
            else { continue }
            copy.startedAt = startedAt
            copy.stage = .target(serial: serial)
            let completion = copy.completion
            copy.completion = nil
            completion?(.failed)
        }
        capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
    }

    /// Copy what `outputID` shows into `copies` in a submission of their own:
    /// the client attachment it scans out directly, waiting
    /// on its acquire when one is pending, or else the output's composited
    /// image.
    func copyShownFrame(_ copies: [PendingFrameCopy<GPU.FrameTarget>], outputID: UInt64) {
        guard !copies.isEmpty else { return }
        guard let driver = frameDriver else {
            for copy in copies { copy.completion(.failed) }
            return
        }
        let direct = directFrames[outputID]
        if direct?.cover != nil {
            // No one image holds what the output shows. A frame with copies
            // to serve is composed whole.
            restoreFrameCopies(copies, outputID: outputID)
            return
        }
        let image: nucleus.skia.Image?
        if let direct {
            unsafe image = direct.source == nil ? nil : direct.image
        } else if let accumulator = driver.accumulator(for: outputID), !accumulator.needsFullRedraw
        {
            unsafe image = accumulator.presentationImage()
        } else if driver.drawsDirectly(outputID) {
            // Only the display's images hold what it shows. The next frame
            // keeps a composition for the copies.
            restoreFrameCopies(copies, outputID: outputID)
            return
        } else {
            // A rejected offer may already have overwritten the last
            // composed image. Never deliver those unaccepted pixels.
            unsafe image = nil
        }
        guard let source = unsafe image else {
            for copy in copies { copy.completion(.failed) }
            return
        }
        let recorded = unsafe drawFrameCopies(
            copies, from: source,
            showing: FrameCopySource(frame: shownFrame(outputID: outputID)), driver: driver)
        guard !recorded.isEmpty else { return }
        let serial = allocateSubmissionSerial()
        let result = unsafe driver.submitRecording { recording in
            if let source = direct?.source {
                return unsafe source.submit(recording, serial)
            }
            return unsafe gpu.submitOffscreen(
                recording, waitingOnClientSurfaces: [], submissionSerial: serial)
        }
        guard let result, acceptGraphiteSubmission(result) else {
            for copy in recorded { copy.completion(.failed) }
            return
        }
        // A client import replaced from now on retires after this copy.
        lastSubmittedSerial = serial
        showFrameCopies(trackFrameCopies(recorded, serial: serial))
    }

    // MARK: - Completion

    /// Complete the copies whose GPU work or memory write finished.
    func pollFrameCopies(completedSerial: UInt64) -> Bool {
        var madeProgress = false
        for (id, written) in frameCopyWriter.takeFinished() {
            guard let copy = inFlightFrameCopies.removeValue(forKey: id) else { continue }
            madeProgress = true
            plotFrameCopyLatency(copy)
            copy.releaseSurface()
            copy.completion?(written ? .copied(nil) : .failed)
        }
        for copy in Array(inFlightFrameCopies.values) {
            switch copy.stage {
            case .offered:
                continue
            case .target(let serial):
                guard serial <= completedSerial else { continue }
                inFlightFrameCopies[copy.id] = nil
                madeProgress = true
                plotFrameCopyLatency(copy)
                copy.releaseSurface()
                copy.completion?(.copied(nil))
            case .readback(let readback, let memory):
                guard unsafe readback.isComplete() else { continue }
                madeProgress = true
                let pixels = unsafe FrameCopyPixels(
                    readback: readback, width: copy.width, height: copy.height)
                // The readback holds the rows; the surface is no longer read.
                copy.releaseSurface()
                if let memory, copy.completion != nil {
                    copy.stage = .writing(pixels)
                    frameCopyWriter.write(pixels, into: memory, id: copy.id)
                } else {
                    inFlightFrameCopies[copy.id] = nil
                    plotFrameCopyLatency(copy)
                    copy.completion?(.copied(pixels))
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
