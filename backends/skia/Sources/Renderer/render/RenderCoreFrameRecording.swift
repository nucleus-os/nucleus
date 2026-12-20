package import NucleusGraphics
package import NucleusRendering
internal import FramePlanning
import NucleusDiagnostics
package import RenderModel
import SkiaGraphiteBridge
import Tracy

/// One scene published for the renderer, with what publishing it took. The
/// scene names the revision, its lock composition and which lock composition
/// that is; nothing the renderer holds can widen what it may show.
package struct ScenePublication: Sendable {
    package let scene: RenderSnapshot
    package let elapsedNs: UInt64

    package init(scene: RenderSnapshot, elapsedNs: UInt64) {
        self.scene = scene
        self.elapsedNs = elapsedNs
    }
}

/// One output's frame, planned before its target is acquired.
package struct PlannedOutputFrame {
    package let outputID: UInt64
    private(set) var frame: FrameDriver.PlannedFrame
    let frameSerial: UInt64
    let treeSnapshotNs: UInt64
    let binding: OutputPresentationLedger.Binding
    let lockGeneration: UInt64
    var lease: SnapshotLease?
    var prepared = ContinuousClock.now

    /// The colors the frame draws, which its target must hold.
    package var contentRange: ContentRange { frame.contentRange }

    /// Whether the output's final pass converts the frame.
    package var convertsThroughFinalPass: Bool { frame.colorPipeline != nil }

    /// The accumulator clears to opaque black. Source-over, including
    /// masked textures and shadows, preserves that alpha. A replacement
    /// blend or backdrop can invalidate it. The final pass writes alpha one.
    package var isOpaque: Bool {
        convertsThroughFinalPass
            || frame.plan.ops.allSatisfy { op in
                switch op {
                case .textureQuad(let quad): quad.blendMode == .srcOver
                case .fillQuad(let quad): quad.blendMode == .srcOver || quad.color.3 == 1
                case .visualStyle, .shadowQuad: true
                case .backdrop: false
                }
            }
    }

    /// Record the frame without the final pass: the display converts it.
    mutating func leaveConversionToDisplay() { frame.colorPipeline = nil }
}

@MainActor
extension RenderCore {
    /// Publish the scene as it is now, for a host whose renderer publishes
    /// for itself or a copy no frame request asked for. No GPU object or
    /// completion callback enters the snapshot.
    func publishScene() -> ScenePublication? {
        let started = telemetryClock.now
        guard
            let scene = store.publish(
                rootContexts: outputRootContexts, rootLayers: outputRootLayerIDs,
                lockComposition: lockComposition, lockGeneration: lockCompositionGeneration)
        else {
            releaseSceneBaseline()
            return nil
        }
        let publication = ScenePublication(
            scene: scene, elapsedNs: elapsedNanoseconds(started, telemetryClock.now))
        adopt(publication)
        return publication
    }

    /// The store had no room for a publication. A disposable baseline must
    /// never hold the credit needed for its own replacement.
    package func releaseSceneBaseline() {
        if store.snapshotUsage.pending == 0 { frameDriver?.scene = CompiledScene() }
    }

    /// Take `publication` as what frames show from now on: its lock
    /// composition, its damage for every output, and the layers it dropped.
    /// Every publication reaches the renderer, also one for an output that
    /// cannot draw it, so no output misses a revision's damage.
    package func adopt(_ publication: ScenePublication) {
        let scene = publication.scene
        lockComposition = scene.lockComposition
        lockCompositionGeneration = scene.lockGeneration
        outputPresentationLedger.publish(scene)
        for id in scene.changed {
            guard let layer = scene.tree.get(id) else {
                frameDriver?.producer.evict(layerId: id)
                continue
            }
            if layer.model.visualStyle?.shadow == nil {
                frameDriver?.producer.evictShadows(layerId: id)
            }
        }
        if Trace.enabled {
            Trace.plot("swift.renderer.scene.changed", UInt64(scene.changed.count))
            Trace.plot("swift.renderer.scene.publish_ns", publication.elapsedNs)
            let usage = store.snapshotUsage
            Trace.plot("swift.renderer.scene.snapshot_bytes", usage.bytes)
            Trace.plot("swift.renderer.scene.restoration_bytes", usage.restorationBytes)
            Trace.plot("swift.renderer.scene.revisions", UInt64(usage.revisions))
            Trace.plot("swift.renderer.scene.pending_releases", UInt64(usage.pending))
        }
    }

