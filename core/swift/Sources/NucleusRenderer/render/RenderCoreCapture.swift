internal import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import Tracy

@MainActor
extension RenderCore {
    // MARK: - Screencopy / screenshot readback

    /// Start a nonblocking read of an output's composited accumulator. Completion
    /// is delivered from `pollCaptureWork`, never from the initiating call.
    @discardableResult
    package func beginCaptureOutputBGRA(
        outputID: UInt64,
        sourceX: Int32 = 0,
        sourceY: Int32 = 0,
        sourceWidth: Int32 = 0,
        sourceHeight: Int32 = 0,
        completion: @escaping @MainActor (RenderCorePixelCapture?) -> Void
    ) -> UInt64? {
        guard !captureWorkStalled else { return nil }
        guard let driver = frameDriver,
            let accumulator = driver.accumulator(for: outputID)
        else { return nil }
        let surface = unsafe accumulator.surface
        let surfaceWidth = unsafe surface.width()
        let surfaceHeight = unsafe surface.height()
        let usesRegion = sourceWidth > 0 || sourceHeight > 0
        let x = usesRegion ? sourceX : 0
        let y = usesRegion ? sourceY : 0
        let width = usesRegion ? sourceWidth : surfaceWidth
        let height = usesRegion ? sourceHeight : surfaceHeight
        guard x >= 0, y >= 0, width > 0, height > 0,
            x <= surfaceWidth - width,
            y <= surfaceHeight - height,
            let byteCount = Self.captureByteCount(
                width: Int(width), height: Int(height))
        else {
            rejectCapture()
            return nil
        }
        let key = PixelCaptureKey(
            outputID: outputID,
            submissionSerial: lastSubmittedSerial,
            x: x, y: y, width: width, height: height)
        let requestID = allocateCaptureRequestID()
        if let jobID = pixelCaptureJobByKey[key],
            let job = pendingPixelCaptureJobs[jobID]
        {
            job.subscribers.append(
                PixelCaptureSubscriber(
                    requestID: requestID,
                    completion: completion))
            pixelCaptureJobByRequest[requestID] = jobID
            coalescedPixelCaptureCount &+= 1
            capturePollDelayNanoseconds =
                RenderCaptureLimits.pollMinimumNanoseconds
            publishCaptureQueueTelemetry()
            return requestID
        }
        guard
            pendingPixelCaptureJobs.count
                < RenderCaptureLimits.maximumPendingPixelJobs,
            pendingPixelCaptureBytes
                <= RenderCaptureLimits.maximumPendingPixelBytes - byteCount
        else {
            rejectCapture()
            return nil
        }
        let startedAt = telemetryClock.now
        let readback =
            unsafe usesRegion
            ? context.beginSurfaceReadbackBGRARegion(
                surface, x, y, width, height)
            : context.beginSurfaceReadbackBGRA(surface)
        guard unsafe readback.isValid() else { return nil }
        pendingPixelCaptureJobs[requestID] = unsafe PendingPixelCaptureJob(
            key: key,
            readback: readback,
            retainedSurface: surface,
            originX: Int(x),
            originY: Int(y),
            width: Int(width),
            height: Int(height),
            byteCount: byteCount,
            startedAt: startedAt,
            subscriber: PixelCaptureSubscriber(
                requestID: requestID,
                completion: completion))
        pixelCaptureJobByKey[key] = requestID
        pixelCaptureJobByRequest[requestID] = requestID
        pendingPixelCaptureBytes += byteCount
        capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
        publishCaptureQueueTelemetry()
        return requestID
    }

