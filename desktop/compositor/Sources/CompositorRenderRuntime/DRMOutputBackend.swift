package import CompositorDisplayPlanning
import Glibc
package import NucleusRendering
package import CompositorRendererLinux
package import CompositorServer
internal import Layers
import RenderHost
package import RenderModel
internal import Renderer
import Tracy

// The DRM output backend: brings up the Swift render path over a DRM master fd,
// discovers, attaches, and retires connectors, drives per-frame rendering, and
// routes client-buffer uploads, DRM events, and session pause/resume into the
// shared retained tree.
//
// The Swift-authoritative DRM primary-node session (`DrmSession`) was cleaved out
// of this file into the compositor package's `CompositorRenderSession`
// target: it references no renderer, so it is the dependency-clean half. This
// remainder stays renderer-coupled (it imports the cxx-interop `Renderer`
// graph) and relocates to the compositor package alongside that cluster.
//
// The owner and its entire API are main-actor-isolated: the render path runs on
// the compositor's single main-loop thread alongside the commit sink and tree.

@MainActor
package final class DRMOutputBackend: OutputBackend {
    private let server: NucleusCompositorServer
    package let time = DesktopTimeSource()
    private var presenter: DRMScanoutPresenter?
    private var telemetryCorrelator = PresentationTelemetryCorrelator()
    package weak var presentationSink: (any OutputPresentationSink)?
    /// When each output's commit in flight was accepted.
    private var renderNode: String?
    private var displayNode: String?
    private var acceptedNs: [UInt64: UInt64] = [:]

    package init(server: NucleusCompositorServer) {
        self.server = server
    }

    /// Bring up the renderer on the GPU of `renderNode` and KMS presentation on
    /// the display device `displayFd`, a primary node the presenter adopts;
    /// `closeDisplay` ends it once the last object using it is released,
    /// including when bring-up fails. Returns false when the GPU or the
    /// display device is unavailable.
    package func bringUp(
        renderNode: String,
        displayNode: String,
        displayFd: Int32,
        closeDisplay: @escaping (Int32) -> Void,
        dmabufMainDevice: UInt64,
        enableValidation: Bool,
        store: RetainedTreeStore,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) throws(OutputBackendBringUpFailure) {
        precondition(presenter == nil, "the render runtime is already up")
        guard
            let device = CompositorRenderer.create(
                renderNode: renderNode,
                enableValidation: enableValidation,
                store: store,
                resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink)
        else {
            closeDisplay(displayFd)
            throw .noRenderer(renderNode: renderNode)
        }
        let runtime: DRMScanoutPresenter
        do {
            runtime = try DRMScanoutPresenter.create(
                renderer: device, renderPath: renderNode, displayFd: displayFd,
                displayPath: displayNode, close: closeDisplay)
        } catch {
            throw .display(error)
        }
        telemetryCorrelator = PresentationTelemetryCorrelator()
        device.dmabufMainDevice = dmabufMainDevice
        self.renderNode = renderNode
        self.displayNode = displayNode
        presenter = runtime
        server.renderService = device
        installPresentationReports(runtime)
    }

    /// The render device and its driver, once brought up.
    package var renderDeviceDescription: String? {
        presenter?.renderer.deviceDescription
    }

    /// Discover and globally allocate every connected DRM output without changing
    /// live KMS bindings. The output topology owner applies the returned proposal.
    package func proposeTopology() -> OutputTopologyProposal? {
        presenter?.proposeConnectedOutputTopology()
    }

    /// Apply one member of the current topology proposal.
    package func attach(
        _ output: ConnectedOutput, _ attachment: OutputAttachment
    ) throws(OutputAttachFailure) {
        guard let presenter else { throw .backendInactive }
        try presenter.applyProposedOutput(
            output, mode: attachment.mode,
            logicalX: attachment.logicalX, logicalY: attachment.logicalY,
            logicalWidth: attachment.logicalWidth, logicalHeight: attachment.logicalHeight,
            fractionalScale: attachment.fractionalScale,
            adaptiveSync: attachment.adaptiveSync, color: attachment.color)
    }

    package func configure(_ changes: OutputDeviceChanges, testing: Bool)
        -> RendererRetirementResult
    {
        guard let presenter else { return .failed }
        let result = presenter.configure(changes, testing: testing)
        if !testing && result == .complete {
            for id in changes.retiring { acceptedNs[id] = nil }
        }
        return result
    }

    package func reconfigure(_ outputID: UInt64, _ attachment: OutputAttachment) -> Bool {
        presenter?.reconfigureOutput(
            outputID,
            logicalX: attachment.logicalX, logicalY: attachment.logicalY,
            logicalWidth: attachment.logicalWidth, logicalHeight: attachment.logicalHeight,
            fractionalScale: attachment.fractionalScale,
            adaptiveSync: attachment.adaptiveSync, color: attachment.color) ?? false
    }

    /// Whether an output is currently set to drive variable refresh.
    package func adaptiveSyncEnabled(outputID: UInt64) -> Bool {
        presenter?.adaptiveSyncEnabled(outputID: outputID) ?? false
    }

    package func retire(_ outputIDs: Set<UInt64>) -> RendererRetirementResult {
        let result = presenter?.retireOutputs(outputIDs) ?? .complete
        if result == .complete {
            for id in outputIDs { acceptedNs[id] = nil }
        }
        return result
    }

    package func commit(generation: UInt64, appliedOutputIDs: Set<UInt64>) -> [UInt64: UInt64] {
        presenter?.commitProposedTopology(
            generation: generation, appliedOutputIDs: appliedOutputIDs)
        return presenter?.bindingGenerations ?? [:]
    }

    /// Capture what the display controller scans out of `outputID`'s next
    /// frame, through `completion`. False, without calling it, when the output
    /// has no writeback connector.
    package func captureScannedOut(
        outputID: UInt64, completion: @escaping @MainActor (WritebackFrame?) -> Void
    ) -> Bool {
        presenter?.captureNextScannedOutFrame(outputID: outputID, completion: completion) ?? false
    }

    /// Writeback and slot-retirement fences for the reactor.
    package var pendingCompletionFences: [Int32] {
        presenter?.pendingCompletionFences ?? []
    }

    /// Drain pending DRM events (page-flip completions) on the master fd. Called
    /// from the reactor's DRM-readiness handler.
    package func handleDrmEvents() {
        presenter?.handleDrmEvents()
    }

    /// Suspend the render session on VT-switch-away (drop DRM master + cancel
    /// pending flips).
    @discardableResult
    package func pauseSession() -> RendererRetirementResult {
        presenter?.pauseSessionChecked() ?? .complete
    }

    /// Resume the render session on VT-switch-back (reacquire DRM master).
    @discardableResult
    package func resumeSession() -> Bool {
        presenter?.resumeSessionChecked() ?? false
    }

    package func prepareShutdown() -> RendererRetirementResult {
        presenter?.prepareShutdown() ?? .complete
    }

    /// Render + flip every output in `presentations` with pending damage, each
    /// with animations evaluated at the presentation its frame targets,
    /// earliest first.
    package func renderOutputs(_ presentations: [UInt64: UInt64]) -> [UInt64: OutputAttempt] {
        guard let runtime = presenter else {
            return presentations.mapValues {
                OutputAttempt(
                    generation: nil, targetNs: $0, revision: nil, outcome: .failed(.unavailable))
            }
        }
        return Trace.zone("renderer.client_upload_and_frame", color: Trace.Color.green) {
            var attempts: [UInt64: OutputAttempt] = [:]
            for (index, pair) in presentations.sorted(by: { $0.value < $1.value }).enumerated() {
                let (outputID, presentNs) = pair
                let dispatch = Trace.beginZone("renderer.output_request")
                defer { dispatch.end() }
                Trace.plot("swift.renderer.request.output_id", outputID)
                Trace.plot(
                    "swift.renderer.request.remaining", UInt64(presentations.count - index - 1))
                _ = Trace.zone("renderer.evaluate_animations", color: Trace.Color.blue) {
                    runtime.renderer.store.evaluateAnimations(atPresentationNs: presentNs)
                }
                let revision = runtime.renderer.store.revision
                let result = runtime.renderOutput(outputID)
                let decision = runtime.decision(for: outputID)
                if Trace.enabled {
                    // Closed sets of renderer outcomes and eligibility reasons.
                    // Neither label contains client-provided strings.
                    Trace.plot("frame.attempt.\(result.outcome)", UInt64(1))
                    if let decision { Trace.plot("frame.reason.\(decision.reason)", UInt64(1)) }
                }
                attempts[outputID] = OutputAttempt(
                    generation: result.generation, targetNs: presentNs, revision: revision,
                    outcome: result.outcome, promotionRejected: result.promotionRejected,
                    decision: decision)
                if let frame = result.telemetry, let accepted = telemetryCorrelator.noteFrame(frame)
                {
                    publishAcceptedFrame(
                        accepted, uploadStats: runtime.renderer.clientUploadStats)
                }
            }
            return attempts
        }
    }

    private func plotNanoseconds(_ name: String, _ nanoseconds: UInt64) {
        Trace.plot(name, nanoseconds)
    }

    private func plotSignedIntervalNanoseconds(
        _ name: String, from startNs: UInt64, to endNs: UInt64
    ) {
        Trace.plot(name, Int64(bitPattern: endNs &- startNs))
    }

    private func saturatingSum(_ values: [UInt64]) -> UInt64 {
        values.reduce(0) { partial, value in
            let (sum, overflow) = partial.addingReportingOverflow(value)
            return overflow ? UInt64.max : sum
        }
    }

    private func saturatingResidual(total: UInt64, phases: [UInt64]) -> UInt64 {
        let measured = saturatingSum(phases)
        return total >= measured ? total - measured : 0
    }

    private func publishAcceptedFrame(
        _ accepted: AcceptedCompositeFrame, uploadStats: RenderCoreClientUploadStats
    ) {
        let frame = accepted.frame
        let timing = frame.timings
        Trace.plot("swift.renderer.frame.output_id", frame.outputID)
        Trace.plot("swift.renderer.frame.serial", frame.frameSerial)
        plotNanoseconds("swift.renderer.frame.acquire_target_ns", frame.acquireTargetNs)
        plotNanoseconds("swift.renderer.frame.target_wrap_ns", frame.targetWrapNs)
        plotNanoseconds("swift.renderer.frame.tree_snapshot_ns", frame.treeSnapshotNs)
        plotNanoseconds("swift.renderer.frame.plan_ns", timing.planNs)
        plotNanoseconds("swift.renderer.frame.resolve_ns", timing.resolveNs)
        plotNanoseconds("swift.renderer.frame.accumulator_ns", timing.accumulatorNs)
        plotNanoseconds("swift.renderer.frame.damage_ns", timing.damageNs)
        plotNanoseconds("swift.renderer.frame.composite_ns", timing.compositeNs)
        plotNanoseconds("swift.renderer.frame.blit_ns", timing.blitNs)
        plotNanoseconds("swift.renderer.frame.frame_snap_ns", timing.frameSnapNs)
        plotNanoseconds("swift.renderer.frame.submit_ns", timing.submitNs)
        plotNanoseconds("swift.renderer.frame.driver_total_ns", timing.totalNs)
        plotNanoseconds(
            "swift.renderer.frame.driver_residual_ns",
            saturatingResidual(
                total: timing.totalNs,
                phases: [
                    timing.planNs, timing.resolveNs, timing.accumulatorNs, timing.damageNs,
                    timing.compositeNs, timing.blitNs, timing.frameSnapNs,
                    timing.submitNs,
                ]))
        plotNanoseconds(
            "swift.renderer.frame.resource_summary_ns",
            timing.resourceSummaryNs)
        plotNanoseconds("swift.renderer.frame.record_total_ns", frame.recordNs)
        plotNanoseconds(
            "swift.renderer.frame.record_residual_ns",
            saturatingResidual(
                total: frame.recordNs,
                phases: [
                    frame.targetWrapNs, frame.treeSnapshotNs, timing.totalNs,
                ]))
        plotNanoseconds("swift.renderer.frame.fence_export_ns", frame.backendFinalizeNs)
        plotNanoseconds("swift.renderer.frame.atomic_commit_ns", frame.backendPresentNs)
        plotNanoseconds("swift.renderer.frame.record_to_submit_ns", frame.recordToSubmitNs)
        Trace.plot("swift.renderer.frame.operations", frame.operationCount)
        Trace.plot("swift.renderer.frame.referenced_surfaces", frame.referencedSurfaceCount)
        Trace.plot("swift.renderer.frame.unique_textures", frame.uniqueTextureCount)
        Trace.plot("swift.renderer.frame.paint_requests", frame.paintRequestCount)
        Trace.plot("swift.renderer.frame.shadow_materials", frame.shadowMaterialCount)
        Trace.plot(
            "swift.renderer.frame.backdrop_blur_regions",
            frame.backdropBlurRegionCount)
        Trace.plot("swift.renderer.frame.changed_surfaces", frame.changedSurfaceCount)
        Trace.plot("swift.renderer.frame.damage_rects", frame.damageRectCount)
        Trace.plot("swift.renderer.frame.damage_pixels", frame.damagePixelCount)
        Trace.plot("swift.renderer.frame.full_damage", UInt64(frame.fullDamage ? 1 : 0))
        for duration in frame.clientCommitToRenderNs {
            plotNanoseconds("swift.renderer.client_commit_to_render_ns", duration)
        }
        Trace.plot("swift.renderer.client_upload.enqueued", uploadStats.enqueued)
        Trace.plot("swift.renderer.client_upload.coalesced", uploadStats.coalesced)
        Trace.plot("swift.renderer.client_upload.uploaded", uploadStats.uploaded)
        Trace.plot("swift.renderer.client_upload.failed", uploadStats.failed)
        Trace.plot("swift.renderer.client_upload.pending_bytes", uploadStats.pendingBytes)
        Trace.plot("swift.renderer.client_upload.staged_bytes", uploadStats.stagedBytes)
    }

    private func publishPresentedFrame(_ presented: PresentedCompositeFrame) {
        let submitToPageflipNs =
            presented.pageflipNs >= presented.atomicCommitAcceptedNs
            ? presented.pageflipNs - presented.atomicCommitAcceptedNs : 0
        Trace.plot("swift.renderer.pageflip.output_id", presented.frame.outputID)
        Trace.plot("swift.renderer.pageflip.frame_serial", presented.frame.frameSerial)
        // Join the reported display time to presentation feedback. The
        // trace event itself is stamped later, when the actor drains DRM.
        Trace.plot("swift.renderer.pageflip.timestamp_ns", presented.pageflipNs)
        plotNanoseconds("swift.renderer.frame.submit_to_pageflip_ns", submitToPageflipNs)
        let fences = presented.fenceTelemetry
        Trace.plot(
            "swift.renderer.frame.client_acquire_fences",
            fences.clientAcquireFenceCount)
        Trace.plot(
            "swift.renderer.frame.client_acquire_timestamp_available",
            UInt64(fences.latestClientAcquireSignalNs == nil ? 0 : 1))
        Trace.plot(
            "swift.renderer.frame.render_fence_timestamp_available",
            UInt64(fences.renderCompleteNs == nil ? 0 : 1))
        Trace.plot(
            "swift.renderer.frame.gpu_timestamp_available",
            UInt64(fences.gpuElapsedNs == nil ? 0 : 1))
        if let gpuElapsedNs = fences.gpuElapsedNs {
            plotNanoseconds("swift.renderer.frame.gpu_execution_ns", gpuElapsedNs)
        }
        if let clientAcquireNs = fences.latestClientAcquireSignalNs {
            plotSignedIntervalNanoseconds(
                "swift.renderer.frame.client_acquire_ready_after_submit_ns",
                from: presented.atomicCommitAcceptedNs, to: clientAcquireNs)
            if let renderCompleteNs = fences.renderCompleteNs {
                plotSignedIntervalNanoseconds(
                    "swift.renderer.frame.client_acquire_to_render_complete_ns",
                    from: clientAcquireNs, to: renderCompleteNs)
            }
        }
        if let renderCompleteNs = fences.renderCompleteNs {
            let submitToRenderNs =
                renderCompleteNs >= presented.atomicCommitAcceptedNs
                ? renderCompleteNs - presented.atomicCommitAcceptedNs : 0
            plotSignedIntervalNanoseconds(
                "swift.renderer.frame.submit_to_render_complete_ns",
                from: presented.atomicCommitAcceptedNs, to: renderCompleteNs)
            if let gpuElapsedNs = fences.gpuElapsedNs {
                plotNanoseconds(
                    "swift.renderer.frame.gpu_queue_residual_ns",
                    submitToRenderNs >= gpuElapsedNs ? submitToRenderNs - gpuElapsedNs : 0)
                // The render fence's signal time ends the composition's GPU
                // work, which ran for its measured elapsed time.
                if renderCompleteNs >= gpuElapsedNs {
                    Trace.interval(
                        track: "GPU", "composite output \(presented.frame.outputID)",
                        start: renderCompleteNs - gpuElapsedNs, end: renderCompleteNs)
                }
            }
            plotSignedIntervalNanoseconds(
                "swift.renderer.frame.render_complete_to_pageflip_ns",
                from: renderCompleteNs, to: presented.pageflipNs)
        }
        for commitToRenderNs in presented.frame.clientCommitToRenderNs {
            let clientCommitToPageflipNs = saturatingSum([
                commitToRenderNs, presented.frame.recordToSubmitNs, submitToPageflipNs,
            ])
            plotNanoseconds(
                "swift.renderer.client_commit_to_pageflip_ns",
                clientCommitToPageflipNs)
        }
    }

    /// Route the presenter's scanout submissions, page flips, and discarded
    /// flips to the presentation sink, folding presenter telemetry on the way.
    private func installPresentationReports(_ runtime: DRMScanoutPresenter) {
        runtime.onOutputReady = { [weak self] outputID, generation in
            self?.presentationSink?.outputReady(outputID: outputID, generation: generation)
        }
        runtime.onOutputSubmitted = {
            [weak self]
            outputID, outputGeneration, submissionID, frameSerial,
            acceptedNs, contributions in
            guard let self else { return }
            if let accepted = self.telemetryCorrelator.noteSubmission(
                outputID: outputID, frameSerial: frameSerial,
                atomicCommitAcceptedNs: acceptedNs),
                let stats = self.presenter?.renderer.clientUploadStats
            {
                self.publishAcceptedFrame(accepted, uploadStats: stats)
            }
            self.acceptedNs[outputID] = acceptedNs
            // Direct scanout submits a client buffer with no composite
            // frame, so it carries frame serial zero.
            var submission = OutputSubmission(
                outputID: outputID, outputGeneration: outputGeneration,
                submissionID: submissionID,
                contributions: contributions,
                compiledPipelines: frameSerial == 0
                    ? 0 : self.presenter?.renderer.lastFrameCompiledPipelines ?? 0)
            submission.decision = self.presenter?.decision(for: outputID)
            if frameSerial != 0 { submission.frameSerial = frameSerial }
            submission.renderNode = self.renderNode
            submission.displayNode = self.displayNode
            self.presentationSink?.outputSubmitted(submission)
        }
        runtime.onOutputPresented = {
            [weak self]
            outputID, outputGeneration, submissionID, frameSerial,
            presentationNs, sequence, variableRefresh, fenceTelemetry in
            guard let self else { return }
            if let sample = self.telemetryCorrelator.notePageflip(
                outputID: outputID, frameSerial: frameSerial,
                pageflipNs: presentationNs,
                fenceTelemetry: fenceTelemetry)
            {
                self.publishPresentedFrame(sample)
            }
            // Ready to flip once committed and, with IN_FENCE_FD, once
            // its render completed.
            let accepted = self.acceptedNs.removeValue(forKey: outputID)
            let readyNs = accepted.map { max($0, fenceTelemetry.renderCompleteNs ?? $0) }
            var presentation = OutputPresentation(
                outputID: outputID, outputGeneration: outputGeneration,
                submissionID: submissionID, presentationNs: presentationNs,
                sequence: sequence, variableRefresh: variableRefresh, hardwareFlip: true,
                readyNs: readyNs)
            if frameSerial != 0, fenceTelemetry.clientAcquireFenceCount == 0 {
                presentation.unblockedGpuNs = fenceTelemetry.gpuElapsedNs
            }
            self.presentationSink?.outputPresented(presentation)
        }
        runtime.onCursorPresented = { [weak self] outputID, presentationNs, sequence in
            self?.presentationSink?.outputCursorPresented(
                outputID: outputID, presentationNs: presentationNs, sequence: sequence)
        }
        runtime.onOutputPresentationDiscarded = {
            [weak self]
            outputID, outputGeneration, submissionID, frameSerial in
            guard let self else { return }
            self.telemetryCorrelator.discard(
                outputID: outputID, frameSerial: frameSerial)
            self.presentationSink?.outputPresentationDiscarded(
                outputID: outputID, outputGeneration: outputGeneration,
                submissionID: submissionID)
        }
    }

    /// Set the session-lock composition, per output: the raw context ids of the
    /// mapped ext-session-lock surfaces to composite over the opaque ground while
    /// locked. nil = unlocked. The render core restricts each output's scanout to
    /// these contexts — the single choke point for the `locked` invariant.
    package func setLockComposition(_ perOutput: [UInt64: Set<UInt32>]?) {
        presenter?.renderer.setLockComposition(perOutput)
    }

    package var bindingGenerations: [UInt64: UInt64] { presenter?.bindingGenerations ?? [:] }

    package func setScanoutCandidates(_ perOutput: [UInt64: ScanoutCandidate]) {
        presenter?.setScanoutCandidates(perOutput)
    }

    package func updateCursor(outputID: UInt64, image: OutputCursor?) -> Bool {
        presenter?.updateCursor(outputID: outputID, image: image) ?? false
    }

    package func showsCursorOnPlane(outputID: UInt64) -> Bool {
        presenter?.showsCursorOnPlane(outputID: outputID) ?? false
    }

    package func commitCursor(outputID: UInt64, x: Double, y: Double) -> Bool {
        guard let presenter else { return false }
        guard presenter.commitCursor(outputID: outputID) else { return false }
        presentationSink?.outputCursorSubmitted(outputID: outputID)
        return true
    }
}

/// Why the DRM output backend could not come up.
package enum OutputBackendBringUpFailure: Error, Equatable, CustomStringConvertible {
    /// No renderer came up on the render node.
    case noRenderer(renderNode: String)
    /// The display device could not present the renderer's frames.
    case display(DisplayBringUpFailure)

    package var description: String {
        switch self {
        case .noRenderer(let renderNode): "no renderer came up on \(renderNode)"
        case .display(let failure): "\(failure)"
        }
    }
}
