package import CompositorDisplayPlanning
internal import DmaBufLayout
package import FramePlanning
package import NucleusGraphics
package import NucleusRendering
import Glibc
import CompositorDrmC
internal import RenderModel
package import Renderer
package import RendererVulkan
import Tracy
internal import Vulkan
internal import VulkanC

/// Facts about one primary-plane attempt. Never retain the candidate.
package struct ScanoutDecision: Sendable, Equatable {
    package var reason = "no-candidate"
    package var copy = false
    package var planeConversion = false
    package var cursorPlane = false
    package var linkLimit: Int?
}

/// A frame the display's atomic commit accepted.
package struct AcceptedOutputFrame: Sendable {
    package let submissionID: UInt64
    /// The composed frame's serial; nil for a client buffer on the plane.
    package let frameSerial: UInt64?
    /// When the commit returned, on `CLOCK_MONOTONIC`.
    package let acceptedNs: UInt64
    package let contributions: [FrameContribution]
}

/// What one attempt at an output's frame did. Only a submitted frame was
/// accepted, and only a composed one has telemetry.
package struct OutputRenderResult {
    package var outcome: OutputRenderOutcome
    package var accepted: AcceptedOutputFrame?
    package var telemetry: RenderFrameTelemetry?
}

@MainActor
extension DRMScanoutPresenter {
    /// A flip alone does not retire a Graphite submission or its PRIME copy.
    func retireCompletedRenderSyncs() {
        guard !framesAwaitingGpuCompletion.isEmpty else { return }
        let completedSerial = core.pollCompletedSubmissionSerial()
        var ready: [RenderOutputBinding] = []
        framesAwaitingGpuCompletion.removeAll { frame in
            let done = frame.sync.submissionSerial <= completedSerial && frame.sync.copyCompleted
            if let binding = frame.binding, binding.waitingForSlot {
                // Consume a readable fence once. Graphite and the copy
                // fence still independently gate actual reuse.
                var poll = pollfd(fd: frame.sync.syncFd, events: Int16(POLLIN), revents: 0)
                if unsafe done || (poll.fd >= 0 && Glibc.poll(&poll, 1, 0) == 1) {
                    binding.waitingForSlot = false
                    ready.append(binding)
                }
            }
            return done
        }
        for binding in ready where bindings[binding.outputId] === binding {
            onOutputReady?(binding.outputId, binding.generation)
        }
        core.releaseRetiredGpuResources(
            completedSubmissionSerial: completedSerial)
        Trace.plot(
            "swift.renderer.render_syncs_awaiting_gpu_completion",
            UInt64(framesAwaitingGpuCompletion.count))
    }

    package func decision(for outputID: UInt64) -> ScanoutDecision? {
        bindings[outputID]?.decision
    }

    /// Compose and commit `id`'s next frame of the scene the renderer
    /// adopted, or of the scene as it is now.
    package func renderOutput(
        _ id: UInt64, adopted publication: ScenePublication? = nil
    ) -> OutputRenderResult {
        var result = OutputRenderResult(outcome: .failed(.unavailable))
        guard let binding = bindings[id] else { return result }
        binding.decision = ScanoutDecision()
        if binding.drm.props.connMaxBpc != 0 {
            binding.decision.linkLimit = binding.drm.props.linkBitsPerComponent
        }
        defer {
            binding.cursorPlan = .hidden
            binding.accepted = nil
        }
        core.renderWithScanout(backend: self, outputs: [id], adopted: publication) {
            _, outcome, frame in
            result.outcome = outcome
            result.telemetry = frame
        }
        if result.outcome == .failed(.acquisition), binding.waitingForSlot {
            result.outcome = .blocked
        }
        result.accepted = binding.accepted
        return result
    }

    /// The generation of `outputID`'s binding; nil when it has none.
    package func bindingGeneration(of outputID: UInt64) -> UInt64? {
        bindings[outputID]?.generation
    }