    /// Start a nonblocking read of a registered client texture. The temporary
    /// offscreen surface stays alive through callback completion.
    @discardableResult
    package func beginReadSurfaceTextureBGRA(
        iosurfaceID: UInt64,
        completion: @escaping @MainActor (RenderCorePixelCapture?) -> Void
    ) -> UInt64? {
        guard !captureWorkStalled,
            pendingPixelCaptureJobs.count
                < RenderCaptureLimits.maximumPendingPixelJobs
        else {
            rejectCapture()
            return nil
        }
        guard let driver = frameDriver,
            let image = unsafe driver.registry.resolve(.clientSurface(iosurfaceID)),
            unsafe image.isValid()
        else { return nil }
        let width = unsafe image.width()
        let height = unsafe image.height()
        guard width > 0, height > 0,
            let byteCount = Self.captureByteCount(
                width: Int(width), height: Int(height)),
            pendingPixelCaptureBytes
                <= RenderCaptureLimits.maximumPendingPixelBytes - byteCount
        else {
            rejectCapture()
            return nil
        }
        let startedAt = telemetryClock.now
        // The capture reads back 8-bit pixels, so its copy holds sRGB.
        let surface = unsafe driver.recorder.makeOffscreenSurface(width, height, .standard)
        guard unsafe surface.isValid() else { return nil }
        var source = nucleus.skia.RectF()
        source.width = Float(width)
        source.height = Float(height)
        var paint = nucleus.skia.Paint()
        paint.blend = nucleus.skia.BlendMode.src
        unsafe surface.getCanvas().drawImageRect(image, source, source, paint)
        let recording = unsafe driver.recorder.snapRecording()
        guard unsafe recording.isValid() else { return nil }
        let serial = allocateSubmissionSerial()
        guard
            unsafe acceptGraphiteSubmission(
                context.submitAsync(recording, serial))
        else { return nil }
        lastSubmittedSerial = serial
        let readback = unsafe context.beginSurfaceReadbackBGRA(surface)
        guard unsafe readback.isValid() else { return nil }
        let requestID = allocateCaptureRequestID()
        pendingPixelCaptureJobs[requestID] = unsafe PendingPixelCaptureJob(
            key: nil,
            readback: readback,
            retainedSurface: surface,
            originX: 0,
            originY: 0,
            width: Int(width),
            height: Int(height),
            byteCount: byteCount,
            startedAt: startedAt,
            subscriber: PixelCaptureSubscriber(
                requestID: requestID,
                completion: completion))
        pixelCaptureJobByRequest[requestID] = requestID
        pendingPixelCaptureBytes += byteCount
        capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
        publishCaptureQueueTelemetry()
        return requestID
    }

    /// Whether a blit of `outputID`'s accumulator into an external target of
    /// `width`×`height` would be admitted now. A GPU backend checks this before
    /// importing the target so a refused capture costs no import.
    package func admitsTargetCapture(outputID: UInt64, width: UInt32, height: UInt32) -> Bool {
        guard !captureWorkStalled,
            pendingTargetCaptures.count
                < RenderCaptureLimits.maximumPendingTargetJobs,
            let checkedWidth = Int32(exactly: width),
            let checkedHeight = Int32(exactly: height),
            checkedWidth > 0, checkedHeight > 0
        else {
            rejectCapture()
            return false
        }
        return frameDriver?.accumulator(for: outputID) != nil
    }

    /// Queue a blit of `outputID`'s composited accumulator into `target`, an
    /// external image the GPU imported, without waiting on the CPU. `backing`
    /// owns the import; it and the Graphite surface over it stay alive until the
    /// GPU completion serial advances past this capture, and the surface is
    /// released first.
    @discardableResult
    package func beginCaptureOutput(
        outputID: UInt64,
        into target: GPU.FrameTarget,
        retaining backing: AnyObject,
        sourceX: Int32 = 0, sourceY: Int32 = 0,
        sourceWidth: Int32 = 0, sourceHeight: Int32 = 0,
        overlay: CaptureOverlay? = nil,
        completion: @escaping @MainActor (Bool) -> Void
    ) -> UInt64? {
        guard let driver = frameDriver,
            let accumulator = driver.accumulator(for: outputID)
        else { return nil }
        let startedAt = telemetryClock.now
        guard
            let surface = unsafe gpu.makeSurface(for: target, recorder: driver.recorder),
            let submitted = unsafe submitAccumulatorBlit(
                accumulator, onto: surface, recorder: driver.recorder,
                sourceX: sourceX, sourceY: sourceY,
                sourceWidth: sourceWidth, sourceHeight: sourceHeight, overlay: overlay)
        else { return nil }
        let requestID = allocateCaptureRequestID()
        pendingTargetCaptures[requestID] = unsafe PendingTargetCapture(
            submissionSerial: submitted,
            surface: surface,
            backing: backing,
            startedAt: startedAt,
            completion: completion)
        capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
        publishCaptureQueueTelemetry()
        return requestID
    }