    /// Plan `outputID`'s next frame: drain resource mutations, snapshot the
    /// tree, and find the colors the frame draws, before any target exists.
    package func planFrame(
        outputID: UInt64,
        forceFullDamage: Bool = false
    ) -> PlannedOutputFrame? {
        guard let publication = publishScene() else { return nil }
        return planFrame(
            outputID: outputID, forceFullDamage: forceFullDamage, publication: publication)
    }

    private func planFrame(
        outputID: UInt64, forceFullDamage: Bool, publication: ScenePublication
    ) -> PlannedOutputFrame? {
        let scene = publication.scene
        guard let driver = frameDriver, var renderTarget = outputTargets[outputID],
            let binding = outputPresentationLedger.entries[outputID]?.binding
        else {
            return nil
        }
        renderTarget.headroom = outputHeadroom(outputID)
        let pending = outputPresentationLedger.entries[outputID]
        for handle in resourceHost.runtimeEffects.takeEvictedHandles() {
            driver.evictCompiledEffect(handle)
        }
        frameSerial &+= 1
        let frame = FrameInfo(
            outputId: outputID,
            width: renderTarget.pixelSize.width,
            height: renderTarget.pixelSize.height,
            scale: renderTarget.scale, frameSerial: frameSerial,
            fullDamage: forceFullDamage
                || pending?.fullRepair == true
                || outputsNeedingInitialFrame.contains(outputID))

        let planned = driver.planFrame(
            FrameDriver.FramePlanRequest(
                snapshot: scene, damage: pending?.damage,
                target: renderTarget,
                frame: frame,
                colorPipeline: colorPipeline(outputID: outputID)),
            resolver: RenderCoreFrameResourceResolver(owner: self, lease: scene.lease))
        return PlannedOutputFrame(
            outputID: outputID, frame: planned, frameSerial: frameSerial,
            treeSnapshotNs: publication.elapsedNs, binding: binding,
            lockGeneration: scene.lockGeneration, lease: scene.lease)
    }

    /// Record `planned` into `target`, which the backend prepared for the
    /// frame's content range.
    package func recordFrame(_ planned: PlannedOutputFrame, target: GPU.FrameTarget) -> Bool {
        recordFrame(planned, target: target, copies: []) != nil
    }

