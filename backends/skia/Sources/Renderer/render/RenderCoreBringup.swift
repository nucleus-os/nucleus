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
        // renderer, and update the textures the device keeps.
        frameDriver?.discardRecording()
        pipelineWarmup = nil
        waitForGpuIdle()
        // What an undecided frame would settle goes with the old context.
        for outputID in Array(offeredFrames.keys) { withdrawOffer(outputID: outputID) }
        directFrames.removeAll()
        frameDriver?.shutdown()
        frameDriver = nil
        snapshots.releaseAll()
        // The queue is idle, so every submission has completed, and what
        // they retired goes now.
        for releaseID in gpu.releaseResources(completedThrough: .max) {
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
        restoreClientSurfaces(into: driver)
        #if os(Linux)
        if backdropScratchRequested { prepareBackdropScratch() }
        #endif
        pipelineWarmup = unsafe PipelineWarmup(context: driver.context)
        outputsNeedingInitialFrame.formUnion(outputTargets.keys)
        return true
    }

    /// Show each client surface's content again through `driver`, which
    /// replaced a renderer on a healthy device: the device kept the content,
    /// so no client commits again.
    private func restoreClientSurfaces(into driver: FrameDriver) {
        guard let exchange = gpu as? any GraphiteImageExchange else { return }
        for surface in unsafe exchange.wrapClientSurfaces(for: driver.recorder) {
            let shown = unsafe shownImage(surface.image, clientSurfaceID: surface.clientSurfaceID)
            unsafe driver.registry.register(
                key: .clientSurface(surface.clientSurfaceID), image: shown.image,
                width: surface.width, height: surface.height, contentRevision: nextGeneration(),
                extendedRange: shown.extendedRange)
        }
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