    func submitAccumulatorBlit(
        _ accumulator: OutputAccumulator, onto surface: nucleus.skia.Surface,
        recorder: nucleus.skia.Recorder,
        sourceX: Int32, sourceY: Int32, sourceWidth: Int32, sourceHeight: Int32,
        overlay: CaptureOverlay?
    ) -> UInt64? {
        var source: nucleus.skia.RectF?
        if sourceWidth > 0, sourceHeight > 0 {
            var rect = nucleus.skia.RectF()
            rect.x = Float(sourceX)
            rect.y = Float(sourceY)
            rect.width = Float(sourceWidth)
            rect.height = Float(sourceHeight)
            source = rect
        }
        guard unsafe surface.isValid(), unsafe accumulator.present(onto: surface, source: source)
        else { return nil }
        if let overlay,
            overlay.width > 0, overlay.height > 0,
            overlay.rgbaPixels.count >= Int(overlay.width) * Int(overlay.height) * 4
        {
            let decoded = nucleus.skia.makeRasterImageRGBA(
                overlay.width, overlay.height, overlay.rgbaPixels.span)
            let image = unsafe recorder.makeTextureImage(decoded)
            if unsafe image.isValid() {
                var src = nucleus.skia.RectF()
                src.width = Float(overlay.width)
                src.height = Float(overlay.height)
                var dst = src
                dst.x = Float(overlay.x - sourceX)
                dst.y = Float(overlay.y - sourceY)
                var paint = nucleus.skia.Paint()
                paint.blend = nucleus.skia.BlendMode.srcOver
                unsafe surface.getCanvas().drawImageRect(image, src, dst, paint)
            }
        }
        let recording = unsafe recorder.snapRecording()
        guard unsafe recording.isValid() else { return nil }
        let serial = allocateSubmissionSerial()
        guard
            unsafe acceptGraphiteSubmission(
                context.submitAsync(recording, serial))
        else { return nil }
        lastSubmittedSerial = serial
        return serial
    }

    package var hasPendingCaptureWork: Bool {
        !pendingPixelCaptureJobs.isEmpty
            || !pendingTargetCaptures.isEmpty
    }

    /// The host folds this relative delay into its single reactor timer. Fast
    /// polling is used only immediately after submission or progress; an idle GPU
    /// completion queue backs off to the presentation-scale ceiling.
    package var capturePollDelay: UInt64? {
        hasPendingCaptureWork ? capturePollDelayNanoseconds : nil
    }

    package func pollCaptureWork() {
        guard hasPendingCaptureWork else { return }
        let completedSerial = unsafe context.pollCompletedSubmissionSerial()
        var madeProgress = false

        let completedPixelIDs = pendingPixelCaptureJobs.compactMap {
            unsafe $0.value.readback.isComplete() ? $0.key : nil
        }
        for jobID in completedPixelIDs {
            guard
                let pending = pendingPixelCaptureJobs.removeValue(
                    forKey: jobID)
            else { continue }
            madeProgress = true
            pendingPixelCaptureBytes -= pending.byteCount
            if let key = pending.key,
                pixelCaptureJobByKey[key] == jobID
            {
                pixelCaptureJobByKey[key] = nil
            }
            let completions = pending.subscribers.compactMap { subscriber in
                pixelCaptureJobByRequest[subscriber.requestID] = nil
                return subscriber.completion
            }
            Trace.plot(
                "swift.nucleus.renderer.capture.pixel_gpu_ready_ms",
                Double(
                    elapsedNanoseconds(
                        pending.startedAt, telemetryClock.now)) / 1_000_000.0)
            var pixels = [UInt8](
                repeating: 0,
                count: pending.byteCount)
            let copyStartedAt = telemetryClock.now
            var pixelSpan = pixels.mutableSpan
            let status = unsafe pending.readback.copyPixels(
                &pixelSpan,
                Int32(pending.width * 4))
            Trace.plot(
                "swift.nucleus.renderer.capture.pixel_copy_ms",
                Double(
                    elapsedNanoseconds(
                        copyStartedAt, telemetryClock.now)) / 1_000_000.0)
            unsafe pending.retainedSurface = nil
            let capture: RenderCorePixelCapture? =
                status == nucleus.skia.Status.ok
                ? RenderCorePixelCapture(
                    pixels: pixels,
                    width: pending.width,
                    height: pending.height,
                    originX: pending.originX,
                    originY: pending.originY)
                : nil
            if completions.isEmpty {
                Trace.plot(
                    "swift.nucleus.renderer.capture.cancelled_pixel_retire_ms",
                    Double(
                        elapsedNanoseconds(
                            pending.startedAt, telemetryClock.now)) / 1_000_000.0)
            }
            for completion in completions {
                completion(capture)
            }
        }

        let completedTargetIDs = pendingTargetCaptures.compactMap {
            $0.value.submissionSerial <= completedSerial ? $0.key : nil
        }
        for requestID in completedTargetIDs {
            guard
                let pending = pendingTargetCaptures.removeValue(
                    forKey: requestID)
            else { continue }
            madeProgress = true
            Trace.plot(
                "swift.nucleus.renderer.capture.dmabuf_gpu_ready_ms",
                Double(
                    elapsedNanoseconds(
                        pending.startedAt, telemetryClock.now)) / 1_000_000.0)
            pending.releaseBacking()
            if pending.completion == nil {
                Trace.plot(
                    "swift.nucleus.renderer.capture.cancelled_dmabuf_retire_ms",
                    Double(
                        elapsedNanoseconds(
                            pending.startedAt, telemetryClock.now)) / 1_000_000.0)
            }
            pending.completion?(true)
            pending.completion = nil
        }

        detectCaptureStall()
        if madeProgress {
            capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
        } else {
            let doubled =
                capturePollDelayNanoseconds
                .multipliedReportingOverflow(by: 2)
            capturePollDelayNanoseconds = min(
                doubled.overflow ? UInt64.max : doubled.partialValue,
                RenderCaptureLimits.pollMaximumNanoseconds)
        }
        publishCaptureQueueTelemetry()
    }

