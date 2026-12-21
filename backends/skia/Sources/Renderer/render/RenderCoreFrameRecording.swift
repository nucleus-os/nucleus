package import NucleusGraphics
internal import NucleusRendering
internal import FramePlanning
import NucleusDiagnostics
package import RenderModel
import SkiaGraphiteBridge
import Tracy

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

extension RenderCore {
    /// The scene had no room for a publication and no release is on its way.
    /// A disposable baseline must never hold the credit needed for its own
    /// replacement.
    package func releaseSceneBaseline() { frameDriver?.scene = CompiledScene() }

    /// Take `publication` as what frames show from now on: the roots each
    /// output enters it by, its lock composition, its damage for every
    /// output, and the layers it dropped. Every publication reaches the
    /// renderer, also one for an output that cannot draw it, so no output
    /// misses a revision's damage.
    package func adopt(_ publication: ScenePublication) {
        let scene = publication.scene
        for id in outputTargets.keys
        where scene.rootContexts[id] != adoptedRootContexts[id]
            || scene.rootLayers[id] != adoptedRootLayers[id]
        {
            outputsNeedingInitialFrame.insert(id)
        }
        adoptedRootContexts = scene.rootContexts
        adoptedRootLayers = scene.rootLayers
        adoptedRevision = scene.revision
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
    }