    /// Record `planned` into `target`, drawing `copies` of the composed frame
    /// in the same recording. Returns the copies drawn and the frame's damage
    /// in output pixels (nil for all of it), or nil when nothing was
    /// submitted.
    func recordFrame(
        _ planned: PlannedOutputFrame, target: GPU.FrameTarget,
        copies: [PendingFrameCopy<GPU.FrameTarget>], cursor: CursorComposition = .init(),
        finalPassTarget: FinalPassHistory.Target? = nil
    ) -> ([RecordedFrameCopy], [FrameCopyRegion]?)? {
        let renderStarted = telemetryClock.now
        if Trace.enabled {
            Trace.plot("swift.renderer.record.serial", planned.frameSerial)
            Trace.plot("swift.renderer.record.output_id", planned.outputID)
            Trace.plot(
                "swift.renderer.record.prepared_age_ns",
                elapsedNanoseconds(planned.prepared, renderStarted))
            Trace.plot(
                "swift.renderer.record.conversion", UInt64(planned.convertsThroughFinalPass ? 1 : 0)
            )
            Trace.plot("swift.renderer.record.copies", UInt64(copies.count))
        }
        lastFrameRenderStarted = renderStarted
        lastFrameContributions.removeAll(keepingCapacity: true)
        lastFrameAcquiredSurfaceIDs.removeAll(keepingCapacity: true)
        let outputID = planned.outputID
        guard let driver = frameDriver, planned.frameSerial == frameSerial,
            planned.lockGeneration == lockCompositionGeneration,
            planned.binding == outputPresentationLedger.entries[outputID]?.binding
        else {
            for copy in copies { copy.onEvent(.failed) }
            return nil
        }

        // Wrap a TRANSIENT surface over the borrowed image, render into it, and let
        // it drop at the end of this scope. No long-lived surface outlives the image.
        let phaseStarted = telemetryClock.now
        // The GPU refuses a target that cannot honour its submission contract
        // before anything is recorded, so a DRM target without its exportable
        // signal never degrades into an ordinary or CPU-synchronous submit.
        guard let surface = unsafe gpu.makeSurface(for: target, recorder: driver.recorder),
            unsafe surface.isValid()
        else {
            for copy in copies { copy.onEvent(.failed) }
            return nil
        }
        let targetWrapNs = elapsedNanoseconds(phaseStarted, telemetryClock.now)

        // The transfers of staged client images go to the queue only once
        // the target is valid, and ahead of the frame, so the GPU copies them
        // while the frame records.
        submitPendingClientUploads()
        // A warm-up still compiling (just after the context came up, before
        // anything is on screen) finishes first, so the frame finds its
        // pipelines rather than compiling them one by one.
        finishPipelineWarmup()
        let pipelinesBefore = unsafe driver.context.onDemandPipelineCount()
        let treeSnapshotNs = planned.treeSnapshotNs
        let submissionSerial = frameSerial
        var recordedCopies: [RecordedFrameCopy] = []
        var copiedDamage: [FrameCopyRegion]?
        let result = unsafe driver.renderFrame(
            planned.frame,
            scanout: surface,
            resolver: RenderCoreFrameResourceResolver(owner: self, lease: planned.lease),
            cursor: cursor,
            finalPassTarget: finalPassTarget,
            copying: copies.isEmpty
                ? nil
                : { composed, damage in
                    copiedDamage = damage
                    recordedCopies = unsafe self.drawFrameCopies(
                        copies, from: composed, driver: driver)
                }
        ) { recording, acquiredSurfaceIDs in
            unsafe gpu.submit(
                recording, into: target, surface: surface,
                waitingOnClientSurfaces: acquiredSurfaceIDs,
                submissionSerial: submissionSerial)
        }
        // A frame that was not submitted has discarded what it recorded.
        guard let result else {
            // Nothing was submitted, so nothing reads the copies' surfaces.
            if recordedCopies.isEmpty {
                for copy in copies { copy.onEvent(.failed) }
            }
            for copy in recordedCopies { copy.onEvent(.failed) }
            return nil
        }
        // What each texture held when the recording read it. An upload still
        // waiting, or refused, leaves a surface's earlier content there.
        lastFrameContributions = result.contributions.map { contribution in
            var contribution = contribution
            contribution.content = clientContents[contribution.clientSurfaceID]
            return contribution
        }
        lastFrameAcquiredSurfaceIDs = result.acquiredSurfaceIDs
        var telemetry = RenderFrameTelemetry()
        telemetry.generation = lastFrameTelemetry.generation &+ 1
        telemetry.outputID = outputID
        telemetry.frameSerial = frameSerial
        telemetry.operationCount = UInt64(result.operationCount)
        telemetry.referencedSurfaceCount = UInt64(result.referencedSurfaceIDs.count)
        telemetry.uniqueTextureCount = UInt64(result.uniqueTextureCount)
        telemetry.paintRequestCount = UInt64(result.paintRequestCount)
        telemetry.shadowMaterialCount = UInt64(result.shadowMaterialCount)
        telemetry.backdropBlurRegionCount = UInt64(result.backdropBlurRegionCount)
        let changed = result.referencedSurfaceIDs.compactMap { clientCommitInstants[$0] }
        telemetry.changedSurfaceCount = UInt64(changed.count)
        telemetry.damageRectCount = UInt64(result.damageRectCount)
        telemetry.damagePixelCount = result.damagePixelCount
        telemetry.fullDamage = result.fullDamage
        let producerStats = driver.takeProducerWorkStats()
        telemetry.paintRepaintCount = producerStats.paintRepaint
        telemetry.partialPaintRepaintCount = producerStats.paintPartialRepaint
        telemetry.fullPaintRepaintCount = producerStats.paintFullRepaint
        telemetry.shadowRepaintCount = producerStats.shadowRepaint
        telemetry.producerDrawCount = producerStats.drawQuad
        telemetry.producerTexturePassCount = producerStats.texturePass
        telemetry.producerInvalidationCount = producerStats.invalidate
        Trace.plot(
            "swift.nucleus.renderer.paint_repaints",
            producerStats.paintRepaint)
        Trace.plot(
            "swift.nucleus.renderer.paint_partial_repaints",
            producerStats.paintPartialRepaint)
        Trace.plot(
            "swift.nucleus.renderer.paint_full_repaints",
            producerStats.paintFullRepaint)
        Trace.plot(
            "swift.nucleus.renderer.shadow_repaints",
            producerStats.shadowRepaint)
        Trace.plot(
            "swift.nucleus.renderer.producer_draws",
            producerStats.drawQuad)
        Trace.plot(
            "swift.nucleus.renderer.texture_passes",
            producerStats.texturePass)
        Trace.plot(
            "swift.nucleus.renderer.producer_invalidations",
            producerStats.invalidate)
        Trace.plot(
            "swift.nucleus.renderer.damage_regions",
            telemetry.damageRectCount)
        Trace.plot(
            "swift.nucleus.renderer.damage_pixels",
            telemetry.damagePixelCount)
        telemetry.clientCommitToRenderNs = changed.map {
            elapsedNanoseconds($0, renderStarted)
        }
        telemetry.oldestCommitToRenderNs = telemetry.clientCommitToRenderNs.max() ?? 0
        telemetry.targetWrapNs = targetWrapNs
        telemetry.treeSnapshotNs = treeSnapshotNs
        telemetry.timings = result.timings
        telemetry.compiledPipelines =
            unsafe driver.context.onDemandPipelineCount() &- pipelinesBefore
        if telemetry.compiledPipelines > 0 {
            // Each is a compile the frame waited on: a draw the renderer's
            // precompiled set does not cover.
            for label in unsafe driver.context.takeOnDemandPipelineLabels() {
                NucleusLogger(subsystem: "renderer").warning(
                    "output \(outputID) frame \(frameSerial) compiled a pipeline: \(String(label))")
            }
        }
        lastFrameTelemetry = telemetry
        lastFrameReferencedCommitInstants = result.referencedSurfaceIDs.reduce(into: [:]) {
            if let instant = clientCommitInstants[$1] { $0[$1] = instant }
        }
        if let submission = result.submissionResult,
            !submission.isOk()
        {
            _ = acceptGraphiteSubmission(submission)
        }
        guard result.presented, result.submitted else {
            if result.submitted {
                abandonFrameCopies(recordedCopies, submittedAt: frameSerial)
            } else {
                if recordedCopies.isEmpty { for copy in copies { copy.onEvent(.failed) } }
                for copy in recordedCopies { copy.onEvent(.failed) }
            }
            return nil
        }
        lastSubmittedSerial = frameSerial
        return (recordedCopies, copiedDamage)
    }

