import Glibc
package import NucleusAppHostProtocols
package import NucleusCompositorRendererLinux
package import NucleusCompositorServer
internal import NucleusLayers
import NucleusRenderHost
package import NucleusRenderModel
package import NucleusRenderer
import Tracy

// The DRM output backend: brings up the Swift render path over a DRM master fd,
// discovers, attaches, and retires connectors, drives per-frame rendering, and
// routes client-buffer uploads, DRM events, and session pause/resume into the
// shared retained tree.
//
// The Swift-authoritative DRM primary-node session (`DrmSession`) was cleaved out
// of this file into the compositor package's `NucleusCompositorRenderSession`
// target: it references no renderer, so it is the dependency-clean half. This
// remainder stays renderer-coupled (it imports the cxx-interop `NucleusRenderer`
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
            adaptiveSync: attachment.adaptiveSync)
    }

    package func reconfigure(_ outputID: UInt64, _ attachment: OutputAttachment) -> Bool {
        presenter?.reconfigureOutput(
            outputID,
            logicalX: attachment.logicalX, logicalY: attachment.logicalY,
            logicalWidth: attachment.logicalWidth, logicalHeight: attachment.logicalHeight,
            fractionalScale: attachment.fractionalScale,
            adaptiveSync: attachment.adaptiveSync) ?? false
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

    package func commit(generation: UInt64, appliedOutputIDs: Set<UInt64>) {
        presenter?.commitProposedTopology(
            generation: generation, appliedOutputIDs: appliedOutputIDs)
    }

    /// Capture `outputID`'s latest composited frame as BGRA pixels, through
    /// `completion`. False, without calling it, when no renderer is up or the
    /// capture cannot start.
    package func captureComposited(
        outputID: UInt64, completion: @escaping @MainActor (RenderCorePixelCapture?) -> Void
    ) -> Bool {
        presenter?.renderer.beginCaptureOutputBGRA(outputID: outputID, completion: completion)
            != nil
    }

    /// Capture what the display controller scans out of `outputID`'s next
    /// frame, through `completion`. False, without calling it, when the output
    /// has no writeback connector.
    package func captureScannedOut(
        outputID: UInt64, completion: @escaping @MainActor (WritebackFrame?) -> Void
    ) -> Bool {
        presenter?.captureNextScannedOutFrame(outputID: outputID, completion: completion) ?? false
    }

    /// The out-fences of writebacks still being written, for the loop to wait
    /// on; ``handleDrmEvents()`` completes each once it is readable.
    package var pendingWritebackFences: [Int32] {
        presenter?.pendingWritebackFences ?? []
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
    /// earliest first. Returns true if any output flipped this vblank.
    package func renderOutputs(_ presentations: [UInt64: UInt64]) -> Bool {
        guard !presentations.isEmpty else { return false }
        guard let runtime = presenter else { return false }
        return Trace.zone("renderer.client_upload_and_frame", color: Trace.Color.green) {
            var rendered = false
            for (outputID, presentNs) in presentations.sorted(by: { $0.value < $1.value }) {
                _ = Trace.zone("renderer.evaluate_animations", color: Trace.Color.blue) {
                    runtime.renderer.store.evaluateAnimations(atPresentationNs: presentNs)
                }
                if runtime.renderReadyOutputs(outputIDs: [outputID]) { rendered = true }
            }
            for frame in runtime.renderer.takeFrameTelemetry() {
                if let accepted = telemetryCorrelator.noteFrame(frame) {
                    publishAcceptedFrame(
                        accepted, uploadStats: runtime.renderer.clientUploadStats)
                }
            }
            return rendered
        }
    }

    private func plotMilliseconds(_ name: String, _ nanoseconds: UInt64) {
        Trace.plot(name, Double(nanoseconds) / 1_000_000.0)
    }

    private func plotSignedIntervalMilliseconds(
        _ name: String, from startNs: UInt64, to endNs: UInt64
    ) {
        let value =
            endNs >= startNs
            ? Double(endNs - startNs) / 1_000_000.0
            : -Double(startNs - endNs) / 1_000_000.0
        Trace.plot(name, value)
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
        plotMilliseconds("swift.renderer.frame.acquire_target_ms", frame.acquireTargetNs)
        plotMilliseconds("swift.renderer.frame.target_wrap_ms", frame.targetWrapNs)
        plotMilliseconds("swift.renderer.frame.tree_snapshot_ms", frame.treeSnapshotNs)
        plotMilliseconds("swift.renderer.frame.plan_ms", timing.planNs)
        plotMilliseconds("swift.renderer.frame.resolve_ms", timing.resolveNs)
        plotMilliseconds("swift.renderer.frame.accumulator_ms", timing.accumulatorNs)
        plotMilliseconds("swift.renderer.frame.damage_ms", timing.damageNs)
        plotMilliseconds("swift.renderer.frame.composite_ms", timing.compositeNs)
        plotMilliseconds("swift.renderer.frame.blit_ms", timing.blitNs)
        plotMilliseconds("swift.renderer.frame.frame_snap_ms", timing.frameSnapNs)
        plotMilliseconds("swift.renderer.frame.submit_ms", timing.submitNs)
        plotMilliseconds("swift.renderer.frame.driver_total_ms", timing.totalNs)
        plotMilliseconds(
            "swift.renderer.frame.driver_residual_ms",
            saturatingResidual(
                total: timing.totalNs,
                phases: [
                    timing.planNs, timing.resolveNs, timing.accumulatorNs, timing.damageNs,
                    timing.compositeNs, timing.blitNs, timing.frameSnapNs,
                    timing.submitNs,
                ]))
        plotMilliseconds(
            "swift.renderer.frame.resource_summary_ms",
            timing.resourceSummaryNs)
        plotMilliseconds("swift.renderer.frame.record_total_ms", frame.recordNs)
        plotMilliseconds(
            "swift.renderer.frame.record_residual_ms",
            saturatingResidual(
                total: frame.recordNs,
                phases: [
                    frame.targetWrapNs, frame.treeSnapshotNs, timing.totalNs,
                ]))
        plotMilliseconds("swift.renderer.frame.fence_export_ms", frame.backendFinalizeNs)
        plotMilliseconds("swift.renderer.frame.atomic_commit_ms", frame.backendPresentNs)
        plotMilliseconds("swift.renderer.frame.record_to_submit_ms", frame.recordToSubmitNs)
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
            plotMilliseconds("swift.renderer.client_commit_to_render_ms", duration)
        }
        Trace.plot("swift.renderer.client_upload.enqueued", uploadStats.enqueued)
        Trace.plot("swift.renderer.client_upload.coalesced", uploadStats.coalesced)
        Trace.plot("swift.renderer.client_upload.uploaded", uploadStats.uploaded)
        Trace.plot("swift.renderer.client_upload.failed", uploadStats.failed)
        Trace.plot("swift.renderer.client_upload.pending_bytes", uploadStats.pendingBytes)
        Trace.plot(
            "swift.renderer.client_upload.full_size_owned_allocations",
            uploadStats.fullSizeOwnedAllocations)
        Trace.plot(
            "swift.renderer.client_upload.owned_allocation_bytes",
            uploadStats.ownedAllocationBytes)
        Trace.plot(
            "swift.renderer.client_upload.bytes_copied",
            uploadStats.bytesCopied)
    }

    private func publishPresentedFrame(_ presented: PresentedCompositeFrame) {
        let submitToPageflipNs =
            presented.pageflipNs >= presented.atomicCommitAcceptedNs
            ? presented.pageflipNs - presented.atomicCommitAcceptedNs : 0
        Trace.plot("swift.renderer.pageflip.output_id", presented.frame.outputID)
        Trace.plot("swift.renderer.pageflip.frame_serial", presented.frame.frameSerial)
        plotMilliseconds("swift.renderer.frame.submit_to_pageflip_ms", submitToPageflipNs)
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
            plotMilliseconds("swift.renderer.frame.gpu_execution_ms", gpuElapsedNs)
        }
        if let clientAcquireNs = fences.latestClientAcquireSignalNs {
            plotSignedIntervalMilliseconds(
                "swift.renderer.frame.client_acquire_ready_after_submit_ms",
                from: presented.atomicCommitAcceptedNs, to: clientAcquireNs)
            if let renderCompleteNs = fences.renderCompleteNs {
                plotSignedIntervalMilliseconds(
                    "swift.renderer.frame.client_acquire_to_render_complete_ms",
                    from: clientAcquireNs, to: renderCompleteNs)
            }
        }
        if let renderCompleteNs = fences.renderCompleteNs {
            let submitToRenderNs =
                renderCompleteNs >= presented.atomicCommitAcceptedNs
                ? renderCompleteNs - presented.atomicCommitAcceptedNs : 0
            plotSignedIntervalMilliseconds(
                "swift.renderer.frame.submit_to_render_complete_ms",
                from: presented.atomicCommitAcceptedNs, to: renderCompleteNs)
            if let gpuElapsedNs = fences.gpuElapsedNs {
                plotMilliseconds(
                    "swift.renderer.frame.gpu_queue_residual_ms",
                    submitToRenderNs >= gpuElapsedNs ? submitToRenderNs - gpuElapsedNs : 0)
            }
            plotSignedIntervalMilliseconds(
                "swift.renderer.frame.render_complete_to_pageflip_ms",
                from: renderCompleteNs, to: presented.pageflipNs)
        }
        for commitToRenderNs in presented.frame.clientCommitToRenderNs {
            let clientCommitToPageflipNs = saturatingSum([
                commitToRenderNs, presented.frame.recordToSubmitNs, submitToPageflipNs,
            ])
            plotMilliseconds(
                "swift.renderer.client_commit_to_pageflip_ms",
                clientCommitToPageflipNs)
        }
    }

    /// Route the presenter's scanout submissions, page flips, and discarded
    /// flips to the presentation sink, folding presenter telemetry on the way.
    private func installPresentationReports(_ runtime: DRMScanoutPresenter) {
        runtime.onOutputSubmitted = {
            [weak self]
            outputID, outputGeneration, submissionID, frameSerial,
            acceptedNs, sampledIOSurfaceIDs in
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
            self.presentationSink?.outputSubmitted(
                OutputSubmission(
                    outputID: outputID, outputGeneration: outputGeneration,
                    submissionID: submissionID,
                    sampledIOSurfaceIDs: sampledIOSurfaceIDs,
                    directScanout: frameSerial == 0,
                    compiledPipelines: frameSerial == 0
                        ? 0 : self.presenter?.renderer.lastFrameCompiledPipelines ?? 0))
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
            self.presentationSink?.outputPresented(
                OutputPresentation(
                    outputID: outputID, outputGeneration: outputGeneration,
                    submissionID: submissionID, presentationNs: presentationNs,
                    sequence: sequence, variableRefresh: variableRefresh, readyNs: readyNs))
        }
        runtime.onCursorPresented = { [weak self] outputID, presentationNs in
            self?.presentationSink?.outputCursorPresented(
                outputID: outputID, presentationNs: presentationNs)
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

    package func installSurfaceRetirement(
        _ retired: @escaping @MainActor (UInt32) -> Void
    ) {
        presenter?.renderer.onSurfaceBufferRetired = { retired(UInt32(truncatingIfNeeded: $0)) }
    }

    /// Set the session-lock composition, per output: the raw context ids of the
    /// mapped ext-session-lock surfaces to composite over the opaque ground while
    /// locked. nil = unlocked. The render core restricts each output's scanout to
    /// these contexts — the single choke point for the `locked` invariant.
    package func setLockComposition(_ perOutput: [UInt64: Set<UInt32>]?) {
        presenter?.renderer.setLockComposition(perOutput)
    }

    /// Push this frame's per-output direct-scanout candidates, built by the
    /// composition root from the live window model. The backend evaluates each against
    /// its cached primary-plane formats and promotes eligible buffers during presentation.
    package func setScanoutCandidates(_ perOutput: [UInt64: ScanoutCandidate]) {
        presenter?.setScanoutCandidates(perOutput)
    }

    /// Upload a new cursor image to every output's hardware cursor plane.
    /// The composition root calls this only when the cursor image changes.
    package func setCursorImage(
        pixels: [UInt8], width: UInt32, height: UInt32, hotspotX: Int32, hotspotY: Int32
    ) {
        presenter?.setCursorImage(
            pixels: pixels, width: width, height: height,
            hotspotX: hotspotX, hotspotY: hotspotY)
    }

    /// Update the live pointer position for the hardware cursor plane. Called each
    /// frame; re-places the plane on the next commit with no upload.
    package func setCursorPosition(x: Double, y: Double) {
        presenter?.setCursorPosition(x: x, y: y)
    }

    package func showsCursorOnPlane(outputID: UInt64) -> Bool {
        presenter?.showsCursorOnPlane(outputID: outputID) ?? false
    }

    package func commitCursor(outputID: UInt64, x: Double, y: Double) -> Bool {
        guard let presenter else { return false }
        presenter.setCursorPosition(x: x, y: y)
        return presenter.commitCursor(outputID: outputID)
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
