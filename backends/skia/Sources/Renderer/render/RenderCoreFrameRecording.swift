package import FrameExecution
internal import FramePlanning
import NucleusDiagnostics
internal import NucleusGraphics
internal import NucleusRendering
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
        if scene.lockGeneration != lockCompositionGeneration {
            frameDriver?.retainedGroup.discard()
        }
        lockComposition = scene.lockComposition
        lockCompositionGeneration = scene.lockGeneration
        outputPresentationLedger.publish(scene)
        for id in scene.changed {
            guard let layer = scene.tree.get(id) else {
                frameDriver?.producer.evict(layerId: id)
                for output in frameClaims.keys {
                    frameClaims[output]?.droppedLayers.insert(id)
                }
                continue
            }
            if layer.model.visualStyle?.shadow == nil {
                frameDriver?.producer.evictShadows(layerId: id)
                for output in frameClaims.keys {
                    frameClaims[output]?.droppedShadows.insert(id)
                }
            }
        }
    }

    /// Record `prepared` into `target`, which holds the frame's content range,
    /// and submit it, for no display: its output still lacks what the frame
    /// shows. Nil when nothing was submitted.
    package func recordFrame(
        _ prepared: PreparedFrame, target: GPU.FrameTarget
    ) -> RecordedFrame? {
        defer { releaseClaim(outputID: prepared.outputID) }
        return recordFrame(prepared, target: target, finalPassTarget: nil)?.composed.frame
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
            Trace.plot("swift.renderer.record.context", unsafe context.contextID())
            Trace.plot("swift.renderer.record.serial", serial)
            Trace.plot("swift.renderer.record.output_id", outputID)
            Trace.plot(
                "swift.renderer.record.prepared_age_ns",
                elapsedNanoseconds(prepared.preparedAt, renderStarted))
            Trace.plot(
                "swift.renderer.record.conversion",
                UInt64(prepared.convertsThroughFinalPass ? 1 : 0))
            Trace.plot("swift.renderer.record.direct", UInt64(prepared.isDirect ? 1 : 0))
            Trace.plot("swift.renderer.record.copies", UInt64(copies.count))
        }

        // Wrap a TRANSIENT surface over the borrowed image, render into it, and let
        // it drop at the end of this scope. No long-lived surface outlives the image.
        let phaseStarted = telemetryClock.now
        // The GPU refuses a target that cannot honour its submission contract
        // before anything is recorded, so a DRM target without its exportable
        // signal never degrades into an ordinary or CPU-synchronous submit.
        func failCopies() { for copy in copies { copy.report.send(.failed) } }
        guard let surface = unsafe gpu.makeSurface(for: target, recorder: driver.recorder),
            unsafe surface.isValid()
        else {
            failCopies()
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
            failCopies()
            return nil
        }
        // A warm-up still compiling (just after the context came up, before
        // anything is on screen) finishes first, so the frame finds its
        // pipelines rather than compiling them one by one.
        finishPipelineWarmup()
        let pipelinesBefore = unsafe driver.context.onDemandPipelineCount()
        // The copies' destinations are made first, so that what the frame draws
        // is settled before any of it is.
        var damage: [FrameCopyRegion]?
        if !copies.isEmpty, !prepared.damage.full {
            damage = prepared.damage.presented.rectangles.map {
                FrameCopyRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
            }
        }
        // After a scanned-out frame, the composition's damage does not say
        // what changed.
        let shown = FrameCopySource(
            frame: shownFrame(outputID: outputID) &+ 1,
            changed: directFrames[outputID] == nil ? damage : nil)
        let ready = readyFrameCopies(
            copies, from: prepared.composition.output, showing: shown, driver: driver)
        guard
            var encoded = unsafe driver.encode(
                prepared, into: surface,
                resolver: RenderCoreFrameResourceResolver(owner: self, lease: prepared.lease),
                finalPassTarget: finalPassTarget, copies: ready.map(\.target))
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
        // A refused submission can replace the renderer, which withdraws every
        // frame. This one failed before that.
        if !submission.isOk() { endAttempt(outputID: outputID, .failed(.recording)) }
        guard acceptGraphiteSubmission(submission) else {
            failCopies()
            return nil
        }
        lastSubmittedSerial = serial
        let identity = SubmissionIdentity(context: unsafe context.contextID(), serial: serial)
        frames.submit(frameClaims[outputID]?.attempt, as: identity)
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
                submission: identity, contributions: contributions,
                acquiredClientSurfaceIDs: encoded.acquiredSurfaceIDs,
                changed: encoded.changed, written: encoded.written, cover: prepared.cover),
            copies: trackFrameCopies(ready, failed: encoded.failedCopies, serial: serial),
            damage: damage, referencedCommitInstants: referenced)
        return (composed, telemetry)
    }

    /// What drawing `prepared` took and did. `commitAges` are how long ago
    /// each client surface it sampled was committed.
    private func telemetry(
        of prepared: PreparedFrame, encoded: borrowing EncodedFrame, serial: UInt64,
        commitAges: [UInt64]
    ) -> RenderFrameTelemetry {
        let composition = encoded.scene.composition
        let graph = encoded.graph
        var telemetry = RenderFrameTelemetry()
        telemetry.outputID = prepared.outputID
        telemetry.frameSerial = serial
        telemetry.operationCount = UInt64(prepared.plan.ops.count)
        telemetry.referencedSurfaceCount = UInt64(encoded.referencedSurfaceIDs.count)
        let prefix = encoded.scene.group?.materialize
        telemetry.drawnOperationCount = UInt64(
            composition.drawnOperationCount + (prefix?.drawnOperationCount ?? 0))
        if Trace.enabled {
            telemetry.contextID = unsafe context.contextID()
            telemetry.attachments = encoded.attachments
            let coverage = composition.coverage
            let extra = prefix?.coverage
            telemetry.clearPixels = coverage.clear + (extra?.clear ?? 0)
            telemetry.drawPixels = coverage.draw + (extra?.draw ?? 0)
            telemetry.skippedDrawPixels = coverage.skipped + (extra?.skipped ?? 0)
        }
        if let group = encoded.scene.group {
            telemetry.groupReadPixels = group.read.pixelCount
            telemetry.groupWritePixels = group.write.pixelCount
            telemetry.groupBytes =
                composition.output.pixelCount * prepared.compositionRange.bytesPerPixel
        }
        telemetry.passCount = UInt64(graph.passes.count)
        telemetry.intermediateBytes = graph.intermediateBytes
        for producer in graph.producers {
            switch producer {
            case .paint: telemetry.paintRequestCount += 1
            case .shadow: telemetry.shadowMaterialCount += 1
            }
        }
        telemetry.uniqueTextureCount = UInt64(graph.imports.count) + telemetry.paintRequestCount
        telemetry.backdropBlurRegionCount = UInt64(encoded.backdropDraws)
        telemetry.changedSurfaceCount = UInt64(commitAges.count)
        telemetry.damageRectCount = UInt64(prepared.damage.repair.rectangleCount)
        telemetry.damagePixelCount = prepared.damagePixelCount
        telemetry.fullDamage = prepared.damage.full
        if let work = frameDriver?.takeProducerWorkStats() {
            telemetry.paintRepaintCount = work.paintRepaint
            telemetry.partialPaintRepaintCount = work.paintPartialRepaint
            telemetry.fullPaintRepaintCount = work.paintFullRepaint
            telemetry.paintInPlaceCount = work.paintInPlace
            telemetry.shadowRepaintCount = work.shadowRepaint
            telemetry.producerDrawCount = work.drawQuad
            telemetry.producerTexturePassCount = work.texturePass
            telemetry.producerInvalidationCount = work.invalidate
        }
        Trace.plot("swift.nucleus.renderer.paint_repaints", telemetry.paintRepaintCount)
        Trace.plot(
            "swift.nucleus.renderer.paint_partial_repaints", telemetry.partialPaintRepaintCount)
        Trace.plot("swift.nucleus.renderer.paint_full_repaints", telemetry.fullPaintRepaintCount)
        Trace.plot("swift.nucleus.renderer.paints_in_place", telemetry.paintInPlaceCount)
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
            scanout: directScanout(over: backend), report: report)
    }

    /// The client surface a presenter took for an offer, its buffer, and
    /// whether the display has accepted it.
    private typealias DirectScanout = (
        clientSurfaceID: UInt64, source: ScanoutSource?, answer: PresentationAnswer
    )

    private func directScanout(
        over backend: some DirectScanoutPresenter
    ) -> (FrameOffer) -> DirectScanout? where GPU: ScanoutImageExchange {
        { [gpu] offer in
            switch backend.tryDirectScanout(offer) {
            case .compose: nil
            case .accepted(let id): (id, gpu.scanoutSource(forClientSurface: id), .accepted)
            case .pending(let id): (id, gpu.scanoutSource(forClientSurface: id), .pending)
            }
        }
    }

    private func renderOutputs<Backend: PresentationBackend>(
        backend: Backend, outputs: [UInt64]?, adopted publication: ScenePublication,
        scanout: ((FrameOffer) -> DirectScanout?)?, report: (OutputFrameReport) -> Void
    ) -> Bool where Backend.DrawingTarget == GPU.FrameTarget {
        let outputIDs = outputs ?? backend.presentableOutputIDs()
        guard beginPass() else {
            for id in outputIDs { report(unavailable(id, adopted: publication)) }
            return false
        }
        var any = false
        for outputID in outputIDs {
            let start = startOutput(
                outputID, backend: backend, adopted: publication, scanout: scanout)
            let frame: OutputFrameReport =
                switch start {
                case .reported(let frame): frame
                case .claimed(let claim):
                    // Prepared here at once, it finds everything as the claim
                    // did.
                    completeOutput(claim.draft(), of: claim, backend: backend)
                        ?? OutputFrameReport(outputID: outputID, outcome: .failed(.planning))
                }
            if frame.outcome == .submitted { any = true }
            report(frame)
        }
        endPass(backend, presented: any)
        return any
    }

    /// An attempt at `outputID`'s frame of `publication` that found no
    /// renderer to draw with.
    private func unavailable(
        _ outputID: UInt64, adopted publication: ScenePublication
    ) -> OutputFrameReport {
        frames.end(
            frames.start(output: outputID, revision: publication.scene.revision),
            .failed(.unavailable))
        return OutputFrameReport(outputID: outputID, outcome: .failed(.unavailable))
    }

    /// Take what came in since the last pass. False while there is no
    /// renderer to draw with.
    private func beginPass() -> Bool {
        // A wait or a transfer can find the device lost between frames.
        if gpu.isDeviceLost { loseDevice() }
        guard frameDriver != nil else { return false }
        // Client request dispatch only copies/converts SHM. `recordFrame`
        // materializes the latest generation after a composited target exists;
        // direct-scanout-only passes leave the CPU queue coalescing.
        frameDriver?.drainDecodedImages()
        return true
    }

    private func endPass(_ backend: some PresentationBackend, presented: Bool) {
        if presented { backend.didPresentFrame() }
        if !backend.defersGpuResourceRetirement { releaseRetiredGpuResources() }
    }

    /// Start `outputID`'s next frame of the adopted `publication`, which the
    /// caller has prepared elsewhere: `FrameClaim.draft` runs on any thread,
    /// and `completeFrame` takes what it made. `scansOut` offers a client's
    /// buffer first where one may fill the output. `isWhole` draws all of the
    /// frame, for one whose clients may hold newer content than its scene
    /// knows.
    package func startFrame<Backend: DirectScanoutPresenter>(
        _ outputID: UInt64, backend: Backend, adopted publication: ScenePublication,
        scansOut: Bool, isWhole: Bool = false
    ) -> FrameStart where Backend.DrawingTarget == GPU.FrameTarget, GPU: ScanoutImageExchange {
        guard beginPass() else { return .reported(unavailable(outputID, adopted: publication)) }
        let start = startOutput(
            outputID, backend: backend, adopted: publication,
            scanout: scansOut ? directScanout(over: backend) : nil, isWhole: isWhole)
        if case .reported(let report) = start {
            endPass(backend, presented: report.outcome == .submitted)
        }
        return start
    }

    /// Record the frame `claim` was given for, prepared as `draft`, and hand
    /// it to its display. Nil when the frame came to nothing because what it
    /// was prepared from moved on: its output starts another.
    package func completeFrame<Backend: PresentationBackend>(
        _ draft: FrameDraft, of claim: FrameClaim, backend: Backend
    ) -> OutputFrameReport? where Backend.DrawingTarget == GPU.FrameTarget {
        guard beginPass() else { return nil }
        let report = completeOutput(draft, of: claim, backend: backend)
        endPass(backend, presented: report?.outcome == .submitted)
        return report
    }

    /// Decide what `outputID` shows next: nothing new, a client's buffer, or a
    /// frame that has yet to be prepared.
    private func startOutput<Backend: PresentationBackend>(
        _ outputID: UInt64, backend: Backend, adopted publication: ScenePublication,
        scanout: ((FrameOffer) -> DirectScanout?)?, isWhole: Bool = false
    ) -> FrameStart where Backend.DrawingTarget == GPU.FrameTarget {
        let attempt = frames.start(output: outputID, revision: publication.scene.revision)
        func report(_ outcome: OutputRenderOutcome, _ ending: FrameEnding) -> FrameStart {
            frames.end(attempt, ending)
            return .reported(OutputFrameReport(outputID: outputID, outcome: outcome))
        }
        guard let binding = outputPresentationLedger.entries[outputID]?.binding,
            !hasOfferedFrame(outputID: outputID), frameClaims[outputID] == nil,
            backend.isReadyToPresent(outputID)
        else { return report(.blocked, .blocked) }
        // What changed since, and who may be seen, is known for the scene
        // adopted last alone.
        guard publication.scene.revision == adoptedRevision,
            publication.scene.lockGeneration == lockCompositionGeneration
        else { return report(.failed(.planning), .failed(.planning)) }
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
        else { return report(.unchanged, .unchanged) }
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
                    offer, binding: binding, attempt: attempt,
                    direct: unsafe DirectFrame(
                        clientSurfaceID: taken.clientSurfaceID, image: image,
                        source: taken.source),
                    publication: publication, resourceGeneration: resourceGeneration)
                return .reported(answered(offer, taken.answer, telemetry: nil))
            }
        }
        guard
            let claim = claimFrame(
                outputID: outputID, adopted: publication,
                forceFullDamage: invalidation.forceFullDamage || isWhole, isForced: forced,
                scansOut: scanout != nil, cursor: backend.cursorComposition(outputID),
                attempt: attempt)
        else { return report(.failed(.planning), .failed(.planning)) }
        return .claimed(claim)
    }

    /// See `completeFrame`.
    private func completeOutput<Backend: PresentationBackend>(
        _ draft: FrameDraft, of claim: FrameClaim, backend: Backend
    ) -> OutputFrameReport? where Backend.DrawingTarget == GPU.FrameTarget {
        let outputID = claim.outputID
        func failed(_ failure: OutputRenderOutcome.Failure) -> OutputFrameReport {
            endAttempt(outputID: outputID, .failed(failure))
            return OutputFrameReport(outputID: outputID, outcome: .failed(failure))
        }
        /// The output already shows what the claim was for.
        func settleUnchanged() {
            endAttempt(outputID: outputID, .unchanged)
            outputPresentationLedger.settle(
                endClaim(outputID: outputID)?.binding, accepted: true)
            finishPresentedRevision()
        }
        guard frameClaims[outputID]?.id == claim.id else { return nil }
        // Whatever ends the frame before it is offered leaves its damage.
        defer { if frameClaims[outputID]?.id == claim.id { releaseClaim(outputID: outputID) } }
        guard
            var prepared = finishFrame(
                draft, of: claim,
                displayConverts: { backend.convertsComposition(outputID, contentRange: $0) },
                targetHolds: { backend.holdsComposition(outputID, contentRange: $0) })
        else { return nil }
        // A revision that changed nothing this output shows (another
        // output's window drew) presents nothing here: the output keeps
        // its own pace. A present the backend asked for still happens.
        if !claim.isForced, !backend.wantsPresent(outputID), prepared.drawsNothingNew {
            frameDriver?.adoptUnchangedFrame(prepared)
            // The copies that asked for a frame show what the output
            // already shows; those waiting for a change keep waiting.
            let taken = takeFrameCopies(outputID, prepared.copies) { !$0.waitsForChange }
            copyShownFrame(taken, outputID: outputID)
            settleUnchanged()
            return OutputFrameReport(
                outputID: outputID, outcome: .unchanged,
                copies: TakenFrameCopies(
                    ids: taken.map(\.id), frame: shownFrame(outputID: outputID), damage: nil))
        }
        if claim.scansOut, prepared.copies.isEmpty, prepared.cursor.image == nil,
            let cover = prepared.plan.clientCover, backend.showsCovered(cover, outputID: outputID)
        {
            // Nothing drawn before counts for a frame that must be whole.
            let mustDraw = claim.isForced || claim.request.frame.fullDamage
            let kept =
                mustDraw ? nil : directFrames[outputID]?.cover?.damage(to: prepared, under: cover)
            if let kept, !backend.wantsPresent(outputID), kept.presented.isEmpty {
                settleUnchanged()
                return OutputFrameReport(outputID: outputID, outcome: .unchanged)
            }
            if kept != nil || cover.area == nil {
                let offer = FrameOffer(
                    outputID: outputID, serial: allocateSubmissionSerial(),
                    revision: prepared.generations.scene)
                beginOffer(offer, composed: nil, cover: ShownCover(cover, of: prepared))
                let contributions = prepared.plan.clientDraws.map {
                    var contribution = $0.view
                    contribution.path = .retained
                    contribution.content = clientContents[contribution.clientSurfaceID]
                    return contribution
                }
                return answered(
                    offer,
                    backend.presentCovered(offer, cover: cover, contributions: contributions),
                    telemetry: nil)
            }
            prepared = prepared.drawing(cover)
        }
        // The backend prepares a target that holds the frame's colors
        // before acquiring it, so no frame presents clipped.
        backend.prepareTarget(outputID, contentRange: prepared.contentRange)
        let acquireStarted = telemetryClock.now
        guard let target = backend.acquireTarget(outputID) else { return failed(.acquisition) }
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
            return failed(.recording)
        }
        let finalizeStarted = telemetryClock.now
        var telemetry = recorded.telemetry
        telemetry.acquireTargetNs = elapsedNanoseconds(acquireStarted, recordStarted)
        telemetry.recordNs = elapsedNanoseconds(recordStarted, finalizeStarted)
        let frame = recorded.composed.frame
        beginOffer(
            frame.offer, composed: recorded.composed,
            cover: prepared.cover.map { ShownCover($0, of: prepared) })
        backend.prepareSurfaceHints(prepared)
        let finalized = backend.didSubmitTarget(frame)
        let offered = telemetryClock.now
        telemetry.backendFinalizeNs = elapsedNanoseconds(finalizeStarted, offered)
        telemetry.recordToOfferNs = elapsedNanoseconds(recordStarted, offered)
        // Written once the frame went to its display, or failed to, so the
        // trace never holds it back.
        defer { if Trace.enabled { telemetry.trace(uploads: clientUploadStats) } }
        guard finalized else {
            settle(frame.offer, as: .failed(.finalization))
            backend.discardAcquiredTarget(outputID)
            return OutputFrameReport(outputID: outputID, outcome: .failed(.finalization))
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