    /// Initialize a new output before a blocking modeset. The old scene may
    /// be private and the new allocation contains no authorized pixels.
    /// This writes opaque black without sampling, acknowledging a revision,
    /// advancing the damage ledger or creating presentation feedback.
    package func clearForModeset(_ target: GPU.FrameTarget) -> Bool {
        guard let driver = frameDriver,
            let surface = unsafe gpu.makeSurface(for: target, recorder: driver.recorder),
            unsafe surface.isValid()
        else { return false }
        var black = nucleus.skia.Color()
        black.a = 1
        unsafe surface.getCanvas().clear(black)
        frameSerial &+= 1
        let serial = frameSerial
        let result = unsafe driver.submitRecording { recording in
            unsafe gpu.submit(
                recording, into: target, surface: surface,
                waitingOnClientSurfaces: [], submissionSerial: serial)
        }
        guard let result, acceptGraphiteSubmission(result) else { return false }
        lastSubmittedSerial = serial
        return true
    }

    /// Drive a render pass over `backend`: for each presentable output that is
    /// ready and has pending damage, acquire the image to record into, record the
    /// retained tree, and present. Report every scheduled result to the
    /// compositor. Single-window hosts only need to know if they posted, and
    /// show the scene as it is now; a compositor passes the scene each frame
    /// request carries, already adopted.
    @discardableResult
    package func renderReady<Backend: PresentationBackend>(
        backend: Backend, outputs: [UInt64]? = nil, adopted publication: ScenePublication? = nil,
        report: (UInt64, OutputRenderOutcome) -> Void = { _, _ in }
    ) -> Bool where Backend.DrawingTarget == GPU.FrameTarget {
        renderOutputs(
            backend: backend, outputs: outputs, adopted: publication, scanout: { _ in nil }
        ) { id, outcome, _ in
            report(id, outcome)
        }
    }