    package func setScanoutCandidates(
        _ perOutput: [UInt64: ScanoutCandidate]
    ) {
        scanoutCandidates = perOutput
        for outputID in perOutput.keys {
            guard let eligibility = evaluateScanout(outputID) else { continue }
            let reason = eligibility.reason
            if lastScanoutDecision[outputID] != reason {
                lastScanoutDecision[outputID] = reason
                scanoutEligibilityChangeCount &+= 1
                Trace.plot(
                    "swift.renderer.scanout.eligibility_changes",
                    scanoutEligibilityChangeCount)
                Trace.plot(
                    "swift.renderer.scanout.eligible",
                    UInt64(eligibility.isEligible ? 1 : 0))
                logScanout(
                    "output \(outputID): direct-scanout \(reason)")
            }
        }
        lastScanoutDecision =
            lastScanoutDecision.filter {
                perOutput[$0.key] != nil
            }
    }

    private func currentCandidate(_ outputID: UInt64) -> ScanoutCandidate? {
        guard let binding = bindings[outputID], let offer = scanoutCandidates[outputID],
            offer.matches(generation: binding.generation)
        else { return nil }
        return offer
    }

    func evaluateScanout(
        _ outputID: UInt64
    ) -> ScanoutEligibility? {
        guard let candidate = currentCandidate(outputID),
            let formats = primaryPlaneFormats[outputID]
        else { return nil }
        let eligibility = candidate.evaluate(
            primaryPlaneFormats: formats, storage: driverPolicy.storage)
        guard case .eligible(let clientSurfaceID, _) = eligibility else { return eligibility }
        // A buffer goes to the screen as it is in the space the output shows
        // as it is, and converted where the primary plane's color pipeline
        // can take its conversion.
        let space = core.clientSurfaceColorSpace(candidate.rootClientSurfaceID)
        var planeColor: DrmPlaneColorSolution?
        if core.outputScanoutSpace(outputID) != space {
            guard let solution = planeColorSolution(outputID, space) else {
                return .blockedOutput(.colorConversion)
            }
            planeColor = solution
        }
        return .eligible(rootClientSurfaceID: clientSurfaceID, planeColor: planeColor)
    }

    /// What `outputID`'s primary plane converts a buffer in `space` with;
    /// nil when its pipelines cannot. Solved once per output, space, and
    /// output color pipeline.
    private func planeColorSolution(
        _ outputID: UInt64, _ space: SurfaceColorSpace
    ) -> DrmPlaneColorSolution? {
        guard driverPolicy.allowsPlaneConversion,
            let planes = bindings[outputID]?.drm.colorPipelines,
            let pipeline = core.colorPipeline(outputID: outputID)
        else { return nil }
        if let known = planeColorSolutions[outputID]?[space], known.pipeline == pipeline {
            return known.solution
        }
        let conversion = PlaneColorConversion(from: space, to: pipeline)
        let solution = conversion.flatMap { DrmColorSolver.solve($0, on: planes) }
        planeColorSolutions[outputID, default: [:]][space] = (pipeline, solution)
        logScanout(
            "output \(outputID): "
                + (solution.map { "pipeline \($0.pipeline) converts \(space)" }
                    ?? (conversion == nil
                        ? "no plane takes \(space): it leaves the display's unit cube"
                        : "no pipeline of \(planes.pipelines.map(\.name)) converts \(space)"))
        )
        return solution
    }

    package func updateCursor(outputID: UInt64, image: OutputCursor?) -> Bool {
        guard let binding = bindings[outputID] else { return false }
        let previous = binding.cursor.desired?.generation
        guard binding.cursor.update(image) else { return false }
        if previous != image?.generation { binding.cursorPlane?.invalidateImage() }
        cursorPresentDirty.insert(outputID)
        return true
    }

    package func cursorComposition(_ outputID: UInt64) -> CursorComposition {
        guard let binding = bindings[outputID] else { return .init() }
        return CursorComposition(previous: binding.cursor.composed, image: binding.cursorPlan.image)
    }

    /// The final pass applies gamma-control ramps, of one size on every
    /// output.
    package func gammaRampSize(outputID: UInt64) -> UInt32 {
        bindings[outputID] == nil ? 0 : UInt32(OutputGammaRamp.size)
    }

