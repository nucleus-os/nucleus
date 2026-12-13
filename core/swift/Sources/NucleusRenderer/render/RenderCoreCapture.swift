internal import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import Tracy

@MainActor
extension RenderCore {
    // MARK: - Client texture readback

    /// Start a nonblocking read of a registered client texture. The temporary
    /// offscreen surface stays alive through callback completion.
    @discardableResult
    package func beginReadSurfaceTextureBGRA(
        clientSurfaceID: UInt64,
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
            let image = unsafe driver.registry.resolve(.clientSurface(clientSurfaceID)),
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
                gpu.submitOffscreen(
                    recording, waitingOnClientSurfaces: [clientSurfaceID],
                    submissionSerial: serial))
        else { return nil }
        lastSubmittedSerial = serial
        let readback = unsafe context.beginSurfaceReadbackBGRA(surface)
        guard unsafe readback.isValid() else { return nil }
        let requestID = allocateCaptureRequestID()
        pendingPixelCaptureJobs[requestID] = unsafe PendingPixelCaptureJob(
            readback: readback,
            retainedSurface: surface,
            width: Int(width),
            height: Int(height),
            byteCount: byteCount,
            startedAt: startedAt,
            completion: completion)
        pendingPixelCaptureBytes += byteCount
        capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
        publishCaptureQueueTelemetry()
        return requestID
    }

    package var hasPendingCaptureWork: Bool {
        !pendingPixelCaptureJobs.isEmpty || !inFlightFrameCopies.isEmpty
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

        if pollFrameCopies(completedSerial: completedSerial) { madeProgress = true }
        let completedPixelIDs = pendingPixelCaptureJobs.compactMap {
            unsafe $0.value.readback.isComplete() ? $0.key : nil
        }
        for jobID in completedPixelIDs {
            guard let pending = pendingPixelCaptureJobs.removeValue(forKey: jobID) else {
                continue
            }
            madeProgress = true
            pendingPixelCaptureBytes -= pending.byteCount
            var pixels = [UInt8](repeating: 0, count: pending.byteCount)
            var pixelSpan = pixels.mutableSpan
            let status = unsafe pending.readback.copyPixels(&pixelSpan, Int32(pending.width * 4))
            unsafe pending.retainedSurface = nil
            let capture: RenderCorePixelCapture? =
                status == nucleus.skia.Status.ok
                ? RenderCorePixelCapture(
                    pixels: pixels, width: pending.width, height: pending.height)
                : nil
            pending.completion?(capture)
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
        pendingPixelCaptureJobs[requestID]?.completion = nil
        publishCaptureQueueTelemetry()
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
            pendingPixelCaptureJobs.values.map { elapsedNanoseconds($0.startedAt, now) }.max()
            ?? 0
        let oldestCopy =
            inFlightFrameCopies.values.map { elapsedNanoseconds($0.startedAt, now) }.max() ?? 0
        guard max(oldestPixel, oldestCopy) >= RenderCaptureLimits.stallNanoseconds else {
            return
        }
        captureWorkStalled = true
        let pixelFailures = pendingPixelCaptureJobs.values.compactMap(\.completion)
        for pending in pendingPixelCaptureJobs.values { pending.completion = nil }
        let copyFailures = inFlightFrameCopies.values.compactMap(\.onEvent)
        for copy in inFlightFrameCopies.values { copy.onEvent = nil }
        let waiting = pendingFrameCopies.values.flatMap { $0 }
        pendingFrameCopies.removeAll()
        Trace.plot("swift.nucleus.renderer.capture.stalled", UInt64(1))
        for completion in pixelFailures { completion(nil) }
        for onEvent in copyFailures { onEvent(.failed) }
        for copy in waiting { copy.onEvent(.failed) }
    }

    func publishCaptureQueueTelemetry() {
        Trace.plot(
            "swift.nucleus.renderer.capture.pending_pixel_jobs",
            UInt64(pendingPixelCaptureJobs.count))
        Trace.plot(
            "swift.nucleus.renderer.capture.pending_pixel_bytes",
            UInt64(pendingPixelCaptureBytes))
        Trace.plot(
            "swift.nucleus.renderer.capture.waiting_frame_copies",
            UInt64(pendingFrameCopyCount))
        Trace.plot(
            "swift.nucleus.renderer.capture.in_flight_frame_copies",
            UInt64(inFlightFrameCopies.count))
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