    package func cancelCapture(_ requestID: UInt64) {
        if let jobID = pixelCaptureJobByRequest.removeValue(
            forKey: requestID),
            let pending = pendingPixelCaptureJobs[jobID],
            let index = pending.subscribers.firstIndex(where: {
                $0.requestID == requestID
            })
        {
            pending.subscribers[index].completion = nil
            publishCaptureQueueTelemetry()
            return
        }
        if let pending = pendingTargetCaptures[requestID] {
            pending.completion = nil
            publishCaptureQueueTelemetry()
        }
    }

    static func captureByteCount(
        width: Int, height: Int
    ) -> Int? {
        guard width > 0, height > 0,
            width <= Int(Int32.max) / 4
        else { return nil }
        let pixels = width.multipliedReportingOverflow(by: height)
        guard !pixels.overflow else { return nil }
        let bytes = pixels.partialValue.multipliedReportingOverflow(by: 4)
        guard !bytes.overflow, bytes.partialValue > 0 else { return nil }
        return bytes.partialValue
    }

    func rejectCapture() {
        rejectedCaptureCount &+= 1
        Trace.plot(
            "swift.nucleus.renderer.capture.rejected",
            rejectedCaptureCount)
    }

    func detectCaptureStall() {
        guard !captureWorkStalled else { return }
        let now = telemetryClock.now
        let oldestPixel =
            pendingPixelCaptureJobs.values.map {
                elapsedNanoseconds($0.startedAt, now)
            }.max() ?? 0
        let oldestTarget =
            pendingTargetCaptures.values.map {
                elapsedNanoseconds($0.startedAt, now)
            }.max() ?? 0
        guard
            max(oldestPixel, oldestTarget)
                >= RenderCaptureLimits.stallNanoseconds
        else { return }

        captureWorkStalled = true
        var pixelFailures: [@MainActor (RenderCorePixelCapture?) -> Void] = []
        for pending in pendingPixelCaptureJobs.values {
            for index in pending.subscribers.indices {
                pixelCaptureJobByRequest[
                    pending.subscribers[index].requestID] = nil
                if let completion = pending.subscribers[index].completion {
                    pixelFailures.append(completion)
                    pending.subscribers[index].completion = nil
                }
            }
        }
        var targetFailures: [@MainActor (Bool) -> Void] = []
        for pending in pendingTargetCaptures.values {
            if let completion = pending.completion {
                targetFailures.append(completion)
                pending.completion = nil
            }
        }
        Trace.plot("swift.nucleus.renderer.capture.stalled", UInt64(1))
        for completion in pixelFailures { completion(nil) }
        for completion in targetFailures { completion(false) }
    }

    func publishCaptureQueueTelemetry() {
        Trace.plot(
            "swift.nucleus.renderer.capture.pending_pixel_jobs",
            UInt64(pendingPixelCaptureJobs.count))
        Trace.plot(
            "swift.nucleus.renderer.capture.pending_pixel_bytes",
            UInt64(pendingPixelCaptureBytes))
        Trace.plot(
            "swift.nucleus.renderer.capture.coalesced_pixel_requests",
            coalescedPixelCaptureCount)
        Trace.plot(
            "swift.nucleus.renderer.capture.pending_dmabufs",
            UInt64(pendingTargetCaptures.count))
        Trace.plot(
            "swift.nucleus.renderer.capture.cancelled_pixel_jobs",
            UInt64(
                pendingPixelCaptureJobs.values.filter {
                    $0.subscribers.allSatisfy { $0.completion == nil }
                }.count))
        Trace.plot(
            "swift.nucleus.renderer.capture.cancelled_dmabufs",
            UInt64(
                pendingTargetCaptures.values.filter {
                    $0.completion == nil
                }.count))
    }

    func allocateCaptureRequestID() -> UInt64 {
        let requestID = nextCaptureRequestID
        nextCaptureRequestID &+= 1
        precondition(nextCaptureRequestID != 0, "capture request space exhausted")
        return requestID
    }

    func allocateSubmissionSerial() -> UInt64 {
        frameSerial &+= 1
        precondition(frameSerial != 0, "submission serial space exhausted")
        return frameSerial
    }

}
