internal import FrameExecution
internal import FramePlanning
import NucleusDiagnostics
internal import RenderModel
import SkiaGraphiteBridge
import Tracy

extension RenderCore {
    // MARK: - Client texture readback

    /// Start a nonblocking read of a registered client texture. What it is
    /// drawn into stays alive through callback completion. Returns
    /// whether the read started; `completion` is never called from this call,
    /// nor for a read that did not start. See `requestFrameCopy` for `id`.
    package func beginReadSurfaceTextureBGRA(
        _ id: UInt64, clientSurfaceID: UInt64,
        completion: @escaping (RenderCorePixelCapture?) -> Void
    ) -> Bool {
        guard !isStalled,
            pendingPixelCaptureJobs.count
                < RenderCaptureLimits.maximumPendingPixelJobs, hasQueueRoom
        else {
            rejectCapture()
            return false
        }
        // No frame need have drawn the surface, as none draws a cursor's.
        clientContentSource?.provideClientContent([clientSurfaceID], forOutput: nil)
        guard submitPendingClientUploads(for: [clientSurfaceID]), let driver = frameDriver,
            let image = unsafe driver.clients.image(of: clientSurfaceID),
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
        let read: (rows: PendingRows, surface: CaptureSurface?)?
        if let composer {
            read = composed(
                clientSurfaceID, width: width, height: height, as: id, by: composer
            ).map { ($0, nil) }
        } else {
            guard let capture = driver.captureSurface(width: width, height: height) else {
                rejectCapture()
                return false
            }
            read = unsafe draw(image, of: clientSurfaceID, into: capture, with: driver)
                .map { ($0, capture) }
        }
        guard let read else { return false }
        pendingPixelCaptureJobs[id] = PendingPixelCaptureJob(
            read.rows,
            retainedSurface: read.surface,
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

    /// Have `composer` draw what `client` shows and write its rows. Nil when
    /// nothing was submitted.
    private func composed(
        _ client: UInt64, width: Int32, height: Int32, as id: UInt64,
        by composer: any FrameComposer<GPU.FrameTarget>
    ) -> PendingRows? {
        let copy = FrameGraph.Copy(
            id: id, source: RegionRect(x: 0, y: 0, width: width, height: height), width: width,
            height: height, readsBack: true)
        let submitted = compose(
            [ComposerCopy(copy, into: .rows, cursor: nil)], of: .client(client), with: composer)
        guard let submitted, let rows = submitted.drawn.rows[id] else { return nil }
        return .composed(rows, serial: submitted.serial)
    }

    /// Have Graphite draw `image`, which `client` shows, into `capture` and read
    /// that back. Nil when nothing will come of it.
    private func draw(
        _ image: nucleus.skia.Image, of client: UInt64, into capture: CaptureSurface,
        with driver: FrameDriver
    ) -> PendingRows? {
        let surface = unsafe capture.surface
        var source = nucleus.skia.RectF()
        source.width = unsafe Float(image.width())
        source.height = unsafe Float(image.height())
        var paint = nucleus.skia.Paint()
        paint.blend = nucleus.skia.BlendMode.src
        unsafe surface.getCanvas().drawImageRect(image, source, source, paint)
        let submitted = unsafe submitRecording(of: driver) { recording, serial in
            unsafe gpu.submitOffscreen(
                recording, waitingOnClientSurfaces: [client], submissionSerial: serial)
        }
        guard submitted != nil else { return nil }
        let readback = unsafe context.beginSurfaceReadbackBGRA(surface)
        guard unsafe readback.isValid() else { return nil }
        return unsafe .graphite(GraphiteRows(readback))
    }

    package var hasPendingCaptureWork: Bool {
        !pendingPixelCaptureJobs.isEmpty || !inFlightFrameCopies.isEmpty
    }

    /// How long until `pollWork` next has something to do; nil while nothing
    /// waits. The host folds this relative delay into its single reactor timer.
    /// Copies and reads are polled fast only immediately after submission or
    /// progress; an idle GPU completion queue backs off to the
    /// presentation-scale ceiling.
    package var workPollDelay: UInt64? {
        let captures = hasPendingCaptureWork ? capturePollDelayNanoseconds : nil
        return [captures, roomPollDelay].compactMap(\.self).min()
    }

    /// Complete the copies and reads the device finished, and wake the host
    /// when what found no room is worth another try.
    package func pollWork() {
        pollRoom()
        guard hasPendingCaptureWork else { return }
        // Counts what a replaced context finished, which the present one
        // knows nothing of.
        let completedSerial = pollCompletedSubmissionSerial()
        var madeProgress = false

        if pollFrameCopies(completedSerial: completedSerial) { madeProgress = true }
        let completedPixelIDs = pendingPixelCaptureJobs.compactMap {
            $0.value.rows.isComplete(completedSerial: completedSerial) ? $0.key : nil
        }
        for jobID in completedPixelIDs {
            guard let pending = pendingPixelCaptureJobs.removeValue(forKey: jobID) else {
                continue
            }
            madeProgress = true
            pendingPixelCaptureBytes -= pending.byteCount
            let pixels = FrameCopyPixels(
                pending.rows.rows, width: pending.width, height: pending.height
            ).bytes()
            pending.completion?(
                pixels.map {
                    RenderCorePixelCapture(
                        pixels: $0, width: pending.width, height: pending.height)
                })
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
        guard !isStalled, let oldest = submissions.oldestUnfinished else { return nil }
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
            submissions.oldestUnfinished.map { elapsedNanoseconds($0, now) } ?? 0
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
        let copies =
            drawnFrameCopies.map(\.report) + takeWaitingFrameCopies().map(\.report)
        Trace.plot("swift.nucleus.renderer.capture.stalled", UInt64(1))
        for completion in pixelFailures { completion(nil) }
        for copy in copies { copy.send(.failed) }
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
}
