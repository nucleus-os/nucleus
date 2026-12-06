internal import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import Tracy

@MainActor
extension RenderCore {
    // MARK: - Teardown

    /// Drop the render resources (snapshots, frame driver accumulators + registry
    /// images, the GPU's client imports) — step one of GPU-lifetime teardown,
    /// run BEFORE the backend tears down its own scanout/swapchain images.
    package func shutdownRenderResources() {
        pendingPixelCaptureJobs.removeAll()
        pixelCaptureJobByKey.removeAll()
        pixelCaptureJobByRequest.removeAll()
        pendingPixelCaptureBytes = 0
        for pending in pendingTargetCaptures.values {
            pending.releaseBacking()
        }
        pendingTargetCaptures.removeAll()
        captureWorkStalled = false
        snapshots.releaseAll { _ in }
        Trace.plot("swift.nucleus.renderer.live_snapshots", UInt64(0))
        frameDriver?.shutdown()
        pendingShmUploads.removeAll()
        stagedShmUploads.removeAll()
        unsafe clientUploadTextures.removeAll()
        unsafe retiredClientUploadTextures.removeAll()
        clientUploadStats.pendingBytes = 0
        clientCommitInstants.removeAll()
        presentedCommitsAwaitingRevisionAck.removeAll()
        pendingFrameTelemetry.removeAll()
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

    /// Drop Graphite first, then the GPU device — step two of teardown, run AFTER
    /// the backend tears down its images. Graphite borrows the device and must
    /// never survive it.
    package func teardownDevice() {
        gpu.teardown()
    }
}