    /// Report telemetry with each accepted composition. Direct scanout and
    /// unsuccessful attempts carry no sample. Hosts retain no timing history.
    @discardableResult
    package func renderWithScanout<Backend: DirectScanoutPresenter>(
        backend: Backend, outputs: [UInt64]? = nil, adopted publication: ScenePublication? = nil,
        report: (UInt64, OutputRenderOutcome, RenderFrameTelemetry?) -> Void = { _, _, _ in }
    ) -> Bool where Backend.DrawingTarget == GPU.FrameTarget, GPU: ScanoutImageExchange {
        renderOutputs(
            backend: backend, outputs: outputs, adopted: publication,
            scanout: { output in
                guard let id = backend.tryDirectScanout(output) else { return nil }
                return (id, gpu.scanoutSource(forClientSurface: id))
            }, report: report)
    }

    private func renderOutputs<Backend: PresentationBackend>(
        backend: Backend, outputs: [UInt64]?, adopted: ScenePublication?,
        scanout: (UInt64) -> (UInt64, ScanoutSource?)?,
        report: (UInt64, OutputRenderOutcome, RenderFrameTelemetry?) -> Void
    ) -> Bool where Backend.DrawingTarget == GPU.FrameTarget {
        let outputIDs = outputs ?? backend.presentableOutputIDs()
        guard frameDriver != nil else {
            for id in outputIDs { report(id, .failed(.unavailable), nil) }
            return false
        }
        // Client request dispatch only copies/converts SHM. `recordFrame`
        // materializes the latest generation after a composited target exists;
        // direct-scanout-only passes leave the CPU queue coalescing.
        frameDriver?.drainDecodedImages()
        guard let publication = adopted ?? publishScene() else {
            for id in outputIDs { report(id, .blocked, nil) }
            return false
        }
        let targetRevision = publication.scene.revision
        let targetLockGeneration = publication.scene.lockGeneration
        // Force a redraw across outputs while locked (keep the blank present) and on
        // the frame a lock begins/ends (the composition-time filter is not tree
        // damage). Otherwise the damage gate decides per output as normal.
        // Locked outputs redraw continuously. The transition into or out of lock is
        // acknowledged independently by every output, so a flip-pending output can
        // never miss the one-shot composition filter change.
        var any = false
        var acknowledgedUnchanged = false
        for outputID in outputIDs {
            guard let binding = outputPresentationLedger.entries[outputID]?.binding,
                backend.isReadyToPresent(outputID)
            else {
                report(outputID, .blocked, nil)
                continue
            }
            let hasCopies = hasPendingFrameCopies(outputID)
            let targetResourceGeneration =
                frameDriver?.imageResourceRevision(outputID: outputID) ?? 0
            let invalidation = outputPresentationLedger.invalidation(
                outputID: outputID,
                treeRevision: targetRevision,
                lockGeneration: targetLockGeneration,
                resourceGeneration: targetResourceGeneration)
            let forced =
                publication.scene.lockComposition != nil
                || invalidation.forceFullDamage
            guard
                OutputPresentationLedger.shouldRenderOutput(
                    hasPendingDamage: invalidation.treeRevisionChanged,
                    forced: forced,
                    wantsPresent: backend.wantsPresent(outputID) || hasCopies,
                    needsInitialFrame: outputsNeedingInitialFrame.contains(outputID)
                )
            else {
                report(outputID, .unchanged, nil)
                continue
            }
            // The frame rendered now takes the copies waiting for it.
            let copies = takeFrameCopies(outputID)
            // Direct scanout: if a fullscreen client buffer can go straight onto the
            // primary plane, present it with no composition and skip the record pass.
            // Any miss falls through to compositing this output normally.
            if publication.scene.lockComposition == nil,
                let (scannedOut, source) = scanout(outputID)
            {
                // Direct frames bypass composition. Its old snapshot
                // cannot prove the next replacement unchanged.
                frameDriver?.discardSubmittedSnapshot(output: outputID)
                let image = unsafe frameDriver?.registry.resolve(.clientSurface(scannedOut))
                directFrames[outputID] = unsafe DirectFrame(image: image, source: source)
                let frame = (shownFrameCounts[outputID] ?? 0) &+ 1
                shownFrameCounts[outputID] = frame
                copyShownFrame(
                    copies, outputID: outputID,
                    event: .presented(scannedOutDirectly: true, frame: frame, damage: nil))
                outputPresentationLedger.acknowledge(
                    binding, treeRevision: targetRevision,
                    lockGeneration: targetLockGeneration,
                    resourceGeneration: targetResourceGeneration)
                outputsNeedingInitialFrame.remove(outputID)
                any = true
                report(outputID, .submitted, nil)
                continue
            }
            guard
                var planned = planFrame(
                    outputID: outputID, forceFullDamage: invalidation.forceFullDamage,
                    publication: publication)
            else {
                restoreFrameCopies(copies, outputID: outputID)
                report(outputID, .failed(.planning), nil)
                continue
            }
            // A revision that changed nothing this output shows (another
            // output's window drew) presents nothing here: the output keeps
            // its own pace. A present the backend asked for still happens.
            if !forced, !outputsNeedingInitialFrame.contains(outputID),
                !backend.wantsPresent(outputID),
                let driver = frameDriver, driver.drawsNothingNew(planned.frame)
            {
                driver.adoptUnchangedFrame(planned.frame)
                // The copies that asked for a frame show what the output
                // already shows; those waiting for a change keep waiting.
                restoreFrameCopies(
                    copies.filter(\.request.waitsForChange), outputID: outputID)
                copyShownFrame(
                    copies.filter { !$0.request.waitsForChange }, outputID: outputID,
                    event: .unchanged(frame: shownFrameCounts[outputID] ?? 0))
                outputPresentationLedger.acknowledge(
                    binding, treeRevision: targetRevision,
                    lockGeneration: targetLockGeneration,
                    resourceGeneration: targetResourceGeneration)
                acknowledgedUnchanged = true
                report(outputID, .unchanged, nil)
                continue
            }
            // The display converts the frame where it can, and the frame then
            // composes in its own colors.
            if planned.convertsThroughFinalPass,
                backend.convertsComposition(outputID, contentRange: planned.contentRange)
            {
                planned.leaveConversionToDisplay()
            }
            // The backend prepares a target that holds the frame's colors
            // before acquiring it, so no frame presents clipped.
            backend.prepareTarget(outputID, contentRange: planned.contentRange)
            let acquireStarted = telemetryClock.now
            guard let target = backend.acquireTarget(outputID) else {
                restoreFrameCopies(copies, outputID: outputID)
                report(outputID, .failed(.acquisition), nil)
                continue
            }
            outputAcquisitionCount &+= 1
            Trace.plot(
                "swift.nucleus.renderer.output_acquisitions",
                outputAcquisitionCount)
            let acquireTargetNs = elapsedNanoseconds(acquireStarted, telemetryClock.now)
            let recordStarted = telemetryClock.now
            guard
                let (recordedCopies, damage) = recordFrame(
                    planned, target: target, copies: copies,
                    cursor: backend.cursorComposition(outputID),
                    finalPassTarget: backend.finalPassTarget(outputID))
            else {
                // The frame failed its copies.
                // The acquire succeeded but the frame could not be recorded. Let the
                // backend undo the acquire (WSI: consume the acquire semaphore +
                // return the image via a blank present), so the next acquire does not
                // wait on a still-signaled semaphore and eventually deadlock.
                frameDriver?.discardSubmittedSnapshot(output: outputID)
                backend.discardAcquiredTarget(outputID)
                report(outputID, .failed(.recording), nil)
                continue
            }
            lastFrameTelemetry.acquireTargetNs = acquireTargetNs
            lastFrameTelemetry.recordNs = elapsedNanoseconds(recordStarted, telemetryClock.now)
            let finalizeStarted = telemetryClock.now
            backend.prepareSurfaceHints(planned)
            let finalized = backend.didSubmitTarget(outputID)
            lastFrameTelemetry.backendFinalizeNs = elapsedNanoseconds(
                finalizeStarted, telemetryClock.now)
            guard finalized else {
                abandonFrameCopies(recordedCopies, submittedAt: frameSerial)
                frameDriver?.discardSubmittedSnapshot(output: outputID)
                backend.discardAcquiredTarget(outputID)
                report(outputID, .failed(.finalization), nil)
                continue
            }
            let presentStarted = telemetryClock.now
            let accepted = backend.present(outputID)
            // A frame after a scanned-out one changed everything the client
            // buffer showed, whatever the composition's own damage says.
            let followsScanout = accepted && directFrames.removeValue(forKey: outputID) != nil
            lastFrameTelemetry.backendPresentNs = elapsedNanoseconds(
                presentStarted, telemetryClock.now)
            // The copies hold a frame shown only when the backend accepted it.
            if accepted {
                let frame = (shownFrameCounts[outputID] ?? 0) &+ 1
                shownFrameCounts[outputID] = frame
                for copy in recordedCopies {
                    copy.onEvent(
                        .presented(
                            scannedOutDirectly: false, frame: frame,
                            damage: followsScanout ? nil : damage))
                }
                submittedFrameCopies(recordedCopies, serial: frameSerial)
            } else {
                abandonFrameCopies(recordedCopies, submittedAt: frameSerial)
            }
            if accepted {
                frameDriver?.commitSubmittedSnapshot(output: outputID)
                if let renderStarted = lastFrameRenderStarted {
                    lastFrameTelemetry.recordToSubmitNs = elapsedNanoseconds(
                        renderStarted, telemetryClock.now)
                }
                outputPresentationLedger.acknowledge(
                    binding, treeRevision: targetRevision,
                    lockGeneration: targetLockGeneration,
                    resourceGeneration: targetResourceGeneration)
                outputsNeedingInitialFrame.remove(outputID)
                presentedCommitsAwaitingRevisionAck.merge(
                    lastFrameReferencedCommitInstants, uniquingKeysWith: { _, newest in newest })
                any = true
                report(outputID, .submitted, lastFrameTelemetry)
            } else {
                frameDriver?.discardSubmittedSnapshot(output: outputID)
                report(outputID, .rejected, nil)
            }
        }
        if any { backend.didPresentFrame() }
        if any || acknowledgedUnchanged {
            finishPresentedRevision(targetRevision)
        }
        if !backend.defersGpuResourceRetirement { releaseRetiredGpuResources() }
        return any
    }

    /// Removing the last lagging binding can also finish the revision.
    /// Removing every output cannot prove any frame was accepted.
    func finishPresentedRevision(_ revision: UInt64) {
        guard outputPresentationLedger.finishPresentedRevision(revision, in: store) else { return }
        for (id, instant) in presentedCommitsAwaitingRevisionAck
        where clientCommitInstants[id] == instant {
            clientCommitInstants[id] = nil
        }
        presentedCommitsAwaitingRevisionAck.removeAll(keepingCapacity: true)
    }

}
