package import FrameExecution
import BitmeadowDiagnostics
internal import BitmeadowGraphics
package import BitmeadowPresentation
internal import BitmeadowRendering
package import RenderModel
import SkiaGraphiteBridge
import Tracy

package struct SceneCompilation {
    var layers: UInt64 = 0
    var paintLookups: UInt64 = 0
    var nanoseconds: UInt64 = 0
}

extension RenderFrameTelemetry {
    package func windowWork(
        from before: SceneCompilation, to after: SceneCompilation,
        probe: WindowFrameProbe, rendering: UInt64, reported: UInt64
    ) -> WindowFrameProbe.Work {
        var work = WindowFrameProbe.Work()
        work.queued = probe.queued
        work.received = probe.received
        work.rendering = rendering
        work.reported = reported
        work.acquireNs = acquireTargetNs
        work.recordNs = recordNs
        work.finalizeNs = backendFinalizeNs
        work.sceneNs = probe.sceneNs
        work.compiled = after.layers &- before.layers
        work.compileNs = after.nanoseconds &- before.nanoseconds
        work.paintLookups = after.paintLookups &- before.paintLookups
        work.planned = operationCount
        work.reusedPlan = planning.reused
        work.visited = UInt64(planning.visited)
        work.lowered = UInt64(planning.lowered)
        work.copied = UInt64(planning.copied)
        work.rebound = UInt64(planning.rebound)
        work.coverage = UInt64(planning.coverageChecks)
        work.lookups = UInt64(resourceLookups)
        work.compared = UInt64(damageComparisons)
        work.candidates = UInt64(repairCandidates)
        work.drawn = drawnOperationCount
        work.painted = paintRepaintCount
        work.glyphs = glyphCount
        work.glyphMisses = glyphMissCount
        work.damagePixels = damagePixelCount
        work.targetPixels = targetPixelCount
        work.directTarget = directTarget
        work.passes = passCount
        work.backdropRegions = backdropBlurRegionCount
        work.materialReadPixels = materialReadPixels
        work.planNs = timings.planNs
        work.damageNs = timings.damageNs
        work.accumulatorNs = timings.accumulatorNs
        work.resolveNs = timings.resolveNs
        work.paintingNs = timings.paintingNs
        work.snapNs = timings.frameSnapNs
        work.compositeNs = timings.compositeNs
        work.submitNs = timings.submitNs
        return work
    }
}

extension RenderCore {
    /// The scene had no room for a publication and no release is on its way.
    /// A disposable baseline must never hold the credit needed for its own
    /// replacement.
    package func releaseSceneBaseline() { scene = CompiledScene() }

    /// Take `publication` as what frames show from now on; see
    /// `FrameAdmission.adopt`. Every publication reaches the renderer.
    package func adopt(_ publication: ScenePublication) {
        scene.adopt(publication.scene)
        let lock = admission.lockGeneration
        evict(admission.adopt(publication.scene))
        if admission.lockGeneration != lock { composer?.kept.discardRetained() }
    }

    /// Record `prepared` into `target`, which holds the frame's content range,
    /// and submit it, for no display: its output still lacks what the frame
    /// shows. Nil when nothing was submitted.
    package func recordFrame(
        _ prepared: PreparedFrame, target: GPU.FrameTarget
    ) -> RecordedFrame? {
        defer { releaseClaim(outputID: prepared.outputID) }
        guard
            case .submitted(let composed, _) = recordFrame(
                prepared, target: target, finalPassTarget: nil)
        else { return nil }
        return composed.frame
    }

    /// What recording a frame came to.
    private enum Recording {
        case submitted(ComposedFrame, RenderFrameTelemetry)
        /// Nothing was submitted, and the copies the frame had taken failed.
        case failed(OutputRenderOutcome.Failure)
    }

