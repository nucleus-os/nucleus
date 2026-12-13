import NucleusDiagnostics
import NucleusSkiaGraphiteBridge
import Tracy

/// A copy waiting for its output's next frame.
struct PendingFrameCopy<Target> {
    let id: UInt64
    var request: FrameCopyRequest<Target>
    let onEvent: @MainActor (FrameCopyEvent) -> Void
}

/// A copy drawn into its destination surface, whose submission has not yet
/// completed.
@safe final class InFlightFrameCopy {
    @safe enum Stage {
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
    let startedAt: ContinuousClock.Instant
    /// Nil once the copy reported its outcome or its consumer cancelled it.
    var onEvent: (@MainActor (FrameCopyEvent) -> Void)?

    init(
        id: UInt64, stage: Stage, surface: nucleus.skia.Surface, backing: AnyObject?,
        width: Int, height: Int, startedAt: ContinuousClock.Instant,
        onEvent: @escaping @MainActor (FrameCopyEvent) -> Void
    ) {
        self.id = id
        self.stage = stage
        unsafe self.surface = unsafe surface
        self.backing = backing
        self.width = width
        self.height = height
        self.startedAt = startedAt
        self.onEvent = onEvent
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
    let onEvent: @MainActor (FrameCopyEvent) -> Void
}

@MainActor
extension RenderCore {
    // MARK: - Requests

    /// Copy `request.outputID`'s next frame. The output renders for it even
    /// when nothing on it changed. `onEvent` reports how the frame showed,
    /// then the copy's outcome; it is never called from this call. Returns the
    /// copy's id for `cancelFrameCopy`, or nil when the copy is refused.
    @discardableResult
    package func requestFrameCopy(
        _ request: FrameCopyRequest<GPU.FrameTarget>,
        onEvent: @escaping @MainActor (FrameCopyEvent) -> Void
    ) -> UInt64? {
        let refusal: String? =
            if captureWorkStalled {
                "capture work stalled"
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
            return nil
        }
        let id = allocateCaptureRequestID()
        pendingFrameCopies[request.outputID, default: []].append(
            PendingFrameCopy(id: id, request: request, onEvent: onEvent))
        publishCaptureQueueTelemetry()
        return id
    }

    /// Copy what `request.outputID` shows now, in a submission of its own,
    /// without waiting for a frame: the client buffer it scans out directly,
    /// or its composited image. `onEvent` can report `.unchanged` or
    /// failure synchronously.
    @discardableResult
    package func copyShownFrame(
        _ request: FrameCopyRequest<GPU.FrameTarget>,
        onEvent: @escaping @MainActor (FrameCopyEvent) -> Void
    ) -> UInt64? {
        guard !captureWorkStalled, frameDriver != nil, outputTargets[request.outputID] != nil,
            request.width > 0, request.height > 0
        else {
            rejectCapture()
            return nil
        }
        let id = allocateCaptureRequestID()
        copyShownFrame(
            [PendingFrameCopy(id: id, request: request, onEvent: onEvent)],
            outputID: request.outputID,
            event: .unchanged(frame: shownFrameCounts[request.outputID] ?? 0))
        return id
    }

    /// Drop a copy's consumer: its events stop. GPU work already submitted
    /// for it still completes before its destination is released.
    package func cancelFrameCopy(_ id: UInt64) {
        for (outputID, copies) in pendingFrameCopies {
            guard copies.contains(where: { $0.id == id }) else { continue }
            pendingFrameCopies[outputID] = copies.filter { $0.id != id }
            publishCaptureQueueTelemetry()
            return
        }
        inFlightFrameCopies[id]?.onEvent = nil
    }

    /// Make the waiting copy `id` take its output's next frame, changed or
    /// not, drawing `overlay` over it. False when no such copy waits.
    @discardableResult
    package func releaseWaitingFrameCopy(_ id: UInt64, overlay: CaptureOverlay?) -> Bool {
        for (outputID, copies) in pendingFrameCopies {
            guard let index = copies.firstIndex(where: { $0.id == id }) else { continue }
            pendingFrameCopies[outputID]?[index].request.waitsForChange = false
            pendingFrameCopies[outputID]?[index].request.overlay = overlay
            return true
        }
        return false
    }

    /// Whether `outputID` has copies that ask for its next frame; copies that
    /// wait for a change do not.
    func hasPendingFrameCopies(_ outputID: UInt64) -> Bool {
        pendingFrameCopies[outputID]?.contains { !$0.request.waitsForChange } ?? false
    }

