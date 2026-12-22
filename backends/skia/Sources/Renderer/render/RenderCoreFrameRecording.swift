package import NucleusGraphics
internal import NucleusRendering
internal import FramePlanning
import NucleusDiagnostics
package import RenderModel
import SkiaGraphiteBridge
import Tracy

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

    /// Prepare `outputID`'s next frame of the adopted `publication`, before any
    /// target exists. `cursor` is the pointer its output pass draws over the
    /// scene, and `displayConverts` says whether the display converts a
    /// composition of the colors it is given, in place of the output's final
    /// pass.
    package func prepareFrame(
        outputID: UInt64, adopted publication: ScenePublication, forceFullDamage: Bool = false,
        cursor: CursorComposition = .init(),
        displayConverts: (ContentRange) -> Bool = { _ in false }
    ) -> PreparedFrame? {
        let scene = publication.scene
        guard let driver = frameDriver, let topology = outputTopology(outputID),
            let pending = outputPresentationLedger.entries[outputID]
        else {
            return nil
        }
        let renderTarget = topology.target
        for handle in resourceHost.runtimeEffects.takeEvictedHandles() {
            driver.evictCompiledEffect(handle)
        }
        releaseRetiredSnapshots()
        driver.synchronize(with: scene)
        let draft = FrameDraft(
            FrameDriver.FramePlanRequest(
                snapshot: scene, damage: pending.damage, target: renderTarget,
                frame: FrameInfo(
                    outputId: outputID, width: renderTarget.pixelSize.width,
                    height: renderTarget.pixelSize.height, scale: renderTarget.scale,
                    fullDamage: forceFullDamage || pending.fullRepair
                        || outputsNeedingInitialFrame.contains(outputID)),
                publicationNs: publication.elapsedNs,
                history: driver.compositionHistory(output: outputID), cursor: cursor),
            scene: driver.scene.view, content: resourceHost)
        // The clients' content comes in only now that the frame named it, and
        // before anything is decided from its colors.
        let clients = draft.plan.resourceSummary.clientSurfaceIDs
        clientContentSource?.provideClientContent(clients, forOutput: outputID)
        let contentRange = driver.contentRange(of: draft)
        return draft.prepared(
            with: FrameDraft.Facts(
                generations: FrameGenerations(
                    scene: scene.revision, lock: scene.lockGeneration, topology: topology,
                    images: driver.imageResourceRevision(outputID: outputID),
                    clients: driver.clientGenerations(clients), device: deviceGeneration),
                contentRange: contentRange,
                colorPipeline: topology.colorPipeline.flatMap {
                    displayConverts(contentRange) ? nil : $0
                },
                copies: pendingFrameCopies[outputID]?.map(\.id) ?? []))
    }

    /// How `outputID` shows its frames now; nil once it is gone.
    private func outputTopology(_ outputID: UInt64) -> OutputTopology? {
        guard var target = outputTargets[outputID] else { return nil }
        target.headroom = outputHeadroom(outputID)
        return OutputTopology(
            binding: outputPresentationLedger.entries[outputID]?.binding, target: target,
            colorPipeline: colorPipeline(outputID: outputID))
    }

    /// Why `frame` may no longer be recorded; nil while nothing it was
    /// prepared from has moved on.
    func staleness(of frame: PreparedFrame) -> FrameGenerations.Staleness? {
        guard let driver = frameDriver else { return .device }
        return frame.generations.staleness(
            against: FrameGenerations(
                scene: adoptedRevision, lock: lockCompositionGeneration,
                topology: outputTopology(frame.outputID),
                images: driver.imageResourceRevision(outputID: frame.outputID),
                clients: driver.clientGenerations(frame.generations.clients.keys),
                device: deviceGeneration,
                history: driver.historyGeneration(output: frame.outputID)))
    }

    /// Record `prepared` into `target`, which holds the frame's content range,
    /// and submit it. Nil when nothing was submitted.
    package func recordFrame(
        _ prepared: PreparedFrame, target: GPU.FrameTarget
    ) -> RecordedFrame? {
        recordFrame(prepared, target: target, finalPassTarget: nil)?.composed.frame
    }

    /// Record `prepared` into `target` with the copies it serves, and submit
    /// it. A stale frame is discarded and leaves its copies waiting. Nil when
    /// nothing was submitted; copies the frame had taken have then failed.
    func recordFrame(
        _ prepared: PreparedFrame, target: GPU.FrameTarget,
        finalPassTarget: FinalPassHistory.Target?
    ) -> (composed: ComposedFrame, telemetry: RenderFrameTelemetry)? {
        let renderStarted = telemetryClock.now
        let outputID = prepared.outputID
        if let staleness = staleness(of: prepared) {
            Trace.plot("swift.renderer.record.stale.\(staleness)", UInt64(1))
            return nil
        }
        guard let driver = frameDriver else { return nil }
        let serial = allocateSubmissionSerial()
        let copies = takeFrameCopies(outputID, prepared.copies)
        if Trace.enabled {
            Trace.plot("swift.renderer.record.serial", serial)
            Trace.plot("swift.renderer.record.output_id", outputID)
            Trace.plot(
                "swift.renderer.record.prepared_age_ns",
                elapsedNanoseconds(prepared.preparedAt, renderStarted))
            Trace.plot(
                "swift.renderer.record.conversion",
                UInt64(prepared.convertsThroughFinalPass ? 1 : 0))
            Trace.plot("swift.renderer.record.copies", UInt64(copies.count))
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
        // A frame without them would show old content as repaired, so it
        // is dropped, and its output keeps its damage for another.
        guard submitPendingClientUploads(for: prepared.plan.resourceSummary.clientSurfaceIDs)
        else {
            for copy in copies { copy.completion(.failed) }
            return nil
        }
        // A warm-up still compiling (just after the context came up, before
        // anything is on screen) finishes first, so the frame finds its
        // pipelines rather than compiling them one by one.
        finishPipelineWarmup()
        let pipelinesBefore = unsafe driver.context.onDemandPipelineCount()
        var recordedCopies: [RecordedFrameCopy] = []
        var copiedDamage: [FrameCopyRegion]?
        func failCopies() {
            // Nothing was submitted, so nothing reads the copies' surfaces.
            if recordedCopies.isEmpty {
                for copy in copies { copy.completion(.failed) }
            }
            for copy in recordedCopies { copy.completion(.failed) }
        }
        guard
            var encoded = unsafe driver.encode(
                prepared, into: surface,
                resolver: RenderCoreFrameResourceResolver(owner: self, lease: prepared.lease),
                finalPassTarget: finalPassTarget,
                copying: copies.isEmpty
                    ? nil
                    : { composed, damage in
                        copiedDamage = damage
                        // After a scanned-out frame, the composition's
                        // damage does not say what changed.
                        let shown = FrameCopySource(
                            frame: self.shownFrame(outputID: outputID) &+ 1,
                            changed: self.directFrames[outputID] == nil ? damage : nil)
                        recordedCopies = unsafe self.drawFrameCopies(
                            copies, from: composed, showing: shown, driver: driver)
                    })
        else {
            failCopies()
            return nil
        }
        let submission = unsafe driver.submit(&encoded) { recording, acquiredSurfaceIDs in
            unsafe gpu.submit(
                recording, into: target, surface: surface,
                waitingOnClientSurfaces: acquiredSurfaceIDs, submissionSerial: serial)
        }
        let referenced: [UInt64: ContinuousClock.Instant] =
            encoded.referencedSurfaceIDs.reduce(into: [:]) {
                if let instant = clientCommitInstants[$1] { $0[$1] = instant }
            }
        var telemetry = telemetry(
            of: prepared, encoded: encoded, serial: serial,
            commitAges: encoded.referencedSurfaceIDs.compactMap { referenced[$0] }.map {
                elapsedNanoseconds($0, renderStarted)
            })
        telemetry.targetWrapNs = targetWrapNs
        telemetry.compiledPipelines =
            unsafe driver.context.onDemandPipelineCount() &- pipelinesBefore
        if telemetry.compiledPipelines > 0 {
            // Each is a compile the frame waited on: a draw the renderer's
            // precompiled set does not cover.
            for label in unsafe driver.context.takeOnDemandPipelineLabels() {
                NucleusLogger(subsystem: "renderer").warning(
                    "output \(outputID) frame \(serial) compiled a pipeline: \(String(label))")
            }
        }
        guard acceptGraphiteSubmission(submission) else {
            failCopies()
            return nil
        }
        lastSubmittedSerial = serial
        // What each texture held when the recording read it. An upload still
        // waiting, or refused, leaves a surface's earlier content there.
        let contributions = encoded.contributions.map { contribution in
            var contribution = contribution
            contribution.content = clientContents[contribution.clientSurfaceID]
            return contribution
        }
        let composed = ComposedFrame(
            frame: RecordedFrame(
                offer: FrameOffer(
                    outputID: outputID, serial: serial, revision: prepared.generations.scene),
                contributions: contributions,
                acquiredClientSurfaceIDs: encoded.acquiredSurfaceIDs,
                changed: encoded.changed, written: encoded.written),
            copies: trackFrameCopies(recordedCopies, serial: serial),
            damage: copiedDamage, referencedCommitInstants: referenced)
        return (composed, telemetry)
    }

    /// What drawing `prepared` took and did. `commitAges` are how long ago
    /// each client surface it sampled was committed.
    private func telemetry(
        of prepared: PreparedFrame, encoded: borrowing EncodedFrame, serial: UInt64,
        commitAges: [UInt64]
    ) -> RenderFrameTelemetry {
        let composition = prepared.composition
        var telemetry = RenderFrameTelemetry()
        telemetry.outputID = prepared.outputID
        telemetry.frameSerial = serial
        telemetry.operationCount = UInt64(prepared.plan.ops.count)
        telemetry.referencedSurfaceCount = UInt64(encoded.referencedSurfaceIDs.count)
        telemetry.drawnOperationCount = UInt64(composition.drawnOperationCount)
        telemetry.passCount = UInt64(composition.passes.count + encoded.graph.passes.count)
        telemetry.intermediateBytes =
            (composition.intermediatePixelCount + encoded.graph.intermediatePixelCount)
            * (prepared.compositionRange == .extended ? 8 : 4)
        for producer in composition.producers {
            switch producer {
            case .paint: telemetry.paintRequestCount += 1
            case .shadow: telemetry.shadowMaterialCount += 1
            }
        }
        telemetry.uniqueTextureCount =
            UInt64(composition.imports.count) + telemetry.paintRequestCount
        telemetry.backdropBlurRegionCount = UInt64(encoded.backdropDraws)
        telemetry.changedSurfaceCount = UInt64(commitAges.count)
        telemetry.damageRectCount = UInt64(prepared.damage.repair.rectangleCount)
        telemetry.damagePixelCount = prepared.damagePixelCount
        telemetry.fullDamage = prepared.damage.full
        if let work = frameDriver?.takeProducerWorkStats() {
            telemetry.paintRepaintCount = work.paintRepaint
            telemetry.partialPaintRepaintCount = work.paintPartialRepaint
            telemetry.fullPaintRepaintCount = work.paintFullRepaint
            telemetry.shadowRepaintCount = work.shadowRepaint
            telemetry.producerDrawCount = work.drawQuad
            telemetry.producerTexturePassCount = work.texturePass
            telemetry.producerInvalidationCount = work.invalidate
        }
        Trace.plot("swift.nucleus.renderer.paint_repaints", telemetry.paintRepaintCount)
        Trace.plot(
            "swift.nucleus.renderer.paint_partial_repaints", telemetry.partialPaintRepaintCount)
        Trace.plot("swift.nucleus.renderer.paint_full_repaints", telemetry.fullPaintRepaintCount)
        Trace.plot("swift.nucleus.renderer.shadow_repaints", telemetry.shadowRepaintCount)
        Trace.plot("swift.nucleus.renderer.producer_draws", telemetry.producerDrawCount)
        Trace.plot("swift.nucleus.renderer.texture_passes", telemetry.producerTexturePassCount)
        Trace.plot(
            "swift.nucleus.renderer.producer_invalidations", telemetry.producerInvalidationCount)
        Trace.plot("swift.nucleus.renderer.damage_regions", telemetry.damageRectCount)
        Trace.plot("swift.nucleus.renderer.damage_pixels", telemetry.damagePixelCount)
        telemetry.clientCommitToRenderNs = commitAges
        telemetry.oldestCommitToRenderNs = commitAges.max() ?? 0
        telemetry.treeSnapshotNs = prepared.publicationNs
        telemetry.timings = encoded.timings
        return telemetry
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
                wantsPresent: backend.wantsPresent(outputID) || backend.samplesAnimation(outputID)
                    || hasPendingFrameCopies(outputID),
                needsInitialFrame: outputsNeedingInitialFrame.contains(outputID))
        else { return report(.unchanged) }
        // Direct scanout: if a fullscreen client buffer can go straight onto the
        // primary plane, present it with no composition and skip the record pass.
        // Any miss falls through to compositing this output normally.
        if publication.scene.lockComposition == nil, let scanout {
            let offer = FrameOffer(
                outputID: outputID, serial: allocateSubmissionSerial(),
                revision: publication.scene.revision)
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
        guard
            let prepared = prepareFrame(
                outputID: outputID, adopted: publication,
                forceFullDamage: invalidation.forceFullDamage,
                cursor: backend.cursorComposition(outputID),
                displayConverts: {
                    backend.convertsComposition(outputID, contentRange: $0)
                })
        else { return report(.failed(.planning)) }
        // A revision that changed nothing this output shows (another
        // output's window drew) presents nothing here: the output keeps
        // its own pace. A present the backend asked for still happens.
        if !forced, !outputsNeedingInitialFrame.contains(outputID),
            !backend.wantsPresent(outputID),
            prepared.drawsNothingNew
        {
            frameDriver?.adoptUnchangedFrame(prepared)
            // The copies that asked for a frame show what the output
            // already shows; those waiting for a change keep waiting.
            let taken = takeFrameCopies(outputID, prepared.copies) { !$0.waitsForChange }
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
        // The backend prepares a target that holds the frame's colors
        // before acquiring it, so no frame presents clipped.
        backend.prepareTarget(outputID, contentRange: prepared.contentRange)
        let acquireStarted = telemetryClock.now
        guard let target = backend.acquireTarget(outputID) else {
            return report(.failed(.acquisition))
        }
        outputAcquisitionCount &+= 1
        Trace.plot("swift.nucleus.renderer.output_acquisitions", outputAcquisitionCount)
        let recordStarted = telemetryClock.now
        guard
            let recorded = recordFrame(
                prepared, target: target,
                finalPassTarget: backend.finalPassTarget(outputID))
        else {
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
        backend.prepareSurfaceHints(prepared)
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
