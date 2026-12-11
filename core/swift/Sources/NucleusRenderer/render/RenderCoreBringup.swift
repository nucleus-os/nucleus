import NucleusDiagnostics
import NucleusSkiaGraphiteBridge

@MainActor
extension RenderCore {
    @discardableResult
    func recreateGraphiteRenderer() -> Bool {
        // A failed insertion never makes staged uploads resident. Return their
        // owned CPU payloads to the coalescing queue before destroying the failed
        // recorder so the replacement renderer can retry them.
        rollbackStagedShmUploads()
        frameDriver?.abandonSubmissionScope()
        pipelineWarmup = nil
        waitForGpuIdle()
        frameDriver?.shutdown()
        frameDriver = nil
        snapshots.releaseAll { _ in }
        unsafe clientUploadTextures.removeAll()
        unsafe retiredClientUploadTextures.removeAll()
        for releaseID in gpu.releaseAllClientResources() {
            onSurfaceReleaseSync?(releaseID)
        }

        guard gpu.recreateGraphiteContext(),
            let driver = unsafe FrameDriver(
                context: context,
                resourceHost: resourceHost,
                wakeSink: asyncRenderWakeSink)
        else {
            return false
        }
        frameDriver = driver
        pipelineWarmup = unsafe PipelineWarmup(context: driver.context)
        outputsNeedingInitialFrame.formUnion(outputTargets.keys)
        return true
    }

    func acceptGraphiteSubmission(
        _ result: nucleus.skia.SubmissionResult
    ) -> Bool {
        guard !result.isOk() else { return true }
        #if canImport(Glibc)
        let line =
            "graphite-submit: status=\(result.status.rawValue) "
            + "insert=\(result.insertStatus.rawValue) "
            + "context_usable=\(result.contextUsable) "
            + "diagnostic=\(String(result.diagnostic))"
        NucleusLogger(subsystem: "render-bringup").info(line)
        #endif
        if !result.contextUsable {
            _ = recreateGraphiteRenderer()
        }
        return false
    }

    // MARK: - Output geometry

    /// Register (or replace) one output's presentation geometry — the agnostic
    /// `RenderTarget` the FramePlan walk is parameterized by. The presentation
    /// backend calls this when it attaches an output; `recordFrame` looks it up.
}
