import NucleusDiagnostics
internal import NucleusRendering
internal import RenderModel
import SkiaGraphiteBridge

extension RenderCore {
    /// What draws on `gpu`: the driver over its Graphite context, and the
    /// composer that `makeComposer` makes. Nil when either cannot be made.
    static func makeRenderer(
        on gpu: GPU, resourceHost: SwiftResourceHost, wakeSink: any AsyncRenderWakeSink,
        makeComposer: ComposerMaker
    ) -> (driver: FrameDriver, composer: any FrameComposer<GPU.FrameTarget>)? {
        guard
            let driver = unsafe FrameDriver(
                context: gpu.graphiteContext, resourceHost: resourceHost, wakeSink: wakeSink,
                limits: .init(deviceBytes: gpu.memoryBytes, allocations: gpu.memoryAllocations))
        else { return nil }
        guard let composer = makeComposer(gpu, driver) else {
            NucleusLogger(subsystem: "render-bringup").error("no composer for the render device")
            driver.shutdown()
            return nil
        }
        driver.compose(with: composer)
        return (driver, composer)
    }

    /// Let go of everything that draws. The queue is idle or lost.
    func dropRenderer() {
        composer?.shutdown()
        composer = nil
        frameDriver?.shutdown()
        frameDriver = nil
    }

    @discardableResult
    func recreateGraphiteRenderer() -> Bool {
        // Uploads still waiting for a frame stay queued for the replacement
        // renderer, and update the textures the device keeps.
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
        // What an undecided frame would settle goes with the old context, and
        // no display will say that the copies drawn with it were shown.
        withdrawEveryFrame()
        abandonFrameCopies(drawnFrameCopies.map(\.id))
        dropRenderer()
        snapshots.releaseAll()
        // The queue is idle, so every submission has completed, and what
        // they retired goes now.
        for releaseID in gpu.releaseResources(completedThrough: .max) {
            onSurfaceReleaseSync?(releaseID)
        }
        submissions.contextReplaced()

        guard gpu.recreateGraphiteContext(),
            let (driver, composer) = Self.makeRenderer(
                on: gpu, resourceHost: resourceHost, wakeSink: asyncRenderWakeSink,
                makeComposer: makeComposer)
        else {
            return false
        }
        self.composer = composer
        frameDriver = driver
        restoreClientSurfaces(into: driver)
        pipelineWarmup = unsafe PipelineWarmup(
            context: driver.context, after: composer.warmup())
        admission.oweEveryOutput()
        return true
    }

    /// Take back every frame an output still has, and forget what the images
    /// that go with the renderer showed.
    private func withdrawEveryFrame() {
        for outputID in admission.outputIDs { withdrawFrame(outputID: outputID) }
        scannedOutBuffers.removeAll()
        admission.forgetShownClients()
    }

    /// Show each client surface's content again through `driver`, which
    /// replaced a renderer on a healthy device: the device kept the content,
    /// so no client commits again.
    private func restoreClientSurfaces(into driver: FrameDriver) {
        guard let exchange = gpu as? any GraphiteImageExchange else { return }
        for surface in unsafe exchange.wrapClientSurfaces(for: driver.recorder) {
            let shown = unsafe shownImage(surface.image, clientSurfaceID: surface.clientSurfaceID)
            unsafe driver.clients.show(
                shown.image, on: surface.clientSurfaceID, revision: nextGeneration(),
                isExtendedRange: shown.extendedRange)
        }
    }

    /// Carry the core over to `replacement`, a device brought up in place of
    /// the one it lost. What the lost device retired is released, and the
    /// rest goes with that device once its last user lets go. The content
    /// it showed is the owner's to register again. Every output is drawn in
    /// full next, as after a context replacement. Returns false, leaving the
    /// core stopped, when nothing can draw on the replacement.
    package func replaceLostDevice(with replacement: GPU) -> Bool {
        precondition(isDeviceLost, "only a lost device is replaced")
        guard
            let (driver, composer) = Self.makeRenderer(
                on: replacement, resourceHost: resourceHost, wakeSink: asyncRenderWakeSink,
                makeComposer: makeComposer)
        else { return false }
        // The lost device's queue was waited on, so nothing it was given runs.
        for releaseID in gpu.releaseResources(completedThrough: .max) {
            onSurfaceReleaseSync?(releaseID)
        }
        gpu = replacement
        self.composer = composer
        frameDriver = driver
        submissions.contextReplaced()
        pipelineWarmup = unsafe PipelineWarmup(
            context: driver.context, after: composer.warmup())
        admission.oweEveryOutput()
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

    /// Stop every use of a lost device. The queue is waited on, undecided
    /// offers are withdrawn and every copy fails. The renderer goes, so nothing
    /// is admitted until the owner replaces the device. Client content stays
    /// with the lost device: no client buffer is released here.
    func loseDevice() {
        guard !isDeviceLost else { return }
        isDeviceLost = true
        NucleusLogger(subsystem: "render-bringup").error("render device lost")
        pipelineWarmup = nil
        // A wait on a lost device returns once the driver has finished or
        // abandoned what was submitted, so a failed copy's destination is
        // no longer written.
        waitForGpuIdle()
        withdrawEveryFrame()
        failFrameCopies()
        dropRenderer()
        snapshots.releaseAll()
        onDeviceLost?()
    }
}
