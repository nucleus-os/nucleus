internal import CompositorDisplayPlanning
import Drm
import Glibc
import CompositorDrmC
package import NucleusRendering
internal import Renderer
import Tracy

/// One output topology generation: its KMS pipeline, its cursor, and the
/// commit awaiting its flip.
final class DisplayBinding {
    /// What the frame being drawn shows besides the scene, settled before the
    /// drawing starts and unchanged until its commit.
    struct FrameState {
        let cursor: OutputCursor?
        let cursorPlan: CursorPlan
        /// One client's window fills the output, whose cadence variable
        /// refresh follows.
        let clientFillsOutput: Bool
    }

    /// A frame the kernel accepted, until it flips.
    struct AcceptedFrame {
        let submissionID: UInt64
        let acceptedNs: UInt64
        /// The composed frame's serial, and the fence that signals it drawn.
        /// Nil for a client's buffer.
        let composedSerial: UInt64?
        let drawn: SyncFile?
    }

    let outputID: UInt64
    /// Names the binding in flips and replies, so one that outlives it is
    /// told from its replacement's.
    let generation: UInt64
    let drm: DrmOutput
    let cursorPlane: DrmCursorPlane?
    var cursor = CursorPresentation()
    /// Nil while no frame is being drawn.
    var frame: FrameState?
    /// Another frame was asked for while one was being drawn, and waits to
    /// hear that it can be asked for again.
    var refusedFrame = false
    /// The frame whose flip is next.
    var pending: AcceptedFrame?
    /// The commit of the cursor plane alone whose flip is next, as its asker
    /// named it.
    var pendingCursor: UInt64?
    var presentationEvents = DrmPresentationEventState()

    init(outputID: UInt64, generation: UInt64, drm: DrmOutput, cursorPlane: DrmCursorPlane?) {
        self.outputID = outputID
        self.generation = generation
        self.drm = drm
        self.cursorPlane = cursorPlane
    }
}