    /// Record `prepared` into `target` with the copies it serves, and submit
    /// it. A stale frame is discarded and leaves its copies waiting.
    private func recordFrame(
        _ prepared: PreparedFrame, target: GPU.FrameTarget,
        finalPassTarget: FinalPassHistory.Target?
    ) -> Recording {
        let renderStarted = telemetryClock.now
        let outputID = prepared.outputID
        if let staleness = admission.staleness(of: prepared, holding: frameDriver) {
            Trace.plot("swift.renderer.record.stale.\(staleness)", UInt64(1))
            return .failed(.recording)
        }
        guard let driver = frameDriver, let composer else { return .failed(.recording) }
        let copies = takeFrameCopies(outputID, prepared.copies)
        if Trace.enabled {
            Trace.plot("swift.renderer.record.context", unsafe context.contextID())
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

        func failCopies() { for copy in copies { copy.report.send(.failed) } }
        // The transfers of staged client images go to the queue ahead of the
        // frame, so the GPU copies them while the frame records.
        // A frame without them would show old content as repaired, so it
        // is dropped, and its output keeps its damage for another.
        guard submitPendingClientUploads(for: prepared.plan.resourceSummary.clientSurfaceIDs)
        else {
            failCopies()
            return .failed(.recording)
        }
        // A warm-up still compiling (just after the context came up, before
        // anything is on screen) finishes first, so the frame finds its
        // pipelines rather than compiling them one by one.
        finishPipelineWarmup()
        let pipelinesBefore = unsafe driver.context.onDemandPipelineCount()
        // The copies' destinations are made first, so that what the frame draws
        // is settled before any of it is.
        var damage: [FrameCopyRegion]?
        var ready: [ReadyFrameCopy<GPU.FrameTarget>] = []
        if !copies.isEmpty {
            if !prepared.damage.full {
                damage = prepared.damage.presented.rectangles.map {
                    FrameCopyRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                }
            }
            let shown = FrameCopySource(
                frame: admission.shownFrame(outputID: outputID) &+ 1,
                changed: admission.changesOfNextFrame(outputID: outputID, damage))
            ready = readyFrameCopies(copies, from: prepared.composition.output, showing: shown)
        }
        let drawn: DrawnFrame
        let serial: UInt64
        switch compose(
            prepared, into: target, finalPassTarget: finalPassTarget,
            copies: ready.map { $0.composed }, with: composer)
        {
        case .submitted(let frame, let number): (drawn, serial) = (frame, number)
        case .failed(let failure):
            failCopies()
            return .failed(failure)
        }
        let commits = admission.commits(of: drawn.clients.sampled)
        var telemetry = telemetry(
            of: prepared, drawn: drawn, serial: serial,
            commitAges: drawn.clients.sampled.compactMap { commits[$0] }.map {
                elapsedNanoseconds($0, renderStarted)
            })
        // Each is a compile the frame waited on: a draw that neither
        // precompiled set covers.
        let compiled = unsafe driver.context.onDemandPipelineCount() &- pipelinesBefore
        telemetry.compiledPipelines = compiled + UInt64(drawn.compiledPipelines.count)
        if telemetry.compiledPipelines > 0 {
            var labels = drawn.compiledPipelines
            if compiled > 0 {
                labels += unsafe driver.context.takeOnDemandPipelineLabels().map { String($0) }
            }
            for label in labels {
                BitmeadowLogger(subsystem: "renderer").warning(
                    "output \(outputID) frame \(serial) compiled a pipeline: \(label)")
            }
        }
        let identity = SubmissionIdentity(context: unsafe context.contextID(), serial: serial)
        admission.noteSubmission(outputID: outputID, as: identity)
        // What each texture held when the recording read it. An upload still
        // waiting, or refused, leaves a surface's earlier content there.
        let contributions = drawn.clients.contributions.map { contribution in
            var contribution = contribution
            contribution.content = clientContents[contribution.clientSurfaceID]
            return contribution
        }
        let composed = ComposedFrame(
            frame: RecordedFrame(
                offer: FrameOffer(
                    outputID: outputID, serial: serial, revision: prepared.generations.scene),
                submission: identity, contributions: contributions,
                acquiredClientSurfaceIDs: drawn.clients.acquired,
                changed: prepared.damage.full ? nil : prepared.damage.presented,
                written: drawn.written, cover: prepared.cover),
            copies: trackFrameCopies(ready, drawn: drawn.copies, serial: serial),
            damage: damage, commits: commits)
        return .submitted(composed, telemetry)
    }

    /// What drawing something came to.
    enum Submission<Drawn> {
        /// The queue took it as `serial`.
        case submitted(Drawn, serial: UInt64)
        /// Nobody was given anything. The renderer can be another by now.
        case failed(OutputRenderOutcome.Failure)
    }

    /// Have `composer` draw `prepared` into `target`, and `copies` of it.
    private func compose(
        _ prepared: PreparedFrame, into target: GPU.FrameTarget,
        finalPassTarget: FinalPassHistory.Target?, copies: [ComposerCopy<GPU.FrameTarget>],
        with composer: any FrameComposer<GPU.FrameTarget>
    ) -> Submission<DrawnFrame> {
        let outputID = prepared.outputID
        return submit("output \(outputID)") { serial throws(ComposerFailure) in
            Trace.plot("swift.renderer.record.serial", serial)
            return try composer.render(
                prepared, as: serial, into: target, history: finalPassTarget, copies: copies,
                showing: RenderCoreComposerSource(owner: self, lease: prepared.lease))
        } refused: {
            // The renderer that replaces this one withdraws every frame. This
            // one failed before that.
            admission.endAttempt(outputID: outputID, .failed(.recording))
        }
    }

    /// Have the composer `draw` something, which `what` names in a log, under a
    /// serial of its own. A failure can cost the core its renderer or its
    /// device, and `refused` hears of one that does before that.
    func submit<Drawn>(
        _ what: @autoclosure () -> String,
        _ draw: (_ serial: UInt64) throws(ComposerFailure) -> Drawn, refused: () -> Void = {}
    ) -> Submission<Drawn> {
        let serial = submissions.allocate()
        do throws(ComposerFailure) {
            let drawn = try draw(serial)
            submissions.submitted(serial, at: telemetryClock.now)
            return .submitted(drawn, serial: serial)
        } catch {
            if error.isPainted { submissions.submitted(serial, at: telemetryClock.now) }
            let isLost = gpu.isDeviceLost
            switch error.reason {
            case .exhausted where !isLost && error.isContextUsable: return .failed(.exhausted)
            case .exhausted, .outdated: break
            case .unsupported(let content):
                BitmeadowLogger(subsystem: "renderer").error(
                    "\(what()): the composer cannot draw \(content)")
            case .device(let failure):
                BitmeadowLogger(subsystem: "renderer").error(
                    "\(what()): the composer failed: \(failure)")
            }
            guard isLost || !error.isContextUsable else { return .failed(.recording) }
            refused()
            if isLost { loseDevice() } else { _ = recreateGraphiteRenderer() }
            return .failed(.recording)
        }
    }

    /// What drawing `prepared` took and did. `commitAges` are how long ago
    /// each client surface it sampled was committed.
    private func telemetry(
        of prepared: PreparedFrame, drawn: DrawnFrame, serial: UInt64, commitAges: [UInt64]
    ) -> RenderFrameTelemetry {
        let composition = drawn.scene.composition
        let graph = drawn.graph
        var telemetry = RenderFrameTelemetry()
        telemetry.outputID = prepared.outputID
        telemetry.frameSerial = serial
        telemetry.operationCount = UInt64(prepared.plan.ops.count)
        telemetry.planning = prepared.plan.work
        telemetry.resourceLookups = prepared.content.resourceLookups
        telemetry.damageComparisons = prepared.damage.compared
        telemetry.repairCandidates = prepared.composition.candidates
        telemetry.referencedSurfaceCount = UInt64(drawn.clients.sampled.count)
        let prefix = drawn.scene.group?.materialize
        telemetry.drawnOperationCount = UInt64(
            composition.drawnOperationCount + (prefix?.drawnOperationCount ?? 0))
        if Trace.enabled {
            telemetry.contextID = unsafe context.contextID()
            telemetry.attachments = drawn.attachments
            let coverage = composition.coverage
            let extra = prefix?.coverage
            telemetry.clearPixels = coverage.clear + (extra?.clear ?? 0)
            telemetry.drawPixels = coverage.draw + (extra?.draw ?? 0)
            telemetry.skippedDrawPixels = coverage.skipped + (extra?.skipped ?? 0)
            telemetry.shadowPixels =
                composition.blurredPixelCount(in: prepared.plan)
                + (prefix?.blurredPixelCount(in: prepared.plan) ?? 0)
        }
        if let group = drawn.scene.group {
            telemetry.groupReadPixels = group.read.pixelCount
            telemetry.groupWritePixels = group.write.pixelCount
            telemetry.groupBytes =
                composition.output.pixelCount * prepared.compositionRange.bytesPerPixel
        }
        telemetry.passCount = UInt64(graph.passes.count)
        telemetry.intermediateBytes = graph.intermediateBytes
        telemetry.paintRequestCount = UInt64(graph.paintings.count)
        telemetry.uniqueTextureCount = UInt64(graph.imports.count) + telemetry.paintRequestCount
        func recordBackdrops(_ composition: FrameComposition) {
            for pass in composition.passes {
                switch pass {
                case .filter(let filter): telemetry.materialReadPixels += filter.reads.pixelCount
                case .backdrop: telemetry.backdropBlurRegionCount += 1
                default: break
                }
            }
        }
        recordBackdrops(composition)
        if let prefix { recordBackdrops(prefix) }
        telemetry.changedSurfaceCount = UInt64(commitAges.count)
        telemetry.damageRectCount = UInt64(prepared.damage.repair.rectangleCount)
        telemetry.damagePixelCount = prepared.damagePixelCount
        telemetry.targetPixelCount = drawn.written?.pixelCount ?? composition.output.pixelCount
        telemetry.directTarget = prepared.isDirect
        telemetry.fullDamage = prepared.damage.full
        if let work = composer?.kept.takePaintWork() {
            telemetry.paintRepaintCount = work.paintings
            telemetry.glyphCount = work.glyphs
            telemetry.glyphMissCount = work.glyphMisses
            telemetry.partialPaintRepaintCount = work.partial
            telemetry.fullPaintRepaintCount = work.whole
            telemetry.paintInPlaceCount = work.inPlace
        }
        if Trace.enabled, let storage = frameDriver?.storage {
            Trace.plot("swift.bitmeadow.renderer.image_bytes", storage.heldBytes)
            Trace.plot("swift.bitmeadow.renderer.image_retiring_bytes", storage.retiringBytes)
            Trace.plot("swift.bitmeadow.renderer.image_evictions", storage.evictions)
            Trace.plot("swift.bitmeadow.renderer.image_refusals", storage.refusals)
            Trace.plot("swift.bitmeadow.renderer.image_shortages", storage.shortages)
        }
        Trace.plot("swift.bitmeadow.renderer.paint_repaints", telemetry.paintRepaintCount)
        Trace.plot(
            "swift.bitmeadow.renderer.paint_partial_repaints", telemetry.partialPaintRepaintCount)
        Trace.plot("swift.bitmeadow.renderer.paint_full_repaints", telemetry.fullPaintRepaintCount)
        Trace.plot("swift.bitmeadow.renderer.paints_in_place", telemetry.paintInPlaceCount)
        Trace.plot("swift.bitmeadow.renderer.damage_regions", telemetry.damageRectCount)
        Trace.plot("swift.bitmeadow.renderer.damage_pixels", telemetry.damagePixelCount)
        telemetry.clientCommitToRenderNs = commitAges
        telemetry.oldestCommitToRenderNs = commitAges.max() ?? 0
        telemetry.treeSnapshotNs = prepared.publicationNs
        telemetry.timings = drawn.timings
        return telemetry
    }

    /// Initialize a new output before a blocking modeset. The old scene may
    /// be private and the new allocation contains no authorized pixels.
    /// This writes opaque black without sampling, acknowledging a revision,
    /// advancing the damage ledger or creating presentation feedback. Returns
    /// the submission's serial, or nil when nothing was submitted.
    package func clearForModeset(_ target: GPU.FrameTarget) -> UInt64? {
        guard let composer = composer as? any BlankingComposer<GPU.FrameTarget>
        else { return nil }
        let submission = submit("a modeset") { serial throws(ComposerFailure) in
            try composer.blank(target, as: serial)
        }
        guard case .submitted(_, let serial) = submission else { return nil }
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
        timesPaintings: Bool = false,
        report: (OutputFrameReport) -> Void = { _ in }
    ) -> Bool where Backend.DrawingTarget == GPU.FrameTarget {
        frameDriver?.timesPaintings = timesPaintings
        defer { frameDriver?.timesPaintings = false }
        return renderOutputs(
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
            noteRoom(frame)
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
        admission.noteUnavailable(outputID: outputID, revision: publication.scene.revision)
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
        scheduleRetry()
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
            noteRoom(report)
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
        if let report { noteRoom(report) }
        endPass(backend, presented: report?.outcome == .submitted)
        return report
    }

    /// Decide what `outputID` shows next: nothing new, a client's buffer, or a
    /// frame that has yet to be prepared.
    private func startOutput<Backend: PresentationBackend>(
        _ outputID: UInt64, backend: Backend, adopted publication: ScenePublication,
        scanout: ((FrameOffer) -> DirectScanout?)?, isWhole: Bool = false
    ) -> FrameStart where Backend.DrawingTarget == GPU.FrameTarget {
        let scene = publication.scene
        let due: FrameAdmission.DueFrame
        switch admission.start(
            outputID: outputID, scene: scene,
            imageRevision: frameDriver?.imageRevision(outputID: outputID) ?? 0,
            isReady: { backend.isReadyToPresent(outputID) },
            wantsFrame: {
                backend.wantsPresent(outputID) || backend.samplesAnimation(outputID)
                    || hasPendingFrameCopies(outputID)
            })
        {
        case .none(let outcome):
            return .reported(OutputFrameReport(outputID: outputID, outcome: outcome))
        case .due(let frame): due = frame
        }
        // Direct scanout: if a fullscreen client buffer can go straight onto the
        // primary plane, present it with no composition and skip the record pass.
        // Any miss falls through to compositing this output normally.
        if scene.lockComposition == nil, let scanout {
            let offer = FrameOffer(
                outputID: outputID, serial: submissions.allocate(), revision: scene.revision)
            if let taken = scanout(offer) {
                beginOffer(
                    offer, client: taken.clientSurfaceID, source: taken.source, for: due, of: scene)
                return .reported(answered(offer, taken.answer, telemetry: nil))
            }
        }
        guard
            let claim = claimFrame(
                outputID: outputID, for: due, adopted: publication, isWhole: isWhole,
                scansOut: scanout != nil, cursor: backend.cursorComposition(outputID))
        else {
            return .reported(OutputFrameReport(outputID: outputID, outcome: .failed(.planning)))
        }
        guard hasQueueRoom else {
            admission.endAttempt(outputID: outputID, .failed(.exhausted))
            releaseClaim(outputID: outputID)
            return .reported(OutputFrameReport(outputID: outputID, outcome: .failed(.exhausted)))
        }
        return .claimed(claim)
    }

    /// See `completeFrame`.
    private func completeOutput<Backend: PresentationBackend>(
        _ draft: FrameDraft, of claim: FrameClaim, backend: Backend
    ) -> OutputFrameReport? where Backend.DrawingTarget == GPU.FrameTarget {
        let outputID = claim.outputID
        func failed(_ failure: OutputRenderOutcome.Failure) -> OutputFrameReport {
            admission.endAttempt(outputID: outputID, .failed(failure))
            return OutputFrameReport(outputID: outputID, outcome: .failed(failure))
        }
        guard admission.holds(claim) else { return nil }
        // Whatever ends the frame before it is offered leaves its damage.
        defer { if admission.holds(claim) { releaseClaim(outputID: outputID) } }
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
            composer?.kept.adoptUnchanged(prepared)
            // The copies that asked for a frame show what the output
            // already shows; those waiting for a change keep waiting.
            let taken = takeFrameCopies(outputID, prepared.copies) { !$0.waitsForChange }
            copyShownFrame(taken, outputID: outputID)
            evict(admission.settleUnchanged(outputID: outputID))
            return OutputFrameReport(
                outputID: outputID, outcome: .unchanged,
                copies: TakenFrameCopies(
                    ids: taken.map { $0.id }, frame: admission.shownFrame(outputID: outputID),
                    damage: nil))
        }
        if claim.scansOut, prepared.copies.isEmpty, prepared.cursor.image == nil,
            let cover = prepared.plan.clientCover, backend.showsCovered(cover, outputID: outputID)
        {
            // Nothing drawn before counts for a frame that must be whole.
            let mustDraw = claim.isForced || claim.request.frame.fullDamage
            var kept: FrameDamage?
            if !mustDraw, case .covered(let shown) = admission.shown(outputID: outputID) {
                kept = shown.damage(to: prepared, under: cover)
            }
            if let kept, !backend.wantsPresent(outputID), kept.presented.isEmpty {
                evict(admission.settleUnchanged(outputID: outputID))
                return OutputFrameReport(outputID: outputID, outcome: .unchanged)
            }
            if kept != nil || cover.area == nil {
                let offer = FrameOffer(
                    outputID: outputID, serial: submissions.allocate(),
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
        Trace.plot("swift.bitmeadow.renderer.output_acquisitions", outputAcquisitionCount)
        let recordStarted = telemetryClock.now
        let composed: ComposedFrame
        var telemetry: RenderFrameTelemetry
        switch recordFrame(
            prepared, target: target, finalPassTarget: backend.finalPassTarget(outputID))
        {
        case .submitted(let recorded, let recordedTelemetry):
            composed = recorded
            telemetry = recordedTelemetry
        case .failed(let failure):
            // The acquire succeeded but the frame could not be recorded. Let the
            // backend undo the acquire (WSI: consume the acquire semaphore and
            // release the image, showing nothing), so the next acquire does not
            // wait on a still-signaled semaphore and eventually deadlock.
            composer?.kept.refuse(outputID)
            backend.discardAcquiredTarget(outputID)
            return failed(failure)
        }
        let finalizeStarted = telemetryClock.now
        telemetry.acquireTargetNs = elapsedNanoseconds(acquireStarted, recordStarted)
        telemetry.recordNs = elapsedNanoseconds(recordStarted, finalizeStarted)
        let frame = composed.frame
        beginOffer(
            frame.offer, composed: composed,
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

    /// Nil when a shortage or an unknown dependency requires a general wake.
    package func resourceConsumers() -> Set<UInt64>? {
        guard let frameDriver, !lacksRoom, !resourceHost.images.hasPendingMutations else {
            return nil
        }
        guard var consumers = frameDriver.imageResources.pendingConsumers() else { return nil }
        for id in admission.outputIDs
        where admission.needsResources(
            id, imageRevision: frameDriver.imageRevision(outputID: id))
        {
            consumers.insert(id)
        }
        return consumers
    }

    package func needsAnimation(_ id: UInt64, scene: RenderSnapshot) -> Bool {
        guard scene.isAnimating else { return false }
        guard let frameDriver else { return true }
        return admission.needsAnimation(id, scene: scene, content: frameDriver)
    }

    package func settleIndependentWindow(_ id: UInt64, scene: RenderSnapshot) -> Bool {
        guard let frameDriver, !hasPendingFrameCopies(id), !resourceHost.images.hasPendingMutations
        else { return false }
        return admission.settleIndependentWindow(id, scene: scene, content: frameDriver)
    }

    /// Whether every output shows `revision`, the latest one adopted. No
    /// output at all shows nothing.
    package func everyOutputShows(_ revision: UInt64) -> Bool {
        admission.everyOutputShows(revision)
    }
}
