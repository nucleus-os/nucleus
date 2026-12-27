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
        // A context can fail because its device was lost.
        guard !gpu.isDeviceLost else {
            loseDevice()
            return false
        }
        // Everything the old context submitted is finished, and nobody asks
        // it again. A read it still made would otherwise never arrive.
        _ = pollCompletedSubmissionSerial()
        // What an undecided frame would settle goes with the old context.
        for outputID in outputTargets.keys { withdrawFrame(outputID: outputID) }
        // Only the context that drew a copy can give it to its reader.
        abandonFrameCopies(drawnFrameCopies.map(\.id))
        directFrames.removeAll()
        frameDriver?.shutdown()
        frameDriver = nil
        snapshots.releaseAll()
        // The queue is idle, so every submission has completed, and what
        // they retired goes now.
        for releaseID in gpu.releaseResources(completedThrough: .max) {
            onSurfaceReleaseSync?(releaseID)
        }
        serialCompletedAtReplacement = lastSubmittedSerial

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
        if result.status == .deviceLost || gpu.isDeviceLost {
            loseDevice()
        } else if !result.contextUsable {
            _ = recreateGraphiteRenderer()
        }
        return false
    }

    /// Carry the core over to `replacement`, a device brought up in place of
    /// the one it lost. What the lost device retired is released, and the
    /// rest goes with that device once its last user lets go. The content
    /// it showed is the owner's to register again. Every output is drawn in
    /// full next, as after a context replacement. Returns false, leaving the
    /// core stopped, when Graphite cannot record on the replacement.
    package func replaceLostDevice(with replacement: GPU) -> Bool {
        precondition(isDeviceLost, "only a lost device is replaced")
        guard
            let driver = unsafe FrameDriver(
                context: replacement.graphiteContext, resourceHost: resourceHost,
                wakeSink: asyncRenderWakeSink)
        else { return false }
        // The lost device's queue was waited on, so nothing it was given runs.
        for releaseID in gpu.releaseResources(completedThrough: .max) {
            onSurfaceReleaseSync?(releaseID)
        }
        gpu = replacement
        frameDriver = driver
        #if os(Linux)
        if backdropScratchRequested { prepareBackdropScratch() }
        #endif
        pipelineWarmup = unsafe PipelineWarmup(context: driver.context)
        outputsNeedingInitialFrame.formUnion(outputTargets.keys)
        isDeviceLost = false
        NucleusLogger(subsystem: "render-bringup").info("render device replaced")
        return true
    }

    /// Check whether the device is lost. When one of its users outside the
    /// core, such as a copy its presenter submitted, found it lost since the
    /// core last looked, the core first stops using it as ``loseDevice()``
    /// does.
    package func checkForDeviceLoss() -> Bool {
        if !isDeviceLost, gpu.isDeviceLost { loseDevice() }
        return isDeviceLost
    }

    /// Stop every use of a lost device. The frame being recorded is
    /// discarded, the queue is waited on, undecided offers are withdrawn and
    /// every copy fails. The frame driver goes, so nothing is admitted until
    /// the owner replaces the device. Client content stays with the lost
    /// device: no client buffer is released here.
    func loseDevice() {
        guard !isDeviceLost else { return }
        isDeviceLost = true
        NucleusLogger(subsystem: "render-bringup").error("render device lost")
        frameDriver?.discardRecording()
        pipelineWarmup = nil
        // A wait on a lost device returns once the driver has finished or
        // abandoned what was submitted, so a failed copy's destination is
        // no longer written.
        waitForGpuIdle()
        for outputID in outputTargets.keys { withdrawFrame(outputID: outputID) }
        directFrames.removeAll()
        failFrameCopies()
        frameDriver?.shutdown()
        frameDriver = nil
        snapshots.releaseAll()
        onDeviceLost?()
    }

    // MARK: - Output geometry

    /// Register (or replace) one output's presentation geometry — the agnostic
    /// `RenderTarget` the FramePlan walk is parameterized by. The presentation
    /// backend calls this when it attaches an output; `recordFrame` looks it up.
}