    var pendingFrameCopyCount: Int {
        pendingFrameCopies.values.reduce(0) { $0 + $1.count }
    }

    /// Take `outputID`'s waiting copies for the frame it renders now.
    func takeFrameCopies(_ outputID: UInt64) -> [PendingFrameCopy<GPU.FrameTarget>] {
        pendingFrameCopies.removeValue(forKey: outputID) ?? []
    }

    /// Return copies a frame took but could not serve; they wait for the
    /// output's next frame.
    func restoreFrameCopies(_ copies: [PendingFrameCopy<GPU.FrameTarget>], outputID: UInt64) {
        guard !copies.isEmpty else { return }
        pendingFrameCopies[outputID, default: []].insert(contentsOf: copies, at: 0)
    }

    /// Fail `outputID`'s waiting copies: the output is gone.
    func failFrameCopies(outputID: UInt64) {
        for copy in takeFrameCopies(outputID) { copy.onEvent(.failed) }
    }

    // MARK: - Recording

    /// Draw each copy of `source` into its destination with `recorder`.
    /// Copies whose destination cannot be made fail at once.
    func drawFrameCopies(
        _ copies: [PendingFrameCopy<GPU.FrameTarget>], from source: nucleus.skia.Image,
        recorder: nucleus.skia.Recorder
    ) -> [RecordedFrameCopy] {
        guard unsafe source.isValid() else {
            for copy in copies { copy.onEvent(.failed) }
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
                    copy.onEvent(.failed)
                    continue
                }
                memory = mapped
            case .pixels:
                break
            }
            guard let surface = unsafe copySurface(for: request, recorder: recorder),
                unsafe surface.isValid()
            else {
                copy.onEvent(.failed)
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
            guard unsafe FramePlanRenderer.present(source, source: region, onto: surface) else {
                copy.onEvent(.failed)
                continue
            }
            if let overlay = request.overlay {
                unsafe drawOverlay(
                    overlay, onto: surface, recorder: recorder, source: request.source,
                    sourceWidth: unsafe source.width(), sourceHeight: unsafe source.height())
            }
            unsafe recorded.append(
                RecordedFrameCopy(
                    id: copy.id, surface: surface, backing: backing, memory: memory,
                    readsBack: readsBack, width: Int(request.width),
                    height: Int(request.height), onEvent: copy.onEvent))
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

    /// Draw `overlay`, positioned in output pixels, over a copy of `source`
    /// scaled into `surface`.
    private func drawOverlay(
        _ overlay: CaptureOverlay, onto surface: nucleus.skia.Surface,
        recorder: nucleus.skia.Recorder, source: FrameCopyRegion?,
        sourceWidth: Int32, sourceHeight: Int32
    ) {
        guard overlay.width > 0, overlay.height > 0,
            overlay.rgbaPixels.count >= Int(overlay.width) * Int(overlay.height) * 4
        else { return }
        let region =
            source ?? FrameCopyRegion(x: 0, y: 0, width: sourceWidth, height: sourceHeight)
        guard region.width > 0, region.height > 0 else { return }
        let decoded = nucleus.skia.makeRasterImageRGBA(
            overlay.width, overlay.height, overlay.rgbaPixels.span)
        let image = unsafe recorder.makeTextureImage(decoded)
        guard unsafe image.isValid() else { return }
        let scaleX = Float(unsafe surface.width()) / Float(region.width)
        let scaleY = Float(unsafe surface.height()) / Float(region.height)
        var src = nucleus.skia.RectF()
        src.width = Float(overlay.width)
        src.height = Float(overlay.height)
        var dst = nucleus.skia.RectF()
        dst.x = Float(overlay.x - region.x) * scaleX
        dst.y = Float(overlay.y - region.y) * scaleY
        dst.width = Float(overlay.width) * scaleX
        dst.height = Float(overlay.height) * scaleY
        var paint = nucleus.skia.Paint()
        paint.blend = nucleus.skia.BlendMode.srcOver
        unsafe surface.getCanvas().drawImageRect(image, src, dst, paint)
    }

    /// Track copies whose recording was submitted at `serial`; read back the
    /// ones whose destination is memory, after that submission.
    func submittedFrameCopies(_ copies: [RecordedFrameCopy], serial: UInt64) {
        let startedAt = telemetryClock.now
        for copy in copies {
            let stage: InFlightFrameCopy.Stage
            if copy.readsBack {
                let readback = unsafe context.beginSurfaceReadbackBGRA(copy.surface)
                guard unsafe readback.isValid() else {
                    copy.onEvent(.failed)
                    continue
                }
                stage = unsafe .readback(readback, memory: copy.memory)
            } else {
                stage = .target(serial: serial)
            }
            inFlightFrameCopies[copy.id] = unsafe InFlightFrameCopy(
                id: copy.id, stage: stage, surface: copy.surface, backing: copy.backing,
                width: copy.width, height: copy.height, startedAt: startedAt,
                onEvent: copy.onEvent)
        }
        capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
        publishCaptureQueueTelemetry()
    }

    /// Fail copies whose recording was submitted at `serial` for a frame that
    /// will not show; their destinations stay alive until the GPU completes
    /// it.
    func abandonFrameCopies(_ copies: [RecordedFrameCopy], submittedAt serial: UInt64) {
        let startedAt = telemetryClock.now
        for copy in copies {
            let abandoned = unsafe InFlightFrameCopy(
                id: copy.id, stage: .target(serial: serial), surface: copy.surface,
                backing: copy.backing, width: copy.width, height: copy.height,
                startedAt: startedAt, onEvent: copy.onEvent)
            abandoned.onEvent = nil
            inFlightFrameCopies[copy.id] = abandoned
            copy.onEvent(.failed)
        }
        capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
    }

    /// Copy what `outputID` shows into `copies` in a submission of their own:
    /// the client attachment it scans out directly, waiting
    /// on its acquire when one is pending, or else the output's composited
    /// image.
    func copyShownFrame(
        _ copies: [PendingFrameCopy<GPU.FrameTarget>], outputID: UInt64,
        event: FrameCopyEvent
    ) {
        guard !copies.isEmpty else { return }
        guard let driver = frameDriver else {
            for copy in copies { copy.onEvent(.failed) }
            return
        }
        let direct = directFrames[outputID]
        let image: nucleus.skia.Image?
        if let direct {
            unsafe image = direct.source == nil ? nil : direct.image
        } else if let accumulator = driver.accumulator(for: outputID), !accumulator.needsFullRedraw
        {
            unsafe image = accumulator.snapshotImage()
        } else {
            // A rejected offer may already have overwritten the last
            // composed image. Never deliver those unaccepted pixels.
            unsafe image = nil
        }
        guard let source = unsafe image else {
            for copy in copies { copy.onEvent(.failed) }
            return
        }
        let recorded = unsafe drawFrameCopies(copies, from: source, recorder: driver.recorder)
        guard !recorded.isEmpty else { return }
        let recording = unsafe driver.recorder.snapRecording()
        let serial = allocateSubmissionSerial()
        guard unsafe recording.isValid() else {
            for copy in recorded { copy.onEvent(.failed) }
            return
        }
        let result: nucleus.skia.SubmissionResult
        if let source = direct?.source {
            result = unsafe source.submit(recording, serial)
        } else {
            result = unsafe gpu.submitOffscreen(
                recording, waitingOnClientSurfaces: [], submissionSerial: serial)
        }
        guard acceptGraphiteSubmission(result) else {
            for copy in recorded { copy.onEvent(.failed) }
            return
        }
        // A client import replaced from now on retires after this copy.
        lastSubmittedSerial = serial
        for copy in recorded { copy.onEvent(event) }
        submittedFrameCopies(recorded, serial: serial)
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
            copy.onEvent?(written ? .copied(nil) : .failed)
        }
        for copy in Array(inFlightFrameCopies.values) {
            switch copy.stage {
            case .target(let serial):
                guard serial <= completedSerial else { continue }
                inFlightFrameCopies[copy.id] = nil
                madeProgress = true
                plotFrameCopyLatency(copy)
                copy.releaseSurface()
                copy.onEvent?(.copied(nil))
            case .readback(let readback, let memory):
                guard unsafe readback.isComplete() else { continue }
                madeProgress = true
                let pixels = unsafe FrameCopyPixels(
                    readback: readback, width: copy.width, height: copy.height)
                // The readback holds the rows; the surface is no longer read.
                copy.releaseSurface()
                if let memory, copy.onEvent != nil {
                    copy.stage = .writing(pixels)
                    frameCopyWriter.write(pixels, into: memory, id: copy.id)
                } else {
                    inFlightFrameCopies[copy.id] = nil
                    plotFrameCopyLatency(copy)
                    copy.onEvent?(.copied(pixels))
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
