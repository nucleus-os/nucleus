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
    /// The server's render service, once brought up. The session's loop gives
    /// it a turn.
    package private(set) var renderService: DesktopRenderService?
    private var telemetryCorrelator = PresentationTelemetryCorrelator()
    package weak var presentationSink: (any OutputPresentationSink)?
    private var renderNode: String?
    private var displayNode: String?
    /// When each output's commit in flight was accepted.
    private var acceptedNs: [UInt64: UInt64] = [:]
    /// The request each output's binding could not take, until it can.
    private var blocked: [UInt64: (generation: UInt64, request: FrameRequestID)] = [:]

    package init(server: NucleusCompositorServer) {
        self.server = server
    }

    /// Bring up the renderer on the GPU of `renderNode` and KMS presentation on
    /// the display device `displayFd`, a primary node the presenter adopts;
    /// `closeDisplay` ends it once the last object using it is released,
    /// including when bring-up fails. Throws when the GPU or the display
    /// device is unavailable.
    package func bringUp(
        renderNode: String,
        displayNode: String,
        displayFd: Int32,
        closeDisplay: @escaping (Int32) -> Void,
        enableValidation: Bool,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) throws(OutputBackendBringUpFailure) {
        precondition(presenter == nil, "the render runtime is already up")
        guard let synchronization = DrmClientSynchronization(renderNode: renderNode),
            let device = CompositorRenderer.create(
                renderNode: renderNode,
                enableValidation: enableValidation,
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
        self.renderNode = renderNode
        self.displayNode = displayNode
        presenter = runtime
        let service = DesktopRenderService(renderer: device)
        renderService = service
        server.install(service, over: device, synchronization: synchronization)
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
            for id in changes.retiring { forgetBinding(id) }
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
            for id in outputIDs { forgetBinding(id) }
        }
        return result
    }

    private func forgetBinding(_ outputID: UInt64) {
        acceptedNs[outputID] = nil
        blocked[outputID] = nil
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

    /// Render `request`'s scene and flip it on its output.
    package func render(_ request: OutputFrameRequest) {
        // The reply's own work is the desktop's, outside the request's zone.
        presentationSink?.outputReplied(reply(to: request))
    }

    private func reply(to request: OutputFrameRequest) -> OutputFrameReply {
        guard let runtime = presenter else {
            return OutputFrameReply(request: request.id, result: .failed(.unavailable))
        }
        let outputID = request.outputID
        let dispatch = Trace.beginZone("renderer.output_request")
        defer { dispatch.end() }
        Trace.plot("frame.request_id", request.id.serial)
        Trace.plot("swift.renderer.request.output_id", outputID)
        // Also for an output that cannot show it: every output's damage
        // history needs each revision.
        runtime.renderer.adopt(request.publication)
        blocked[outputID] = nil
        guard runtime.bindingGeneration(of: outputID) == request.outputGeneration else {
            return OutputFrameReply(request: request.id, result: .failed(.unavailable))
        }
        let rendered = runtime.renderOutput(outputID, adopted: request.publication)
        let decision = runtime.decision(for: outputID)
        if Trace.enabled {
            // Closed sets of renderer outcomes and eligibility reasons.
            // Neither label contains client-provided strings.
            Trace.plot("frame.attempt.\(rendered.outcome)", UInt64(1))
            if let decision { Trace.plot("frame.reason.\(decision.reason)", UInt64(1)) }
        }
        let result: OutputFrameReply.Result
        switch rendered.outcome {
        case .submitted:
            guard let accepted = rendered.accepted else {
                preconditionFailure("a submitted frame was not accepted")
            }
            result = .submitted(submission(accepted, for: request, rendered: rendered))
        case .unchanged: result = .unchanged
        case .blocked:
            blocked[outputID] = (request.outputGeneration, request.id)
            result = .blocked
        case .rejected: result = .rejected
        case .failed(let stage): result = .failed(stage)
        }
        return OutputFrameReply(request: request.id, result: result, decision: decision)
    }

    private func submission(
        _ accepted: AcceptedOutputFrame, for request: OutputFrameRequest,
        rendered: OutputRenderResult
    ) -> OutputSubmission {
        acceptedNs[request.outputID] = accepted.acceptedNs
        if let frame = rendered.telemetry, let stats = presenter?.renderer.clientUploadStats {
            publishAcceptedFrame(
                telemetryCorrelator.accept(
                    frame, atomicCommitAcceptedNs: accepted.acceptedNs),
                uploadStats: stats)
        }
        // A client buffer on the plane has no composed frame, so it compiled
        // nothing.
        var submission = OutputSubmission(
            outputID: request.outputID, outputGeneration: request.outputGeneration,
            submissionID: accepted.submissionID, acceptedNs: accepted.acceptedNs,
            shownFrame: presenter?.renderer.shownFrame(outputID: request.outputID) ?? 0,
            contributions: accepted.contributions,
            compiledPipelines: rendered.telemetry?.compiledPipelines ?? 0)
        submission.frameSerial = accepted.frameSerial
        submission.renderNode = renderNode
        submission.displayNode = displayNode
        return submission
    }

    package func releaseSceneBaseline() { presenter?.renderer.releaseSceneBaseline() }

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

    /// Route the presenter's page flips and discarded flips to the
    /// presentation sink, folding presenter telemetry on the way.
    private func installPresentationReports(_ runtime: DRMScanoutPresenter) {
        runtime.onOutputReady = { [weak self] outputID, generation in
            guard let self, let blocked = self.blocked[outputID],
                blocked.generation == generation
            else { return }
            self.blocked[outputID] = nil
            self.presentationSink?.outputReady(outputID: outputID, request: blocked.request)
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
            let presentation = OutputPresentation(
                outputID: outputID, outputGeneration: outputGeneration,
                submissionID: submissionID, presentationNs: presentationNs,
                sequence: sequence, variableRefresh: variableRefresh, hardwareFlip: true,
                readyNs: readyNs)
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

    package func scanoutTranche(outputID: UInt64) -> RenderDmabufScanoutTranche? {
        presenter?.scanoutFormats(outputID: outputID).map { scanout in
            RenderDmabufScanoutTranche(
                device: scanout.device,
                formats: scanout.formats.map {
                    RenderDmabufFormat(format: $0.format, modifier: $0.modifier)
                })
        }
    }

    package func gammaRampSize(outputID: UInt64) -> UInt32 {
        presenter?.gammaRampSize(outputID: outputID) ?? 0
    }

    package func applyGamma(_ ramp: RenderGammaRamp) -> Bool {
        presenter?.applyGamma(
            outputID: ramp.outputID, red: ramp.red, green: ramp.green, blue: ramp.blue) ?? false
    }

    package func clearGamma(outputID: UInt64) {
        presenter?.clearGamma(outputID: outputID)
    }

    package func forcePresent(outputID: UInt64) {
        presenter?.forcePresent(outputID: outputID)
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