/// The display half of DRM presentation: one display device's outputs, their
/// planes and atomic commits, page flips, the hardware cursor, and captures of
/// what a controller scans out. It shows frames the renderer offers and
/// answers each; it draws nothing and knows no GPU.
///
/// LIFETIME: a framebuffer retains its buffer and the DRM device, and a
/// buffer the GBM device, so releasing this releases its graph in any order.
/// The only explicit step is the atomic commit that disables the outputs.
@MainActor
@safe package final class DRMDisplayDevice {
    /// The primary node the session displays on, opened through the seat.
    let device: DrmDeviceLifetime
    var fd: Int32 { device.fileDescriptor }
    /// GBM on the display device.
    let gbm: GbmDeviceLifetime
    let caps: DrmCaps
    private let clock: DrmPresentationClock
    let driverPolicy: DisplayDriverPolicy
    /// Counts references to the device's buffer handles, so two buffers that
    /// share a dma-buf don't close each other's.
    let gemHandles: GemHandleTable

    var state: DrmBackendState = .resuming
    private(set) var bindings: [UInt64: DisplayBinding] = [:]
    package var bindingGenerations: [UInt64: UInt64] { bindings.mapValues(\.generation) }
    /// Bindings a session resume found still held: their kernel state is
    /// unknown after another DRM master ran, so they attach again.
    private(set) var staleBindings: Set<UInt64> = []
    private var nextBindingGeneration: UInt64 = 0
    private var nextSubmissionID: UInt64 = 1
    /// A commit borrows its flip token, so a late callback for a replaced
    /// binding must still find it. These go with the device.
    private var retiredFlipTokens: [DrmPageFlipToken] = []

    /// The assignments applied last. Discovery keeps them where they remain
    /// valid.
    var appliedTopology: OutputTopologySnapshot?
    var nextTopologyGeneration: UInt64 = 1
    /// What discovery found and proposed last, until some of it is applied.
    var pendingTopology: (inventory: DrmTopologyInventory, result: DrmTopologyPlanningResult)?

    /// Captures waiting for their output's next commit, captures whose
    /// commit awaits its flip, and flipped captures the controller is still
    /// writing.
    private var writebackRequests: [UInt64: WritebackCapture] = [:]
    private var writebacksAwaitingFlip: [UInt64: WritebackCapture] = [:]
    private var writebacksBeingWritten: [UInt64: WritebackCapture] = [:]

    /// A frame flipped.
    var onFlip: ((ScanoutFlip) -> Void)?
    /// A commit of the cursor plane alone flipped. The time is nil when the
    /// kernel reported none a presentation can carry.
    var onCursorFlip: ((_ commit: UInt64, _ outputID: UInt64, _ time: ScanoutFlip.Time?) -> Void)?
    /// The binding `generation` of `outputID` takes commits again.
    var onReady: ((_ outputID: UInt64, _ generation: UInt64) -> Void)?

    init(
        device: DrmDeviceLifetime, gbm: GbmDeviceLifetime, caps: DrmCaps,
        gemHandles: GemHandleTable, driverPolicy: DisplayDriverPolicy
    ) {
        self.device = device
        self.gbm = gbm
        self.caps = caps
        self.gemHandles = gemHandles
        self.driverPolicy = driverPolicy
        clock = DrmPresentationClock(kernelUsesMonotonic: caps.timestampMonotonic)
        if !driverPolicy.allowsPlaneConversion {
            logScanout("primary plane conversion unqualified, using the final pass")
        }
    }

    /// The driver's largest cursor, or 64×64 when it names none.
    var cursorPlaneSize: (width: UInt32, height: UInt32) {
        (
            caps.cursorWidth > 0 ? UInt32(caps.cursorWidth) : 64,
            caps.cursorHeight > 0 ? UInt32(caps.cursorHeight) : 64
        )
    }

    /// The device's `dev_t`, which names it to clients.
    var deviceID: UInt64? {
        var status = stat()
        guard unsafe fstat(fd, &status) == 0 else { return nil }
        return UInt64(status.st_rdev)
    }

    // MARK: - Bindings

    /// Discover the pipeline `assignment` names and the properties a commit
    /// sets on it, driven at `mode`. Nothing the output shows changes.
    func makeBinding(
        outputID: UInt64, assignment: DrmPipelineAssignment, mode: DrmModeInfo,
        vrrCapable: Bool, attachment: OutputAttachment
    ) throws(OutputAttachFailure) -> DisplayBinding {
        guard let modeBlobID = mode.createModeBlob(fd: fd) else { throw .modeRejected }
        let generation = nextBindingGeneration
        nextBindingGeneration += 1
        let cursorPlaneID = assignment.cursorPlaneID?.rawValue ?? 0
        guard
            let drm = DrmOutput.discover(
                device: device,
                connectorId: assignment.connectorID.rawValue,
                crtcId: assignment.crtcID.rawValue,
                planeId: assignment.primaryPlaneID.rawValue,
                cursorPlaneId: cursorPlaneID,
                modeBlobId: modeBlobID,
                width: UInt32(mode.hdisplay),
                height: UInt32(mode.vdisplay),
                vrrCapable: vrrCapable,
                adaptiveSync: attachment.adaptiveSync,
                hdr: attachment.color.hdr,
                onPageFlip: { [weak self] event in
                    self?.noteFlip(outputID, generation, event)
                }
            )
        else {
            _ = drmModeDestroyPropertyBlob(fd, modeBlobID)
            throw .missingAtomicProperties
        }
        guard drm.supportsInFence else { throw .missingRenderFence }
        if attachment.color.hdr != nil, drm.hdrMetadataBlobId == 0 {
            throw .hdrUnavailable(
                drm.props.connHdrOutputMetadata == 0 || drm.props.colorspaceBT2020 == nil
                    ? "the connector has no HDR_OUTPUT_METADATA or BT2020_RGB Colorspace"
                    : "the kernel refused the HDR metadata")
        }
        let cursorPlane = DrmCursorPlane.create(
            gbm: gbm,
            planeId: cursorPlaneID,
            planeFormats: collectPlaneFormats(fd: fd, planeId: cursorPlaneID),
            crtcId: drm.crtcId,
            props: drm.cursorProps,
            width: cursorPlaneSize.width,
            height: cursorPlaneSize.height)
        return DisplayBinding(
            outputID: outputID, generation: generation, drm: drm, cursorPlane: cursorPlane)
    }

    /// What the renderer needs to know of `binding`'s planes.
    func planeFacts(of binding: DisplayBinding) -> DisplayPlaneFacts {
        DisplayPlaneFacts(
            formats: collectPlaneFormats(fd: fd, planeId: binding.drm.planeId),
            colorPipelines: driverPolicy.allowsPlaneConversion ? binding.drm.colorPipelines : nil,
            linkBitsPerComponent: binding.drm.props.linkBitsPerComponent)
    }

    /// Show `binding`'s output through it from now on.
    func install(_ binding: DisplayBinding) {
        bindings[binding.outputID] = binding
        staleBindings.remove(binding.outputID)
    }

    /// Let go of a binding whose output is disabled.
    func remove(_ binding: DisplayBinding) {
        let outputID = binding.outputID
        retiredFlipTokens.append(binding.drm.flipToken)
        bindings[outputID] = nil
        staleBindings.remove(outputID)
        writebackRequests.removeValue(forKey: outputID)?.abandon()
        writebacksAwaitingFlip.removeValue(forKey: outputID)?.abandon()
        writebacksBeingWritten.removeValue(forKey: outputID)?.abandon()
    }

    /// Every binding's kernel state became unknown.
    func distrustBindings() { staleBindings = Set(bindings.keys) }

    /// Whether an output is currently set to drive variable refresh.
    ///
    /// Reports the policy in force rather than the last committed frame's
    /// decision: VRR is engaged per frame on direct-scanout eligibility, so the
    /// per-frame value would flicker in a display tool for reasons that have
    /// nothing to do with configuration.
    package func adaptiveSyncEnabled(outputID: UInt64) -> Bool {
        guard let binding = bindings[outputID] else { return false }
        return binding.drm.vrr.capable && binding.drm.vrr.policy != .disabled
    }

    // MARK: - Frames

    /// Settle what `outputID` shows besides the scene of its next frame: the
    /// cursor and where it goes, and whether that or a capture needs a frame
    /// by itself. Nil while the output takes no commit or another of its
    /// frames is being drawn; `onReady` follows. `finishFrame` ends it.
    func beginFrame(
        outputID: UInt64, requestID: UInt64, cursor: OutputCursor?, candidate: ScanoutCandidate?
    ) -> ScanoutFrameRequest? {
        guard state.admitsPresentation, let binding = bindings[outputID],
            binding.drm.lifecycleState.admitsScanoutCommit
        else { return nil }
        guard binding.frame == nil else {
            binding.refusedFrame = true
            return nil
        }
        // A locked output takes no promotion and still shows its cursor.
        let plan = binding.cursor.plan(cursor) { binding.cursorPlane?.prepare($0) }
        binding.frame = .init(
            cursor: cursor, cursorPlan: plan,
            clientFillsOutput: candidate?.clientFillsOutput ?? false)
        return ScanoutFrameRequest(
            outputID: outputID, generation: binding.generation, requestID: requestID,
            cursor: CursorComposition(previous: binding.cursor.composed, image: plan.image),
            wantsPresent: binding.cursor.needsPresent(of: cursor)
                || writebackRequests[outputID] != nil,
            candidate: candidate)
    }

    /// Nothing more comes of `request`. A binding that replaced the one it was
    /// for has its own frame, which this leaves alone.
    func finishFrame(_ request: ScanoutFrameRequest) {
        guard let binding = bindings[request.outputID], binding.generation == request.generation
        else { return }
        binding.frame = nil
        guard binding.refusedFrame else { return }
        binding.refusedFrame = false
        // After a commit, its flip says so.
        if state.admitsPresentation, binding.drm.lifecycleState.admitsScanoutCommit {
            onReady?(binding.outputID, binding.generation)
        }
    }

    /// Commit `offer` to its output's planes, with the cursor `beginFrame`
    /// settled. An accepted frame flips later. A refused one leaves the output
    /// as it was, as does one drawn for a binding that is gone.
    func show(_ offer: ScanoutOffer) -> ScanoutAnswer {
        let zone = Trace.beginZone("display.commit")
        defer { zone.end() }
        let answer = commit(offer)
        if Trace.enabled {
            Trace.plot("frame.request_id", offer.requestID)
            Trace.plot("frame.output", offer.outputID)
            switch answer {
            case .accepted(let accepted): Trace.plot("frame.submission", accepted.submissionID)
            // A closed set of reasons, none of which names a client.
            case .refused(let reason): Trace.plot("frame.refusal.\(reason)", UInt64(1))
            }
        }
        return answer
    }

    private func commit(_ offer: ScanoutOffer) -> ScanoutAnswer {
        let outputID = offer.outputID
        guard let binding = bindings[outputID], binding.generation == offer.generation else {
            return .refused("binding")
        }
        guard state.admitsPresentation, let frame = binding.frame else {
            // Composition carries the capture a client's buffer does not.
            if !offer.isClientBuffer { noteWritebackCommitted(outputID, accepted: false) }
            return .refused("authorization")
        }
        let buffer: AnyObject
        let framebufferID: UInt32
        let fence: SyncFile?
        switch offer.image {
        case .composed(let reservation, let rendered):
            buffer = reservation
            framebufferID = reservation.buffer.fbId
            fence = rendered
        case .client(let client, _):
            buffer = client
            framebufferID = client.framebufferId()
            fence = client.acquireFence
            guard framebufferID != 0 else { return .refused("framebuffer-unavailable") }
        }
        let cursor = frame.cursorPlan.plane
        let needsModeset = !binding.drm.active
        let result = binding.drm.commitScanout(
            retaining: buffer,
            fbId: framebufferID,
            // A converted fullscreen client composes through the final pass,
            // and the display still follows its cadence.
            requestedVrr: binding.drm.requestedVrr(
                clientFillsOutput: offer.isClientBuffer || frame.clientFillsOutput),
            modeset: needsModeset,
            requiresTest: offer.isClientBuffer
                || (binding.cursor.composed != nil && cursor.reservation != nil),
            inFenceFd: fence?.fileDescriptor ?? -1,
            cursor: cursor,
            writeback: writebackRequest(outputID),
            planeColor: offer.planeColor
        ) {
            state.admitsPresentation && bindings[outputID] === binding
                && !staleBindings.contains(outputID)
        }
        if offer.isClientBuffer {
            guard result == 0 else {
                return .refused("promotion-\(binding.drm.lastAttempt)-rejected")
            }
        } else if cursor.reservation != nil
            && (result == -EINVAL || result == -ENOSPC || result == -ERANGE)
        {
            // Never retry the same framebuffer with the cursor missing.
            // Compose it into a fresh image on the bounded frame retry.
            binding.cursor.rejectPlane(for: frame.cursor)
            logScanout(
                "output \(outputID): atomic combination refused rc=\(result), composing the cursor")
            return .refused("cursor-plane")
        }
        noteWritebackCommitted(outputID, accepted: result == 0)
        guard result == 0 else {
            logScanout(
                "output \(outputID): atomic scanout commit failed rc=\(result) errno=\(rendererErrno()) modeset=\(needsModeset)"
            )
            return .refused("commit")
        }
        binding.cursor.accept(frame.cursor, as: frame.cursorPlan)
        let accepted = AcceptedScanout(
            submissionID: nextSubmissionID, acceptedNs: rendererMonotonicNowNs(),
            showsCursorOnPlane: cursor.reservation != nil)
        nextSubmissionID += 1
        binding.pending = .init(
            submissionID: accepted.submissionID, acceptedNs: accepted.acceptedNs,
            composedSerial: offer.composedSerial,
            drawn: offer.isClientBuffer ? nil : fence)
        return .accepted(accepted)
    }

    // MARK: - Cursor

    /// Whether `outputID` can show `image` by its hardware plane alone.
    package func showsCursorOnPlane(_ image: OutputCursor?, outputID: UInt64) -> Bool {
        guard let binding = bindings[outputID] else { return false }
        return binding.cursorPlane != nil && binding.cursor.canCommitPlaneAlone(image)
    }

    /// Commit `outputID`'s cursor plane alone, showing `image`; its flip names
    /// `commit`. Returns false when the output is mid-flip or not yet scanning
    /// out, a frame being drawn carries the cursor settled for it, or the
    /// kernel rejects the commit.
    package func commitCursor(
        _ commit: UInt64, showing image: OutputCursor?, outputID: UInt64
    ) -> Bool {
        guard state.admitsPresentation,
            let binding = bindings[outputID], binding.frame == nil,
            binding.drm.lifecycleState == .active,
            !staleBindings.contains(outputID), binding.cursor.canCommitPlaneAlone(image),
            let plane = binding.cursorPlane
        else { return false }
        let plan = binding.cursor.plan(image) { plane.prepare($0) }
        guard plan.image == nil else { return false }
        let result = binding.drm.commitCursor(plan.plane)
        guard result == 0 else {
            if result == -EINVAL || result == -ENOSPC || result == -ERANGE {
                binding.cursor.rejectPlane(for: image)
            }
            return false
        }
        binding.cursor.accept(image, as: plan)
        binding.pendingCursor = commit
        return true
    }

    // MARK: - Flips

    /// Drain the device's page-flip events, and complete the captures the
    /// controllers finished writing.
    package func handleEvents() {
        _ = DrmEventPump.dispatchIfReady(fd: fd)
        writebacksBeingWritten = writebacksBeingWritten.filter { !$0.value.finishIfWritten() }
    }

    /// Complete only the commit carried by this exact binding and kernel
    /// page-flip token. Stale generations cannot rotate or notify a
    /// replacement binding.
    private func noteFlip(_ outputID: UInt64, _ generation: UInt64, _ event: DrmPageFlipEvent) {
        guard let binding = bindings[outputID], binding.generation == generation else { return }
        guard binding.drm.notePageFlipComplete() else {
            rendererDrmLog.warning(
                "output \(outputID) generation \(generation): ignored duplicate or late page flip")
            return
        }
        let time = binding.presentationEvents.accept(event, clock: clock).map {
            ScanoutFlip.Time(timestampNs: $0.timestampNs, sequence: $0.sequence)
        }
        defer { onReady?(outputID, generation) }
        if let commit = binding.pendingCursor {
            binding.pendingCursor = nil
            onCursorFlip?(commit, outputID, time)
            return
        }
        if let capture = writebacksAwaitingFlip.removeValue(forKey: outputID),
            !capture.finishIfWritten()
        {
            writebacksBeingWritten.updateValue(capture, forKey: outputID)?.abandon()
        }
        guard let pending = binding.pending else { return }
        binding.pending = nil
        if time == nil {
            rendererDrmLog.warning(
                "output \(outputID) generation \(generation): rejected page flip "
                    + "timestamp=\(event.timestampNs) sequence=\(event.sequence)")
        }
        onFlip?(
            ScanoutFlip(
                outputID: outputID, outputGeneration: generation,
                submissionID: pending.submissionID, frameSerial: pending.composedSerial,
                time: time,
                // One flip is in flight per output, so the committed VRR state
                // is the completed flip's.
                variableRefresh: binding.drm.vrr.enabled,
                acceptedNs: pending.acceptedNs,
                renderCompleteNs: pending.drawn?.signalTimestampNs()))
    }

    // MARK: - Writeback

    /// Capture the next frame `outputID` scans out, as its CRTC's writeback
    /// connector writes it: the pixels the display controller composes,
    /// cursor plane included. That frame presents even when it shows nothing
    /// new. `completion` runs once with the frame, or with nil when the commit
    /// fails or the output goes away. The frame arrives from
    /// `handleEvents` once the controller finished writing it, which on
    /// a controller that composes on the CPU is well after the flip. A newer
    /// capture of the same output replaces a pending one. Returns false,
    /// without calling `completion`, when the output has no writeback
    /// connector.
    package func captureNextScannedOutFrame(
        outputID: UInt64, completion: @escaping @MainActor (WritebackFrame?) -> Void
    ) -> Bool {
        guard let binding = bindings[outputID], binding.drm.writeback != nil,
            let capture = WritebackCapture.make(
                gbm: gbm, device: device, width: binding.drm.width,
                height: binding.drm.height, completion: completion)
        else { return false }
        writebackRequests.updateValue(capture, forKey: outputID)?.abandon()
        return true
    }

    /// The fences that signal once a controller wrote a flipped capture, for
    /// the reactor: no page flip follows to wake it.
    package var awaitedFences: [Int32] {
        writebacksBeingWritten.values.map { unsafe $0.outFence.pointee }.filter { $0 >= 0 }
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
}