    @discardableResult
    package func applyGamma(
        outputID: UInt64, red: [UInt16], green: [UInt16], blue: [UInt16]
    ) -> Bool {
        guard bindings[outputID] != nil else { return false }
        return core.applyGammaRamp(outputID: outputID, red: red, green: green, blue: blue)
    }

    package func clearGamma(outputID: UInt64) {
        core.setOutputGammaRamp(outputID: outputID, nil)
    }

    /// Whether `outputID` shows the cursor on its hardware plane.
    package func showsCursorOnPlane(outputID: UInt64) -> Bool {
        guard let binding = bindings[outputID] else { return false }
        return binding.cursorPlane != nil && binding.cursor.canCommitPlaneAlone
    }

    /// Commit `outputID`'s cursor plane alone at the current cursor
    /// position. Returns false when the output is mid-flip, not yet
    /// scanning out, or the kernel rejects the commit.
    package func commitCursor(outputID: UInt64) -> Bool {
        guard backendState.admitsPresentation,
            let binding = bindings[outputID],
            binding.drm.lifecycleState == .active,
            !staleBindings.contains(outputID), binding.cursor.canCommitPlaneAlone,
            let plane = binding.cursorPlane
        else { return false }
        let plan = binding.cursor.plan { plane.prepare($0) }
        guard plan.image == nil else { return false }
        let result = binding.drm.commitCursor(plan.plane)
        guard result == 0 else {
            if result == -EINVAL || result == -ENOSPC || result == -ERANGE {
                binding.cursor.rejectPlane()
            }
            return false
        }
        binding.cursor.accept(plan)
        cursorPresentDirty.remove(outputID)
        return true
    }

    package func wantsPresent(
        _ outputID: UInt64
    ) -> Bool {
        cursorPresentDirty.contains(outputID)
            || forcedPresentOutputIDs.contains(outputID)
    }

    package func forcePresent(outputID: UInt64) {
        forcedPresentOutputIDs.insert(outputID)
    }

    /// Capture the next frame `outputID` scans out, as its CRTC's writeback
    /// connector writes it: the pixels the display controller composes,
    /// cursor plane included. `completion` runs once with the frame, or with
    /// nil when the commit fails or the output goes away. The frame arrives
    /// from ``handleDrmEvents()`` once the controller finished writing it,
    /// which on a controller that composes on the CPU is well after the flip.
    /// A newer capture of the same output replaces a pending one.
    /// Returns false, without calling `completion`, when the output has no
    /// writeback connector.
    package func captureNextScannedOutFrame(
        outputID: UInt64, completion: @escaping @MainActor (WritebackFrame?) -> Void
    ) -> Bool {
        guard let binding = bindings[outputID], binding.drm.writeback != nil,
            let capture = WritebackCapture.make(
                gbm: gbm, device: drmDevice, width: binding.drm.width,
                height: binding.drm.height, completion: completion)
        else { return false }
        writebackRequests.updateValue(capture, forKey: outputID)?.abandon()
        forcedPresentOutputIDs.insert(outputID)
        return true
    }

    /// The pending capture of `outputID`, as the next commit carries it.
    private func writebackRequest(_ outputID: UInt64) -> DrmAtomicOutputState.WritebackRequest? {
        writebackRequests[outputID].map {
            DrmAtomicOutputState.WritebackRequest(
                framebufferID: $0.framebuffer.id,
                outFencePointer: UInt64(UInt(bitPattern: unsafe $0.outFence)))
        }
    }

    /// The commit that carried `outputID`'s pending capture was accepted or
    /// refused.
    private func noteWritebackCommitted(_ outputID: UInt64, accepted: Bool) {
        guard let capture = writebackRequests.removeValue(forKey: outputID) else { return }
        if accepted {
            writebacksAwaitingFlip[outputID] = capture
        } else {
            capture.abandon()
        }
    }

    package func presentableOutputIDs() -> [UInt64] {
        bindings.keys.sorted()
    }

