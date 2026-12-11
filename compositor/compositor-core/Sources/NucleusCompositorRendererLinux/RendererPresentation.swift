import NucleusCompositorDrmC
internal import NucleusRenderer

@MainActor
extension DRMScanoutPresenter {
    func allocatePresentationSubmissionID() -> UInt64 {
        let id = nextPresentationSubmissionID
        nextPresentationSubmissionID &+= 1
        if nextPresentationSubmissionID == 0 {
            nextPresentationSubmissionID = 1
        }
        return id
    }

    /// Complete only the submission carried by this exact output generation and
    /// kernel page-flip token. Stale generations cannot rotate or notify a
    /// replacement binding.
    func notePageFlipComplete(
        _ outputID: UInt64,
        _ generation: UInt64,
        _ event: DrmPageFlipEvent
    ) {
        guard let binding = bindings[outputID],
            binding.generation == generation
        else { return }
        let cursorOnly = binding.drm.pendingCursorOnly
        guard binding.drm.notePageFlipComplete() else {
            rendererDrmLog.warning(
                "output \(outputID) generation \(generation): ignored duplicate or late page flip")
            return
        }
        let normalizedEvent = binding.presentationEvents.accept(
            event, clock: presentationClock)
        if cursorOnly {
            if let normalizedEvent {
                onCursorPresented?(
                    outputID, normalizedEvent.timestampNs, normalizedEvent.sequence)
            }
            return
        }
        if let capture = writebacksAwaitingFlip.removeValue(forKey: outputID),
            !capture.finishIfWritten()
        {
            writebacksBeingWritten.updateValue(capture, forKey: outputID)?.abandon()
        }
        let submissionSerial = binding.pendingSubmissionSerial
        let presentationSubmissionID =
            binding.pendingPresentationSubmissionID
        binding.pendingSubmissionSerial = 0
        binding.pendingPresentationSubmissionID = 0
        var telemetry =
            submissionSerial != 0
            ? binding.pendingRenderSync?.takeFenceTelemetry()
                ?? CompositeFenceTelemetry()
            : CompositeFenceTelemetry()
        if submissionSerial != 0 {
            telemetry.gpuElapsedNs =
                core.takeCompletedSubmissionGpuElapsedNs(
                    submissionSerial)
            core.releaseRetiredGpuResources(
                completedSubmissionSerial: submissionSerial)
            if let sync = binding.pendingRenderSync {
                retainRenderSyncUntilGpuCompletion(
                    sync,
                    submissionSerial: submissionSerial)
            }
        }
        binding.pendingRenderSync = nil
        retireCompletedRenderSyncs()
        scanoutSurfaces.flipCompleted(output: outputID)

        guard let normalizedEvent else {
            rendererDrmLog.warning(
                "output \(outputID) generation \(generation): rejected page flip "
                    + "timestamp=\(event.timestampNs) sequence=\(event.sequence)")
            onOutputPresentationDiscarded?(
                outputID,
                binding.generation,
                presentationSubmissionID,
                submissionSerial)
            return
        }
        onOutputPresented?(
            outputID,
            binding.generation,
            presentationSubmissionID,
            submissionSerial,
            normalizedEvent.timestampNs,
            normalizedEvent.sequence,
            // One flip is in flight per output, so the committed VRR state
            // is the completed flip's.
            binding.drm.vrr.enabled,
            telemetry)
    }

    package func handleDrmEvents() {
        _ = DrmEventPump.dispatchIfReady(fd: drmDeviceFd)
        retireCompletedRenderSyncs()
        writebacksBeingWritten = writebacksBeingWritten.filter { !$0.value.finishIfWritten() }
    }
}
