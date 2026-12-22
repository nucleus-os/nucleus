import NucleusDiagnostics
internal import RenderModel
import SkiaGraphiteBridge
import Tracy

extension RenderCore {
    // MARK: - Client texture readback

    /// Start a nonblocking read of a registered client texture. The temporary
    /// offscreen surface stays alive through callback completion. Returns
    /// whether the read started; `completion` is never called from this call,
    /// nor for a read that did not start. See `requestFrameCopy` for `id`.
    package func beginReadSurfaceTextureBGRA(
        _ id: UInt64, clientSurfaceID: UInt64,
        completion: @escaping (RenderCorePixelCapture?) -> Void
    ) -> Bool {
        guard !isStalled,
            pendingPixelCaptureJobs.count
                < RenderCaptureLimits.maximumPendingPixelJobs
        else {
            rejectCapture()
            return false
        }
        // No frame need have drawn the surface, as none draws a cursor's.
        clientContentSource?.provideClientContent([clientSurfaceID], forOutput: nil)
        submitPendingClientUploads(for: [clientSurfaceID])
        guard let driver = frameDriver,
            let image = unsafe driver.registry.resolve(.clientSurface(clientSurfaceID)),
            unsafe image.isValid()
        else { return false }
        let width = unsafe image.width()
        let height = unsafe image.height()
        guard width > 0, height > 0,
            let byteCount = Self.captureByteCount(
                width: Int(width), height: Int(height)),
            pendingPixelCaptureBytes
                <= RenderCaptureLimits.maximumPendingPixelBytes - byteCount
        else {
            rejectCapture()
            return false
        }
        let startedAt = telemetryClock.now
        // The capture reads back 8-bit pixels, so its copy holds sRGB.
        let surface = unsafe driver.recorder.makeOffscreenSurface(width, height, .standard)
        guard unsafe surface.isValid() else { return false }
        var source = nucleus.skia.RectF()
        source.width = Float(width)
        source.height = Float(height)
        var paint = nucleus.skia.Paint()
        paint.blend = nucleus.skia.BlendMode.src
        unsafe surface.getCanvas().drawImageRect(image, source, source, paint)
        var serial: UInt64 = 0
        let submission = unsafe driver.submitRecording { recording in
            serial = allocateSubmissionSerial()
            return unsafe gpu.submitOffscreen(
                recording, waitingOnClientSurfaces: [clientSurfaceID],
                submissionSerial: serial)
        }
        guard let submission, acceptGraphiteSubmission(submission) else { return false }
        lastSubmittedSerial = serial
        let readback = unsafe context.beginSurfaceReadbackBGRA(surface)
        guard unsafe readback.isValid() else { return false }
        pendingPixelCaptureJobs[id] = unsafe PendingPixelCaptureJob(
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
        return true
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

        detectStall()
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

    /// How long until the oldest submission the device has not finished
    /// stalls it, if it stays unfinished; nil while none is, or once the core
    /// stalled.
    package var stallCheckDelay: UInt64? {
        guard !isStalled, let oldest = unfinishedSubmissions.oldestSubmitted else { return nil }
        let age = elapsedNanoseconds(oldest, telemetryClock.now)
        return renderStallNanoseconds - min(age, renderStallNanoseconds)
    }

    /// Stall once a submission, a read or a copy has gone unfinished for
    /// `renderStallNanoseconds`: every read and copy fails, and none is taken
    /// again. Nothing the work uses is released. See `isStalled`.
    package func detectStall() {
        guard !isStalled else { return }
        _ = pollCompletedSubmissionSerial()
        let now = telemetryClock.now
        let oldestSubmission =
            unfinishedSubmissions.oldestSubmitted.map { elapsedNanoseconds($0, now) } ?? 0
        let oldestPixel =
            pendingPixelCaptureJobs.values.map { elapsedNanoseconds($0.startedAt, now) }.max()
            ?? 0
        let oldestCopy =
            inFlightFrameCopies.values.filter { !$0.awaitsDisplay }
            .map { elapsedNanoseconds($0.startedAt, now) }.max() ?? 0
        guard max(oldestSubmission, oldestPixel, oldestCopy) >= renderStallNanoseconds else {
            return
        }
        isStalled = true
        NucleusLogger(subsystem: "renderer").error(
            "the device finished no work for \(renderStallNanoseconds / 1_000_000_000) s "
                + "and reported no loss: submission \(oldestSubmission / 1_000_000) ms, "
                + "read \(oldestPixel / 1_000_000) ms, copy \(oldestCopy / 1_000_000) ms old")
        let pixelFailures = pendingPixelCaptureJobs.values.compactMap(\.completion)
        for pending in pendingPixelCaptureJobs.values { pending.completion = nil }
        let copyFailures = inFlightFrameCopies.values.compactMap(\.completion)
        for copy in inFlightFrameCopies.values { copy.completion = nil }
        let waiting = takeWaitingFrameCopies()
        Trace.plot("swift.nucleus.renderer.capture.stalled", UInt64(1))
        for completion in pixelFailures { completion(nil) }
        for completion in copyFailures { completion(.failed) }
        for copy in waiting { copy.completion(.failed) }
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

    func allocateSubmissionSerial() -> UInt64 {
        frameSerial &+= 1
        precondition(frameSerial != 0, "submission serial space exhausted")
        return frameSerial
    }
}