    /// Plan `outputID`'s next frame of the adopted `publication`: drain
    /// resource mutations and find the colors the frame draws, before any
    /// target exists.
    package func planFrame(
        outputID: UInt64, adopted publication: ScenePublication, forceFullDamage: Bool = false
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
        releaseRetiredSnapshots()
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
            resolver: RenderCoreFrameResourceResolver(owner: self, lease: scene.lease),
            provideClientContent: { [weak self] in
                self?.clientContentSource?.provideClientContent($0, forOutput: outputID)
            })
        return PlannedOutputFrame(
            outputID: outputID, frame: planned, frameSerial: frameSerial,
            treeSnapshotNs: publication.elapsedNs, binding: binding,
            lockGeneration: scene.lockGeneration, lease: scene.lease)
    }

    /// Record `planned` into `target`, which the backend prepared for the
    /// frame's content range. Nil when nothing was submitted.
    package func recordFrame(
        _ planned: PlannedOutputFrame, target: GPU.FrameTarget
    ) -> RecordedFrame? {
        recordFrame(planned, target: target, copies: [])?.composed.frame
    }

    /// Record `planned` into `target`, drawing `copies` of the composed frame
    /// in the same recording. Nil when nothing was submitted; the copies have
    /// then failed.
    func recordFrame(
        _ planned: PlannedOutputFrame, target: GPU.FrameTarget,
        copies: [PendingFrameCopy<GPU.FrameTarget>], cursor: CursorComposition = .init(),
        finalPassTarget: FinalPassHistory.Target? = nil
    ) -> (composed: ComposedFrame, telemetry: RenderFrameTelemetry)? {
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
        let outputID = planned.outputID
        guard let driver = frameDriver, planned.frameSerial == frameSerial,
            planned.lockGeneration == lockCompositionGeneration,
            planned.binding == outputPresentationLedger.entries[outputID]?.binding
        else {
            for copy in copies { copy.completion(.failed) }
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
            for copy in copies { copy.completion(.failed) }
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
                for copy in copies { copy.completion(.failed) }
            }
            for copy in recordedCopies { copy.completion(.failed) }
            return nil
        }
        // What each texture held when the recording read it. An upload still
        // waiting, or refused, leaves a surface's earlier content there.
        let contributions = result.contributions.map { contribution in
            var contribution = contribution
            contribution.content = clientContents[contribution.clientSurfaceID]
            return contribution
        }
        var telemetry = RenderFrameTelemetry()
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
        if let submission = result.submissionResult,
            !submission.isOk()
        {
            _ = acceptGraphiteSubmission(submission)
        }
        guard result.presented, result.submitted else {
            if result.submitted {
                abandonFrameCopies(trackFrameCopies(recordedCopies, serial: submissionSerial))
            } else {
                if recordedCopies.isEmpty { for copy in copies { copy.completion(.failed) } }
                for copy in recordedCopies { copy.completion(.failed) }
            }
            return nil
        }
        lastSubmittedSerial = submissionSerial
        let composed = ComposedFrame(
            frame: RecordedFrame(
                offer: FrameOffer(outputID: outputID, serial: submissionSerial),
                contributions: contributions,
                acquiredClientSurfaceIDs: result.acquiredSurfaceIDs),
            copies: trackFrameCopies(recordedCopies, serial: submissionSerial),
            damage: copiedDamage,
            referencedCommitInstants: result.referencedSurfaceIDs.reduce(into: [:]) {
                if let instant = clientCommitInstants[$1] { $0[$1] = instant }
            })
        return (composed, telemetry)
    }

    /// Initialize a new output before a blocking modeset. The old scene may
    /// be private and the new allocation contains no authorized pixels.
    /// This writes opaque black without sampling, acknowledging a revision,
    /// advancing the damage ledger or creating presentation feedback. Returns
    /// the submission's serial, or nil when nothing was submitted.
    package func clearForModeset(_ target: GPU.FrameTarget) -> UInt64? {
        guard let driver = frameDriver,
            let surface = unsafe gpu.makeSurface(for: target, recorder: driver.recorder),
            unsafe surface.isValid()
        else { return nil }
        var black = nucleus.skia.Color()
        black.a = 1
        unsafe surface.getCanvas().clear(black)
        let serial = allocateSubmissionSerial()
        let result = unsafe driver.submitRecording { recording in
            unsafe gpu.submit(
                recording, into: target, surface: surface,
                waitingOnClientSurfaces: [], submissionSerial: serial)
        }
        guard let result, acceptGraphiteSubmission(result) else { return nil }
        lastSubmittedSerial = serial
        return serial
    }

    /// Drive a render pass over `backend`: for each presentable output that is
    /// ready and has pending damage, acquire the image to record into, record the
    /// adopted `publication`, and hand the frame to its display. Report what
    /// each output's frame came to. Single-window hosts only need to know if
    /// they posted. Hosts retain no timing history.
    @discardableResult
    package func renderReady<Backend: PresentationBackend>(
        backend: Backend, outputs: [UInt64]? = nil, adopted publication: ScenePublication,
        report: (OutputFrameReport) -> Void = { _ in }
    ) -> Bool where Backend.DrawingTarget == GPU.FrameTarget {
        renderOutputs(
            backend: backend, outputs: outputs, adopted: publication, scanout: nil, report: report)
    }

    /// `renderReady` over a backend that can scan a client's buffer out
    /// instead.
    @discardableResult
    package func renderWithScanout<Backend: DirectScanoutPresenter>(
        backend: Backend, outputs: [UInt64]? = nil, adopted publication: ScenePublication,
        report: (OutputFrameReport) -> Void = { _ in }
    ) -> Bool where Backend.DrawingTarget == GPU.FrameTarget, GPU: ScanoutImageExchange {
        renderOutputs(
            backend: backend, outputs: outputs, adopted: publication,
            scanout: { [gpu] offer in
                switch backend.tryDirectScanout(offer) {
                case .compose: nil
                case .accepted(let id): (id, gpu.scanoutSource(forClientSurface: id), .accepted)
                case .pending(let id): (id, gpu.scanoutSource(forClientSurface: id), .pending)
                }
            }, report: report)
    }

    /// The client surface a presenter took for an offer, its buffer, and
    /// whether the display has accepted it.
    private typealias DirectScanout = (
        clientSurfaceID: UInt64, source: ScanoutSource?, answer: PresentationAnswer
    )

    private func renderOutputs<Backend: PresentationBackend>(
        backend: Backend, outputs: [UInt64]?, adopted publication: ScenePublication,
        scanout: ((FrameOffer) -> DirectScanout?)?, report: (OutputFrameReport) -> Void
    ) -> Bool where Backend.DrawingTarget == GPU.FrameTarget {
        let outputIDs = outputs ?? backend.presentableOutputIDs()
        // A wait or a transfer can find the device lost between frames.
        if gpu.isDeviceLost { loseDevice() }
        guard frameDriver != nil else {
            for id in outputIDs {
                report(OutputFrameReport(outputID: id, outcome: .failed(.unavailable)))
            }
            return false
        }
        // Client request dispatch only copies/converts SHM. `recordFrame`
        // materializes the latest generation after a composited target exists;
        // direct-scanout-only passes leave the CPU queue coalescing.
        frameDriver?.drainDecodedImages()
        var any = false
        for outputID in outputIDs {
            let frame = renderOutput(
                outputID, backend: backend, adopted: publication, scanout: scanout)
            if frame.outcome == .submitted { any = true }
            report(frame)
        }
        if any { backend.didPresentFrame() }
        if !backend.defersGpuResourceRetirement { releaseRetiredGpuResources() }
        return any
    }

    private func renderOutput<Backend: PresentationBackend>(
        _ outputID: UInt64, backend: Backend, adopted publication: ScenePublication,
        scanout: ((FrameOffer) -> DirectScanout?)?
    ) -> OutputFrameReport where Backend.DrawingTarget == GPU.FrameTarget {
        func report(_ outcome: OutputRenderOutcome) -> OutputFrameReport {
            OutputFrameReport(outputID: outputID, outcome: outcome)
        }
        guard let binding = outputPresentationLedger.entries[outputID]?.binding,
            !hasOfferedFrame(outputID: outputID), backend.isReadyToPresent(outputID)
        else { return report(.blocked) }
        // What changed since, and who may be seen, is known for the scene
        // adopted last alone.
        guard publication.scene.revision == adoptedRevision,
            publication.scene.lockGeneration == lockCompositionGeneration
        else { return report(.failed(.planning)) }
        let resourceGeneration = frameDriver?.imageResourceRevision(outputID: outputID) ?? 0
        let invalidation = outputPresentationLedger.invalidation(
            outputID: outputID,
            treeRevision: publication.scene.revision,
            lockGeneration: publication.scene.lockGeneration,
            resourceGeneration: resourceGeneration)
        // Force a redraw across outputs while locked (keep the blank present) and on
        // the frame a lock begins/ends (the composition-time filter is not tree
        // damage). Otherwise the damage gate decides per output as normal.
        // Locked outputs redraw continuously. The transition into or out of lock is
        // acknowledged independently by every output, so a flip-pending output can
        // never miss the one-shot composition filter change.
        let forced = publication.scene.lockComposition != nil || invalidation.forceFullDamage
        guard
            OutputPresentationLedger.shouldRenderOutput(
                hasPendingDamage: invalidation.treeRevisionChanged,
                forced: forced,
                wantsPresent: backend.wantsPresent(outputID) || hasPendingFrameCopies(outputID),
                needsInitialFrame: outputsNeedingInitialFrame.contains(outputID))
        else { return report(.unchanged) }
        // Direct scanout: if a fullscreen client buffer can go straight onto the
        // primary plane, present it with no composition and skip the record pass.
        // Any miss falls through to compositing this output normally.
        if publication.scene.lockComposition == nil, let scanout {
            let offer = FrameOffer(outputID: outputID, serial: allocateSubmissionSerial())
            if let taken = scanout(offer) {
                let image = unsafe frameDriver?.registry.resolve(
                    .clientSurface(taken.clientSurfaceID))
                beginOffer(
                    offer, binding: binding,
                    direct: unsafe DirectFrame(image: image, source: taken.source),
                    publication: publication, resourceGeneration: resourceGeneration)
                return answered(offer, taken.answer, telemetry: nil)
            }
        }
        // The frame rendered now takes the copies waiting for it.
        let copies = takeFrameCopies(outputID)
        guard
            var planned = planFrame(
                outputID: outputID, adopted: publication,
                forceFullDamage: invalidation.forceFullDamage)
        else {
            restoreFrameCopies(copies, outputID: outputID)
            return report(.failed(.planning))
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
            restoreFrameCopies(copies.filter(\.request.waitsForChange), outputID: outputID)
            let taken = copies.filter { !$0.request.waitsForChange }
            copyShownFrame(taken, outputID: outputID)
            outputPresentationLedger.acknowledge(
                binding, treeRevision: publication.scene.revision,
                lockGeneration: publication.scene.lockGeneration,
                resourceGeneration: resourceGeneration)
            finishPresentedRevision()
            return OutputFrameReport(
                outputID: outputID, outcome: .unchanged,
                copies: TakenFrameCopies(
                    ids: taken.map(\.id), frame: shownFrame(outputID: outputID), damage: nil))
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
            return report(.failed(.acquisition))
        }
        outputAcquisitionCount &+= 1
        Trace.plot("swift.nucleus.renderer.output_acquisitions", outputAcquisitionCount)
        let recordStarted = telemetryClock.now
        guard
            let recorded = recordFrame(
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
            return report(.failed(.recording))
        }
        let finalizeStarted = telemetryClock.now
        var telemetry = recorded.telemetry
        telemetry.acquireTargetNs = elapsedNanoseconds(acquireStarted, recordStarted)
        telemetry.recordNs = elapsedNanoseconds(recordStarted, finalizeStarted)
        let frame = recorded.composed.frame
        beginOffer(
            frame.offer, binding: binding, composed: recorded.composed,
            publication: publication, resourceGeneration: resourceGeneration)
        backend.prepareSurfaceHints(planned)
        let finalized = backend.didSubmitTarget(frame)
        let offered = telemetryClock.now
        telemetry.backendFinalizeNs = elapsedNanoseconds(finalizeStarted, offered)
        telemetry.recordToOfferNs = elapsedNanoseconds(recordStarted, offered)
        guard finalized else {
            settle(frame.offer, accepted: false)
            backend.discardAcquiredTarget(outputID)
            return report(.failed(.finalization))
        }
        return answered(frame.offer, backend.present(frame), telemetry: telemetry)
    }

    /// What handing `offer` over came to.
    private func answered(
        _ offer: FrameOffer, _ answer: PresentationAnswer, telemetry: RenderFrameTelemetry?
    ) -> OutputFrameReport {
        let outputID = offer.outputID
        let copies = copiesTakenByOffer(outputID: outputID)
        switch answer {
        case .accepted:
            settle(offer, accepted: true)
            return OutputFrameReport(
                outputID: outputID, outcome: .submitted, copies: copies, telemetry: telemetry)
        case .refused:
            settle(offer, accepted: false)
            return OutputFrameReport(outputID: outputID, outcome: .rejected)
        case .pending:
            return OutputFrameReport(
                outputID: outputID, outcome: .offered, copies: copies, telemetry: telemetry)
        }
    }

    /// Whether every output shows `revision`, the latest one adopted. No
    /// output at all shows nothing.
    package func everyOutputShows(_ revision: UInt64) -> Bool {
        revision == adoptedRevision && outputPresentationLedger.everyOutputShows(revision)
    }

    /// Removing the last lagging binding can also finish the revision.
    /// Removing every output cannot prove any frame was accepted.
    func finishPresentedRevision() {
        guard everyOutputShows(adoptedRevision) else { return }
        for (id, instant) in presentedCommitsAwaitingRevisionAck
        where clientCommitInstants[id] == instant {
            clientCommitInstants[id] = nil
        }
        presentedCommitsAwaitingRevisionAck.removeAll(keepingCapacity: true)
    }

}