    package func isReadyToPresent(
        _ outputID: UInt64
    ) -> Bool {
        retireCompletedRenderSyncs()
        guard backendState.admitsPresentation,
            let binding = bindings[outputID],
            binding.drm.lifecycleState.admitsScanoutCommit
        else { return false }
        return true
    }

    /// The scanout format is the output's, not the content's: the final pass
    /// converts the accumulator, whatever its range, into the output's color
    /// state.
    package func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}

    /// The primary plane converts a composition in sRGB, written at ten bits
    /// or more so its own steps stay finer than the display's, where its
    /// color pipeline can take the conversion from sRGB.
    package func convertsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool {
        var solution: DrmPlaneColorSolution?
        if contentRange == .standard, let binding = bindings[outputID],
            binding.scanoutBitsPerComponent >= 10
        {
            solution = planeColorSolution(outputID, .sRGB)
        }
        compositionPlaneColors[outputID] = solution
        if solution != nil, planeConvertedCompositions.insert(outputID).inserted {
            rendererDrmLog.info("output \(outputID): the primary plane converts the composition")
        } else if solution == nil, planeConvertedCompositions.remove(outputID) != nil {
            rendererDrmLog.info("output \(outputID): the final pass converts the composition")
        }
        return solution != nil
    }

    package func acquireTarget(
        _ outputID: UInt64
    ) -> VulkanFrameTarget? {
        guard backendState.admitsPresentation,
            let binding = bindings[outputID],
            binding.drm.lifecycleState.admitsScanoutCommit,
            binding.recording == nil
        else { return nil }
        guard let reservation = binding.slots.reserve() else {
            // On a failed PRIME submission the render itself is the last
            // writer. After a failed export the signal is still available.
            // If export remains unavailable, report acquisition failure
            // for bounded recovery instead of parking with no wake source.
            binding.waitingForSlot = framesAwaitingGpuCompletion.contains { frame in
                guard frame.binding === binding else { return false }
                if frame.sync.syncFd < 0 {
                    let signal = frame.sync.copy == nil ? frame.copyWait : nil
                    guard frame.sync.exportSyncFd(from: signal) else { return false }
                }
                var poll = pollfd(fd: frame.sync.syncFd, events: Int16(POLLIN), revents: 0)
                return unsafe Glibc.poll(&poll, 1, 0) == 0
            }
            return nil
        }
        binding.waitingForSlot = false
        guard
            let frame = CompositeFrame(
                binding: binding, reservation: reservation, device: core.gpu.device)
        else {
            logScanout(
                "output \(outputID): failed to allocate required explicit render fence")
            return nil
        }
        binding.recording = frame
        return target(for: binding, frame: frame)
    }

    package func finalPassTarget(_ outputID: UInt64) -> FinalPassHistory.Target? {
        guard let binding = bindings[outputID], let slot = binding.recording?.reservation.buffer,
            slot.crossDevice == nil
        else { return nil }
        return binding.finalPassHistory.target(for: slot)
    }

    func target(for binding: RenderOutputBinding, frame: CompositeFrame) -> VulkanFrameTarget {
        let slot = frame.reservation.buffer
        // A copied frame signals its copy, which signals the fence KMS waits on.
        return VulkanFrameTarget(
            image: slot.imageHandle,
            width: binding.width,
            height: binding.height,
            format: binding.format,
            tiling:
                VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: slot.hasSubmitted ? VK_IMAGE_LAYOUT_GENERAL : VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: binding.queueFamily,
            hasAlpha: false,
            kind: slot.crossDevice == nil ? .drmScanout : .drmScanoutCopySource,
            signalSemaphore: frame.copyWait?.semaphore ?? frame.sync.semaphore)
    }

    package func didSubmitTarget(
        _ outputID: UInt64
    ) -> Bool {
        guard let binding = bindings[outputID], let frame = binding.recording else { return false }
        return finalize(binding, frame: frame, clientSurfaces: core.lastFrameAcquiredSurfaceIDs)
    }

    func finalize(_ binding: RenderOutputBinding, frame: CompositeFrame, clientSurfaces: [UInt64])
        -> Bool
    {
        let outputID = binding.outputId
        let sync = frame.sync
        let slot = frame.reservation.buffer
        precondition(sync.submissionSerial == 0 && core.lastSubmittedSerial != 0)
        sync.submissionSerial = core.lastSubmittedSerial
        slot.hasSubmitted = slot.crossDevice == nil
        framesAwaitingGpuCompletion.append(frame)
        Trace.plot(
            "swift.renderer.render_syncs_awaiting_gpu_completion",
            UInt64(framesAwaitingGpuCompletion.count))
        var copied = true
        if let crossDevice = slot.crossDevice, let wait = frame.copyWait {
            let submission = crossDevice.copy.submit(
                source: slot.buffer.image, destination: crossDevice.destination.owner,
                width: UInt32(binding.width), height: UInt32(binding.height),
                waitingOn: wait, signal: sync.completion)
            sync.copy = submission.map { (crossDevice.copy, $0) }
            copied = submission != nil
            // The render signaled a binary semaphore that no copy waited on.
            // Keep it in this frame, never signal it on the next one.
            if !copied { slot.copyWait = nil }
        }
        guard copied, sync.exportSyncFd() else {
            logScanout(
                "output \(outputID): "
                    + (copied ? "vkGetSemaphoreFdKHR failed" : "the frame's copy was refused"))
            _ = renderer.takeAcquireFenceDiagnostics(
                for: clientSurfaces)
            return false
        }
        sync.attachClientAcquireFenceDiagnostics(
            renderer.takeAcquireFenceDiagnostics(
                for: clientSurfaces))
        return true
    }

    package func discardAcquiredTarget(
        _ outputID: UInt64
    ) {
        bindings[outputID]?.recording = nil
    }

    package func present(_ outputID: UInt64) -> Bool {
        guard let binding = bindings[outputID], let frame = binding.recording else { return false }
        binding.recording = nil
        let slot = frame.reservation.buffer
        let sync = frame.sync
        guard backendState.admitsPresentation, sync.syncFd >= 0 else {
            noteWritebackCommitted(outputID, accepted: false)
            return false
        }
        let cursor = binding.cursorPlan.plane
        let needsModeset = !binding.drm.active
        let writeback = writebackRequest(outputID)
        // A converted fullscreen client composes through the final pass, and
        // the display still follows its cadence.
        let vrr = binding.drm.requestedVrr(
            clientFillsOutput: currentCandidate(outputID)?.clientFillsOutput ?? false)
        let planeColor = compositionPlaneColors.removeValue(forKey: outputID)
        let result = binding.drm.commitScanout(
            retaining: frame.reservation,
            fbId: slot.fbId,
            requestedVrr: vrr,
            modeset: needsModeset,
            requiresTest: binding.cursor.composed != nil && cursor.reservation != nil,
            inFenceFd: sync.syncFd,
            cursor: cursor,
            writeback: writeback,
            planeColor: planeColor
        ) {
            backendState.admitsPresentation && bindings[outputID] === binding
                && !staleBindings.contains(outputID)
        }
        if cursor.reservation != nil
            && (result == -EINVAL || result == -ENOSPC || result == -ERANGE)
        {
            // Never retry the same framebuffer with the cursor missing.
            // Compose it into a fresh image on the bounded frame retry.
            binding.cursor.rejectPlane()
            cursorPresentDirty.insert(outputID)
            logScanout(
                "output \(outputID): atomic combination refused rc=\(result), composing the cursor")
            return false
        }
        noteWritebackCommitted(outputID, accepted: result == 0)
        if result == 0 {
            binding.decision.copy = slot.crossDevice != nil
            binding.decision.planeConversion = planeColor != nil
            binding.decision.cursorPlane = cursor.reservation != nil
            binding.cursor.accept(binding.cursorPlan)
            let acceptedNs = rendererMonotonicNowNs()
            let presentationSubmissionID =
                allocatePresentationSubmissionID()
            binding.pendingSubmissionSerial =
                sync.submissionSerial
            binding.pendingPresentationSubmissionID =
                presentationSubmissionID
            binding.pendingRenderSync = sync
            sync.closeSyncFd()
            cursorPresentDirty.remove(outputID)
            forcedPresentOutputIDs.remove(outputID)
            binding.accepted = AcceptedOutputFrame(
                submissionID: presentationSubmissionID, frameSerial: sync.submissionSerial,
                acceptedNs: acceptedNs, contributions: core.lastFrameContributions)
        } else {
            logScanout(
                "output \(outputID): atomic scanout commit failed rc=\(result) errno=\(rendererErrno()) modeset=\(needsModeset)"
            )
        }
        return result == 0
    }

    package func didPresentFrame() {}

    package func tryDirectScanout(
        _ outputID: UInt64
    ) -> UInt64? {
        guard backendState.admitsPresentation,
            let binding = bindings[outputID],
            binding.drm.lifecycleState.admitsScanoutCommit
        else { return nil }
        // Freeze the output pass before either promotion or recording.
        binding.cursorPlan = binding.cursor.plan { binding.cursorPlane?.prepare($0) }
        guard binding.cursorPlan.image == nil else {
            binding.decision.reason = "software-cursor"
            return nil
        }
        guard let eligibility = evaluateScanout(outputID) else { return nil }
        guard case .eligible(let clientSurfaceID, let planeColor) = eligibility,
            clientSurfaceID != 0
        else {
            binding.decision.reason = eligibility.reason
            return nil
        }
        binding.decision.reason = "framebuffer-unavailable"
        let framebufferID = clientScanoutFramebuffer(clientSurfaceID: clientSurfaceID)
        guard framebufferID != 0,
            let clientBuffer =
                clientScanoutBuffers[clientSurfaceID]
        else { return nil }

        let vrr = binding.drm.requestedVrr(clientFillsOutput: true)
        let result = binding.drm.commitScanout(
            retaining: clientBuffer,
            fbId: framebufferID,
            requestedVrr: vrr,
            modeset: !binding.drm.active,
            requiresTest: true,
            inFenceFd: clientBuffer.acquireFenceFd,
            cursor: binding.cursorPlan.plane,
            writeback: writebackRequest(outputID),
            planeColor: planeColor
        ) {
            backendState.admitsPresentation && bindings[outputID] === binding
                && !staleBindings.contains(outputID)
                && clientScanoutBuffers[clientSurfaceID] === clientBuffer
        }
        guard result == 0 else {
            binding.decision.reason = "promotion-\(binding.drm.lastAttempt)-rejected"
            // Composition carries the same capture and its own acquire.
            return nil
        }
        binding.decision.reason = "direct"
        // The plane can replace a composed cursor without recording its
        // removal in any of the compositor's images.
        binding.finalPassHistory.invalidate()
        binding.decision.planeConversion = planeColor != nil
        binding.decision.cursorPlane = binding.cursorPlan.plane.reservation != nil
        noteWritebackCommitted(outputID, accepted: true)
        binding.cursor.accept(binding.cursorPlan)

        let acceptedNs = rendererMonotonicNowNs()
        let presentationSubmissionID =
            allocatePresentationSubmissionID()
        binding.pendingSubmissionSerial = 0
        binding.pendingPresentationSubmissionID =
            presentationSubmissionID
        binding.pendingRenderSync = nil
        renderer.noteScannedOutDirectly(clientSurfaceID)
        cursorPresentDirty.remove(outputID)
        forcedPresentOutputIDs.remove(outputID)
        // The framebuffer holds the import the surface's texture does.
        binding.accepted = AcceptedOutputFrame(
            submissionID: presentationSubmissionID, frameSerial: nil, acceptedNs: acceptedNs,
            contributions: [
                .direct(
                    clientSurfaceID: clientSurfaceID,
                    content: core.clientContent(clientSurfaceID: clientSurfaceID),
                    width: binding.drm.width, height: binding.drm.height)
            ])
        return clientSurfaceID
    }
}
