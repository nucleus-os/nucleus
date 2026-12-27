internal import RenderModel
import SkiaGraphiteBridge
import Tracy

extension RenderCore {
    // MARK: - Pipeline warm-up

    /// Let a running warm-up finish, then store the pipeline cache it
    /// filled, so the next run's warm-up loads rather than compiles.
    func finishPipelineWarmup() {
        guard let warmup = pipelineWarmup else { return }
        warmup.wait()
        pipelineWarmup = nil
        unsafe frameDriver?.context.syncPipelineData()
    }

    // MARK: - Teardown

    /// Drop the render resources (snapshots, frame driver accumulators and
    /// registry images, the GPU's client imports) and report each client
    /// surface whose import released. Releasing the core runs it.
    func shutdownRenderResources() {
        failFrameCopies()
        for offered in offeredFrames.values { frames.end(offered.attempt, .withdrawn) }
        for claim in frameClaims.values { frames.end(claim.attempt, .withdrawn) }
        frames.abandon()
        offeredFrames.removeAll()
        frameClaims.removeAll()
        directFrames.removeAll()
        snapshots.releaseAll()
        Trace.plot("swift.nucleus.renderer.live_snapshots", UInt64(0))
        pipelineWarmup = nil
        // What this run compiled, warm-up and frames alike, is there for the
        // next run.
        unsafe frameDriver?.context.syncPipelineData()
        frameDriver?.shutdown()
        for pending in pendingClientUploads.values { pending.upload.receipt.resolve(.refused) }
        pendingClientUploads.removeAll()
        clientUploadStats.pendingBytes = 0
        clientCommitInstants.removeAll()
        clientContents.removeAll()
        presentedCommitsAwaitingRevisionAck.removeAll()
        outputAcquisitionCount = 0
        frameDriver = nil
        for releaseID in gpu.releaseAllClientResources() {
            onSurfaceReleaseSync?(releaseID)
        }
        outputTargets.removeAll()
        outputPresentationLedger.removeAll()
    }

    /// Fail every copy that waits for a frame, for the frame a display shows
    /// or for its submission to finish: none of them will be served. Each
    /// in-flight copy lets go of its destination first.
    func failFrameCopies() {
        pendingPixelCaptureJobs.removeAll()
        pendingPixelCaptureBytes = 0
        let waiting = takeWaitingFrameCopies()
        let inFlight = Array(inFlightFrameCopies.values)
        inFlightFrameCopies.removeAll()
        for copy in waiting { copy.report.send(.failed) }
        for copy in inFlight {
            copy.releaseSurface()
            copy.report.send(.failed)
        }
        isStalled = false
    }

    /// Release resources whose last possible queue use is no newer than a completed
    /// submission. The core's owner serializes client mutation, recording, and
    /// submission, so replacement retires against `lastSubmittedSerial`: using a
    /// future serial would leak when no later frame is submitted. A KMS page flip
    /// gated by submission N proves every earlier item on the single graphics queue
    /// has completed, independent of other outputs' flip phase.
    package func releaseRetiredGpuResources(completedSubmissionSerial: UInt64 = .max) {
        let graphiteCompletedSerial = pollCompletedSubmissionSerial()
        let safeSubmissionSerial = min(completedSubmissionSerial, graphiteCompletedSerial)
        for releaseID in gpu.releaseResources(completedThrough: safeSubmissionSerial) {
            onSurfaceReleaseSync?(releaseID)
        }
    }

    /// Poll Graphite's completion callbacks without blocking. Platform backends
    /// use the same serial authority to retire objects from submissions that never
    /// reached their normal presentation-completion path.
    package func pollCompletedSubmissionSerial() -> UInt64 {
        let completed = max(
            frameDriver?.pollCompletedSubmissionSerial() ?? .max, serialCompletedAtReplacement)
        unfinishedSubmissions.finished(through: completed)
        recordFinished(through: completed)
        return completed
    }

    /// Record what the device measured of the frames it finished. A
    /// measurement is read once, and this is its only reader.
    private func recordFinished(through serial: UInt64) {
        frames.finish(through: serial) { [frameDriver] serial in
            // The elapsed time is read last, which forgets the submission.
            let passes = frameDriver?.completedSubmissionPassTimes(serial) ?? []
            return (frameDriver?.takeCompletedSubmissionGpuElapsedNs(serial), passes)
        }
    }

    /// Drain submitted GPU work before platform-owned synchronization and scanout
    /// objects are destroyed during shutdown or exceptional presentation recovery.
    package func waitForGpuIdle() {
        gpu.waitForIdle()
        unfinishedSubmissions.removeAll()
        // A lost device stops waiting for work it never finished.
        if gpu.isDeviceLost { frames.abandon() } else { recordFinished(through: .max) }
    }
}
