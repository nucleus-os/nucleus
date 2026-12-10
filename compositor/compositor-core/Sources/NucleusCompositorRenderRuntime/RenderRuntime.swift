import Glibc
package import NucleusAppHostProtocols
package import NucleusCompositorRendererLinux
package import NucleusCompositorServer
internal import NucleusLayers
import NucleusRenderHost
package import NucleusRenderModel
internal import NucleusRenderer
import Tracy

// The executable-owned render-runtime owner: brings up the Swift render path over a
// DRM master fd, drives per-frame rendering, and routes client-buffer uploads,
// DRM events, and session pause/resume into the shared retained tree.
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
package final class RenderRuntime {
    package struct OutputInfo: Sendable, Equatable {
        package let topologyGeneration: UInt64
        package let id: UInt64
        package let pixelWidth: UInt32
        package let pixelHeight: UInt32
        package let refreshMhz: Int32
        package let physicalWidthMM: Int32
        package let physicalHeightMM: Int32
        package let crtcID: UInt32
        package let primaryPlaneID: UInt32
        package let cursorPlaneID: UInt32
    }
    package struct OutputTopologyProposal: Sendable, Equatable {
        package let generation: UInt64
        package let outputs: [OutputInfo]
    }
    private unowned let server: NucleusCompositorServer
    private var renderer: DRMScanoutPresenter?
    private weak var retainedStore: RetainedTreeStore?
    private var telemetryCorrelator = PresentationTelemetryCorrelator()

    package init(server: NucleusCompositorServer) {
        self.server = server
    }

    /// Bring up the Swift render runtime over the DRM master fd and install the
    /// Swift-direct commit sink (transactions fold into the shared retained tree).
    /// Returns false when the GPU/GBM stack is unavailable. Idempotent.
    package func bringUp(
        drmDeviceFd: Int32,
        dmabufMainDevice: UInt64,
        enableValidation: Bool,
        store: RetainedTreeStore,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) -> Bool {
        if let renderer {
            server.renderService = renderer
            return true
        }
        guard
            let runtime = DRMScanoutPresenter.create(
                drmDeviceFd: drmDeviceFd,
                enableValidation: enableValidation,
                store: store,
                resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink)
        else { return false }
        telemetryCorrelator = PresentationTelemetryCorrelator()
        runtime.dmabufMainDevice = dmabufMainDevice
        renderer = runtime
        retainedStore = store
        server.renderService = runtime
        return true
    }

    /// The render device and its driver, once brought up.
    package var renderDeviceDescription: String? {
        renderer?.deviceDescription
    }

    /// Discover and globally allocate every connected DRM output without changing
    /// live KMS bindings. The composition root applies the returned proposal.
    package func proposeOutputTopology() -> OutputTopologyProposal? {
        guard let proposal = renderer?.proposeConnectedOutputTopology() else {
            return nil
        }
        return OutputTopologyProposal(
            generation: proposal.generation,
            outputs: proposal.outputs.map {
                OutputInfo(
                    topologyGeneration: $0.topologyGeneration,
                    id: $0.id, pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight,
                    refreshMhz: $0.refreshMhz, physicalWidthMM: $0.physicalWidthMM,
                    physicalHeightMM: $0.physicalHeightMM,
                    crtcID: $0.crtcID, primaryPlaneID: $0.primaryPlaneID,
                    cursorPlaneID: $0.cursorPlaneID)
            })
    }

    /// Apply one member of the current topology proposal.
    package func applyProposedOutput(
        _ output: OutputInfo,
        logicalX: Double, logicalY: Double,
        logicalWidth: Double, logicalHeight: Double,
        fractionalScale: Double,
        adaptiveSync: Bool? = nil
    ) -> Bool {
        renderer?.applyProposedOutput(
            RendererOutputInfo(
                topologyGeneration: output.topologyGeneration,
                id: output.id,
                pixelWidth: output.pixelWidth,
                pixelHeight: output.pixelHeight,
                refreshMhz: output.refreshMhz,
                physicalWidthMM: output.physicalWidthMM,
                physicalHeightMM: output.physicalHeightMM,
                crtcID: output.crtcID,
                primaryPlaneID: output.primaryPlaneID,
                cursorPlaneID: output.cursorPlaneID),
            logicalX: logicalX, logicalY: logicalY,
            logicalWidth: logicalWidth, logicalHeight: logicalHeight,
            fractionalScale: fractionalScale,
            adaptiveSync: adaptiveSync) ?? false
    }

    /// Whether an output is currently set to drive variable refresh.
    package func adaptiveSyncEnabled(outputID: UInt64) -> Bool {
        renderer?.adaptiveSyncEnabled(outputID: outputID) ?? false
    }

    @discardableResult
    package func retireOutput(
        _ outputID: UInt64
    ) -> RendererRetirementResult {
        renderer?.retireOutput(outputID) ?? .complete
    }

    @discardableResult
    package func retireOutputs(
        _ outputIDs: Set<UInt64>
    ) -> RendererRetirementResult {
        renderer?.retireOutputs(outputIDs) ?? .complete
    }

    package func commitProposedTopology(
        generation: UInt64, appliedOutputIDs: Set<UInt64>
    ) {
        renderer?.commitProposedTopology(
            generation: generation, appliedOutputIDs: appliedOutputIDs)
    }

    /// Drain pending DRM events (page-flip completions) on the master fd. Called
    /// from the reactor's DRM-readiness handler.
    package func handleDrmEvents() {
        renderer?.handleDrmEvents()
    }

    /// Suspend the render session on VT-switch-away (drop DRM master + cancel
    /// pending flips).
    @discardableResult
    package func pauseSession() -> RendererRetirementResult {
        renderer?.pauseSessionChecked() ?? .complete
    }

    /// Resume the render session on VT-switch-back (reacquire DRM master).
    @discardableResult
    package func resumeSession() -> Bool {
        renderer?.resumeSessionChecked() ?? false
    }

    package func prepareShutdown() -> RendererRetirementResult {
        renderer?.prepareShutdown() ?? .complete
    }

    /// Render + flip every output in `presentations` with pending damage, each
    /// with animations evaluated at the presentation its frame targets,
    /// earliest first. Returns true if any output flipped this vblank.
    package func renderOutputs(_ presentations: [UInt64: UInt64]) -> Bool {
        guard !presentations.isEmpty else { return false }
        guard let runtime = renderer else { return false }
        return Trace.zone("renderer.client_upload_and_frame", color: Trace.Color.green) {
            var rendered = false
            for (outputID, presentNs) in presentations.sorted(by: { $0.value < $1.value }) {
                _ = Trace.zone("renderer.evaluate_animations", color: Trace.Color.blue) {
                    runtime.store.evaluateAnimations(atPresentationNs: presentNs)
                }
                if runtime.renderReadyOutputs(outputIDs: [outputID]) { rendered = true }
            }
            for frame in runtime.takeFrameTelemetry() {
                if let accepted = telemetryCorrelator.noteFrame(frame) {
                    publishAcceptedFrame(accepted, uploadStats: runtime.clientUploadStats)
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

    /// Install the present-report seam on the render backend: `submitted` fires per
    /// output on an accepted scanout commit, `presented` on its page-flip completion
    /// with the kernel flip timestamp (ns), vblank sequence, and whether the flip
    /// was timed by variable refresh rather than the mode's fixed rate. The composition root wires
    /// these to the output's `DisplayLink` present-id accounting, the session-lock
    /// present ack, and the client frame/feedback tick. Call after `bringUp`.
    package func installPresentReport(
        submitted:
            @escaping @MainActor (
                _ outputID: UInt64,
                _ outputGeneration: UInt64,
                _ submissionID: UInt64,
                _ sampledIOSurfaceIDs: [UInt64],
                _ directScanout: Bool
            ) -> Void,
        presented:
            @escaping @MainActor (
                _ outputID: UInt64,
                _ outputGeneration: UInt64,
                _ submissionID: UInt64,
                _ presentationNs: UInt64,
                _ sequence: UInt64,
                _ variableRefresh: Bool
            ) -> Void,
        discarded:
            @escaping @MainActor (
                _ outputID: UInt64,
                _ outputGeneration: UInt64,
                _ submissionID: UInt64
            ) -> Void
    ) {
        renderer?.onOutputSubmitted = {
            [weak self]
            outputID, outputGeneration, submissionID, frameSerial,
            acceptedNs, sampledIOSurfaceIDs in
            guard let self else { return }
            if let accepted = self.telemetryCorrelator.noteSubmission(
                outputID: outputID, frameSerial: frameSerial,
                atomicCommitAcceptedNs: acceptedNs),
                let stats = self.renderer?.clientUploadStats
            {
                self.publishAcceptedFrame(accepted, uploadStats: stats)
            }
            // Direct scanout submits a client buffer with no composite
            // frame, so it carries frame serial zero.
            submitted(
                outputID, outputGeneration, submissionID,
                sampledIOSurfaceIDs, frameSerial == 0)
        }
        renderer?.onOutputPresented = {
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
            presented(
                outputID, outputGeneration, submissionID,
                presentationNs, sequence, variableRefresh)
        }
        renderer?.onOutputPresentationDiscarded = {
            [weak self]
            outputID, outputGeneration, submissionID, frameSerial in
            guard let self else { return }
            self.telemetryCorrelator.discard(
                outputID: outputID, frameSerial: frameSerial)
            discarded(outputID, outputGeneration, submissionID)
        }
    }

    package func installSurfaceRetirement(
        _ retired: @escaping @MainActor (UInt32) -> Void
    ) {
        renderer?.onSurfaceBufferRetired = { retired(UInt32(truncatingIfNeeded: $0)) }
    }

    /// Set the session-lock composition, per output: the raw context ids of the
    /// mapped ext-session-lock surfaces to composite over the opaque ground while
    /// locked. nil = unlocked. The render core restricts each output's scanout to
    /// these contexts — the single choke point for the `locked` invariant.
    package func setLockComposition(_ perOutput: [UInt64: Set<UInt32>]?) {
        renderer?.setLockComposition(perOutput)
    }

    /// Push this frame's per-output direct-scanout candidates, built by the
    /// composition root from the live window model. The backend evaluates each against
    /// its cached primary-plane formats and promotes eligible buffers during presentation.
    package func setScanoutCandidates(_ perOutput: [UInt64: ScanoutCandidate]) {
        renderer?.setScanoutCandidates(perOutput)
    }

    /// Upload a new cursor image to every output's hardware cursor plane.
    /// The composition root calls this only when the cursor image changes.
    package func setCursorImage(
        pixels: [UInt8], width: UInt32, height: UInt32, hotspotX: Int32, hotspotY: Int32
    ) {
        renderer?.setCursorImage(
            pixels: pixels, width: width, height: height,
            hotspotX: hotspotX, hotspotY: hotspotY)
    }

    /// Update the live pointer position for the hardware cursor plane. Called each
    /// frame; re-places the plane on the next commit with no upload.
    package func setCursorPosition(x: Double, y: Double) {
        renderer?.setCursorPosition(x: x, y: y)
    }

    /// Whether any layer in the authoritative Swift tree has an in-flight animation.
    /// The frame-demand path reads this to keep driving frames while animations
    /// advance.
    package var hasActiveAnimations: Bool {
        retainedStore?.hasActiveAnimations ?? false
    }

    /// Whether some output has yet to present the scene's latest values: an
    /// animation that completed on one output's frame still has to reach the
    /// others.
    package var hasUnpresentedScene: Bool {
        retainedStore?.presentDirty ?? false
    }

    /// Tear down after every KMS output retired transactionally.
    package func shutdown() {
        server.renderService = nil
        guard let runtime = renderer else { return }
        runtime.shutdown()
        clearRuntimeOwner()
    }

    /// Tear down after the composition root has closed/revoked the primary DRM
    /// device. Kernel scanout references ended at close, so the full renderer
    /// graph is released instead of intentionally leaked.
    package func shutdownAfterDrmDeviceLoss() {
        server.renderService = nil
        guard let runtime = renderer else { return }
        runtime.shutdownAfterDrmDeviceLoss()
        clearRuntimeOwner()
    }

    /// Revoke renderer access to the borrowed primary-node descriptor before
    /// the session owner closes it. Resource destructors subsequently skip DRM
    /// ioctls while retaining their userspace objects until kernel close ends
    /// scanout ownership.
    package func revokeDrmDevice() {
        renderer?.revokeDrmDevice()
    }

    private func clearRuntimeOwner() {
        renderer = nil
        retainedStore = nil
        telemetryCorrelator = PresentationTelemetryCorrelator()
    }
}
