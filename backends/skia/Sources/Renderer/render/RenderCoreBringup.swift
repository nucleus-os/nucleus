import NucleusDiagnostics
import SkiaGraphiteBridge

extension RenderCore {
    #if os(Linux)
    /// Prepare the compositor's narrow backdrop passes on the frame recorder.
    /// The pipeline worker has its own scratch cache. Applications need neither
    /// this allocation nor a second owner for the textures.
    package func prepareBackdropScratch() {
        backdropScratchRequested = true
        _ = unsafe frameDriver?.recorder.warmBackdropScratch()
    }
    #endif

    @discardableResult
    func recreateGraphiteRenderer() -> Bool {
        // Uploads still waiting for a frame stay queued for the replacement
        // renderer. The textures earlier uploads filled go with the client
        // resources below, so a waiting upload of rows alone is refused and
        // its producer sends the complete image next.
        frameDriver?.discardRecording()
        pipelineWarmup = nil
        waitForGpuIdle()
        // What an undecided frame would settle goes with the old context.
        for outputID in Array(offeredFrames.keys) { withdrawOffer(outputID: outputID) }
        directFrames.removeAll()
        frameDriver?.shutdown()
        frameDriver = nil
        snapshots.releaseAll()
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
        #if os(Linux)
        if backdropScratchRequested { prepareBackdropScratch() }
        #endif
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
