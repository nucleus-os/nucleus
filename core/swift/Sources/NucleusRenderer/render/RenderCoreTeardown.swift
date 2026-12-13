internal import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import Tracy

@MainActor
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
        pendingPixelCaptureJobs.removeAll()
        pendingPixelCaptureBytes = 0
        let waiting = pendingFrameCopies.values.flatMap { $0 }
        pendingFrameCopies.removeAll()
        let inFlight = Array(inFlightFrameCopies.values)
        inFlightFrameCopies.removeAll()
        scannedOutSurfaces.removeAll()
        for copy in waiting { copy.onEvent(.failed) }
        for copy in inFlight {
            copy.releaseSurface()
            copy.onEvent?(.failed)
        }
        captureWorkStalled = false
        snapshots.releaseAll { _ in }
        Trace.plot("swift.nucleus.renderer.live_snapshots", UInt64(0))
        pipelineWarmup = nil
        // What this run compiled, warm-up and frames alike, is there for the
        // next run.
        unsafe frameDriver?.context.syncPipelineData()
        frameDriver?.shutdown()
        pendingShmUploads.removeAll()
        stagedShmUploads.removeAll()
        for pending in pendingClientUploads.values { pending.upload.receipt.resolve(.refused) }
        pendingClientUploads.removeAll()
        unsafe clientUploadTextures.removeAll()
        unsafe retiredClientUploadTextures.removeAll()
        clientUploadStats.pendingBytes = 0
        clientCommitInstants.removeAll()
        presentedCommitsAwaitingRevisionAck.removeAll()
        pendingFrameTelemetry.removeAll()
        lastFrameSampledSurfaceIDs.removeAll()
        lastFrameAcquiredSurfaceIDs.removeAll()
        outputAcquisitionCount = 0
        frameDriver = nil
        for releaseID in gpu.releaseAllClientResources() {
            onSurfaceReleaseSync?(releaseID)
        }
        outputTargets.removeAll()
        outputPresentationLedger.removeAll()
    }

    /// Release resources whose last possible queue use is no newer than a completed
    /// submission. Client mutation, recording, and submission are MainActor
    /// serialized, so replacement retires against `lastSubmittedSerial`: using a
    /// future serial would leak when no later frame is submitted. A KMS page flip
    /// gated by submission N proves every earlier item on the single graphics queue
    /// has completed, independent of other outputs' flip phase.
    package func releaseRetiredGpuResources(completedSubmissionSerial: UInt64 = .max) {
        let graphiteCompletedSerial = pollCompletedSubmissionSerial()
        let safeSubmissionSerial = min(completedSubmissionSerial, graphiteCompletedSerial)
        for releaseID in gpu.releaseResources(completedThrough: safeSubmissionSerial) {
            onSurfaceReleaseSync?(releaseID)
        }
        unsafe retiredClientUploadTextures.removeAll {
            unsafe ClientResourceRetirement(
                submissionSerial: $0.serial
            ).isComplete(completedSubmissionSerial: safeSubmissionSerial)
        }
    }

    /// Poll Graphite's completion callbacks without blocking. Platform backends
    /// use the same serial authority to retire objects from submissions that never
    /// reached their normal presentation-completion path.
    package func pollCompletedSubmissionSerial() -> UInt64 {
        frameDriver?.pollCompletedSubmissionSerial() ?? .max
    }

    /// Consume the Graphite timestamp-query duration for one completed
    /// composite submission. The pageflip path calls this before releasing the
    /// synchronization objects retained by DRM.
    package func takeCompletedSubmissionGpuElapsedNs(_ submissionSerial: UInt64) -> UInt64? {
        frameDriver?.takeCompletedSubmissionGpuElapsedNs(submissionSerial)
    }

    /// Drain submitted GPU work before platform-owned synchronization and scanout
    /// objects are destroyed during shutdown or exceptional presentation recovery.
    package func waitForGpuIdle() {
        gpu.waitForIdle()
    }
}
