internal import CompositorDisplayPlanning
import CompositorDrmC
import Drm
internal import FrameExecution
import Glibc
internal import NucleusRendering
import Tracy

/// One output's KMS pipeline, from the modeset that starts it to the one that
/// disables it, and the commit awaiting its flip.
final class DisplayBinding {
    /// A frame the kernel accepted, until it flips.
    struct AcceptedFrame {
        let timed: Bool
        let submissionID: UInt64
        let acceptedNs: UInt64
        /// The composed frame's serial, and the fence that signals it drawn.
        /// Nil for a client's buffer.
        let composedSerial: UInt64?
        let drawn: SyncFile?
    }

    /// A frame offered before the CRTC could take it: it waits to be drawn,
    /// or for a commit of the cursor plane alone to flip.
    struct WaitingFrame {
        var timingRefused = false
        let offer: ScanoutOffer
        let commit: FrameCommit
        let earliestNs: UInt64?
        let offeredNs: UInt64
        let answer: (ScanoutAnswer) -> Void

        func requestedVrr(on output: DrmOutput) -> Bool {
            output.requestedVrr(
                clientFillsOutput: offer.isClientBuffer
                    ? commit.clientSpansOutput : commit.clientFillsOutput)
        }

        /// Signal once every image of the frame is drawn.
        var fences: [SyncFile] {
            let image: SyncFile? =
                switch offer.image {
                case .composed(_, let fence): fence
                case .client(let client, _): client.acquireFence
                }
            return [image, offer.cover?.fence].compactMap(\.self)
        }
        /// Those that have yet to.
        var undrawn: [SyncFile] { fences.filter { !$0.hasSignaled } }
    }

    let outputID: UInt64
    /// Names the binding in frames, flips and replies, so one that outlives
    /// it is told from its replacement's.
    let generation: UInt64
    let drm: DrmOutput
    var supportsTimedMotion = false
    var images = DrmImageRequests()
    var visibility = DrmVisibility()
    let cursorPlane: DrmCursorPlane?
    /// The vblank period of its mode, the shortest at variable refresh.
    let refreshNs: UInt64
    let blankNs: UInt64
    /// Another DRM master may have changed what the kernel holds of it. It
    /// shows nothing more, and its output needs a new one.
    var isStale = false
    /// The frame whose flip is next.
    var pending: AcceptedFrame?
    var waiting: WaitingFrame?
    var cursor = PlaneCursor()
    /// What the last frame's commit has the cursor over it converted with.
    var cursorColor: PlaneColorConversion?
    /// A commit of the cursor plane alone is next to flip.
    var cursorFlipPending = false
    /// When that commit was made.
    var cursorCommittedNs: UInt64 = 0
    /// The kernel was busy with the last commit of the cursor plane alone,
    /// which waits until then to try again.
    var cursorHeldUntilNs: UInt64?
    var presentationEvents = DrmPresentationEventState()
    var retraceProbe = DrmRetraceProbe()
    var refreshRequest = DrmRefreshRequest()
    var refreshDemand = false
    var phase: ScanoutPhase?
    private(set) var phaseSinceNs: UInt64 = 0

    func resetPhase() {
        phase = nil
        phaseSinceNs = rendererMonotonicNowNs()
        refreshRequest = DrmRefreshRequest()
    }

    func phaseNs(at now: UInt64) -> UInt64? {
        if !drm.vrr.enabled, let phase, phase.current(at: now) { return phase.timestampNs }
        return drm.props.crtcObserve == 0 ? vblanks.lastNs : nil
    }
    var vblanks = VblankPhase()
    /// The capture that waits for a commit, the one whose commit awaits its
    /// flip, and the flipped one that the controller still writes.
    var waitingCapture: WritebackCapture?
    var committedCapture: WritebackCapture?
    var writtenCapture: WritebackCapture?

    init(
        outputID: UInt64, generation: UInt64, drm: DrmOutput, cursorPlane: DrmCursorPlane?,
        refreshNs: UInt64, blankNs: UInt64
    ) {
        self.outputID = outputID
        self.generation = generation
        self.drm = drm
        self.cursorPlane = cursorPlane
        self.refreshNs = refreshNs
        self.blankNs = blankNs
    }

    // Count unresolved observations even on device loss. Never await an
    // image just to finish logging the binding.
    deinit {
        if images.requested > 0 {
            rendererDrmLog.info(
                "image observations output=\(outputID) generation=\(generation)"
                    + " requested=\(images.requested) projected=\(images.projected)"
                    + " noClock=\(images.noClock) noStart=\(images.noStart)"
                    + " unsupported=\(images.unsupported) applyFailed=\(images.applyFailed)"
                    + " rasterMiss=\(images.rasterMiss) expired=\(images.expired)"
                    + " outstanding=\(images.outstanding)")
        }
    }

    /// When the cursor plane may commit alone, from `nowNs`.
    func cursorCommitNs(nowNs: UInt64) -> UInt64 {
        cursor.commitNs(
            nowNs: nowNs, lastFlipNs: phaseNs(at: nowNs), refreshNs: refreshNs,
            variableRefresh: drm.vrr.enabled)
    }

    /// Answer the flipped capture if the controller wrote it by now.
    func finishWrittenCapture() {
        if writtenCapture?.finishIfWritten() == true { writtenCapture = nil }
    }
}

/// What the planes of one output scan out together. They let go of it together.
private final class CoveredBuffer {
    private let client: AnyObject
    private let cover: ScanoutOffer.Cover

    init(under cover: ScanoutOffer.Cover, client: AnyObject) {
        self.client = client
        self.cover = cover
    }
}

/// The display half of DRM presentation: one display device's outputs, their
/// planes and atomic commits, page flips, the hardware cursor, and captures of
/// what a controller scans out. It shows frames the renderer offers and
/// answers each, and moves the cursor the desktop authorizes. It draws
/// nothing and knows no GPU. It hears that a frame is drawn as it hears a
/// flip, from a descriptor it sleeps on: only a modeset, which changes or ends
/// an output, blocks its thread.
///
/// Only its `DisplayOwner` calls it, on its thread.
///
/// LIFETIME: a framebuffer retains its buffer and the DRM device, and a
/// buffer the GBM device, so releasing this releases its graph in any order.
/// The only explicit step is the atomic commit that disables the outputs.
@safe final class DRMDisplayDevice {
    /// The primary node the session displays on, opened through the seat.
    private let device: DrmDeviceLifetime
    private var fd: Int32 { device.fileDescriptor }
    /// GBM on the display device.
    let gbm: GbmDeviceLifetime
    /// The driver's largest cursor, or 64×64 when it names none.
    private let cursorPlaneSize: CursorPlaneSize
    private let clock: DrmPresentationClock
    private let driverPolicy: DisplayDriverPolicy

    private(set) var bindings: [UInt64: DisplayBinding] = [:]
    /// Bindings that show nothing yet, by generation.
    private var prepared: [UInt64: DisplayBinding] = [:]
    private let commitIDs = DrmCommitIDs()
    private var nextRefreshCookie: UInt64 = 1

    /// The session is paused or ends: nothing is shown until `resume`.
    private(set) var isSuspended = false
    /// Who waits for every output to be disabled.
    private var suspensions: [OwedAnswer<RendererRetirementResult>] = []
    /// Who waits for the displays to show without color programs.
    private var colorClearings: [OwedAnswer<RendererRetirementResult>] = []
    private var isLost = false

    /// Hears what happens unasked, on this thread.
    var report: @Sendable (DisplayReport) -> Void = { _ in }

    init(
        device: DrmDeviceLifetime, gbm: GbmDeviceLifetime, caps: DrmCaps,
        driverPolicy: DisplayDriverPolicy
    ) {
        self.device = device
        self.gbm = gbm
        cursorPlaneSize = CursorPlaneSize(
            width: caps.cursorWidth > 0 ? UInt32(caps.cursorWidth) : 64,
            height: caps.cursorHeight > 0 ? UInt32(caps.cursorHeight) : 64)
        clock = DrmPresentationClock(kernelUsesMonotonic: caps.timestampMonotonic)
        self.driverPolicy = driverPolicy
    }

    // MARK: - Bindings

    /// Discover the pipeline `request` names and the properties a commit sets
    /// on it. Nothing the output shows changes.
    func prepare(_ request: BindingRequest) throws(OutputAttachFailure) -> PreparedBinding {
        let outputID = request.outputID
        let generation = request.generation
        let assignment = request.assignment
        let mode = request.mode
        let attachment = request.attachment
        guard let modeBlobID = mode.createModeBlob(fd: fd) else { throw .modeRejected }
        let cursorPlaneID = assignment.cursorPlaneID?.rawValue ?? 0
        guard
            let drm = DrmOutput.discover(
                device: device,
                connectorId: assignment.connectorID.rawValue,
                crtcId: assignment.crtcID.rawValue,
                planeId: assignment.primaryPlaneID.rawValue,
                cursorPlaneId: cursorPlaneID,
                overlayPlaneId: assignment.overlayPlaneID?.rawValue ?? 0,
                modeBlobId: modeBlobID,
                width: UInt32(mode.hdisplay),
                height: UInt32(mode.vdisplay),
                vrrCapable: request.vrrCapable,
                adaptiveSync: attachment.adaptiveSync,
                hdr: attachment.color.hdr,
                commitIDs: commitIDs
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
        prepared[generation] = DisplayBinding(
            outputID: outputID, generation: generation, drm: drm, cursorPlane: cursorPlane,
            refreshNs: mode.vblankPeriodNs, blankNs: mode.verticalBlankNs)
        prepared[generation]?.supportsTimedMotion = driverPolicy.supportsTimedMotion(
            fd: fd, mode: mode)
        let color = attachment.color
        func converting(_ pipelines: DrmPlaneColorPipelines?) -> DrmPlaneColorPipelines? {
            pipelines.flatMap { driverPolicy.converts(on: $0) ? $0 : nil }
        }
        let colorPipelines = converting(drm.colorPipelines)
        return PreparedBinding(
            outputID: outputID, generation: generation, width: drm.width, height: drm.height,
            planes: DisplayPlaneFacts(
                formats: collectPlaneFormats(fd: fd, planeId: drm.planeId),
                colorPipelines: colorPipelines,
                linkBitsPerComponent: drm.props.linkBitsPerComponent,
                decoding: driverPolicy.decoding(
                    drm.props.planeDecoding, through: colorPipelines),
                overlay: drm.overlayPlane.map {
                    .init(
                        formats: collectPlaneFormats(fd: fd, planeId: $0.planeId),
                        colorPipelines: converting($0.colorPipelines))
                }),
            cursorPlane: cursorPlane == nil ? nil : cursorPlaneSize,
            vrrCapable: drm.vrr.capable, writesBack: drm.writeback != nil,
            linkLimit: drm.props.connMaxBpc != 0 ? drm.props.linkBitsPerComponent : nil,
            description: "connector \(drm.connectorId): attached \(drm.width)x\(drm.height) "
                + "crtc=\(drm.crtcId) primary_plane=\(drm.planeId) "
                + "overlay_plane=\(drm.overlayPlane?.planeId ?? 0) "
                + "explicit_render_fence=\(drm.supportsInFence) "
                + "link_bpc=\(drm.props.linkBitsPerComponent) "
                + (color.hdr != nil
                    ? "hdr10 sdr_white=\(Int(color.luminance.referenceWhite)) " : "")
                + "color_pipelines=\(drm.colorPipelines?.pipelines.map(\.name) ?? []) "
                + "plane_conversion=\(colorPipelines != nil) "
                + "output_curve=\(colorPipelines?.hasOutputCurve == true)")
    }

    /// Let go of the prepared bindings no output took, but those named `kept`.
    func discardPrepared(keeping kept: Set<UInt64> = []) {
        prepared = prepared.filter { kept.contains($0.key) }
    }

    /// Show an output through its prepared binding `generation`, whose first
    /// frame is the modeset.
    func attach(_ generation: UInt64) throws(OutputAttachFailure) {
        guard !isSuspended else { throw .backendInactive }
        guard let binding = prepared[generation] else { throw .staleProposal }
        guard bindings[binding.outputID] == nil else { throw .priorFlipPending }
        prepared[generation] = nil
        bindings[binding.outputID] = binding
    }

    /// Whether the device takes `change`. An active CRTC outside it keeps its
    /// kernel state, so the driver's shared-resource check includes its
    /// bandwidth as well.
    func takes(_ change: DeviceModeset) -> Bool {
        modeset(change)?.validates(fd: fd, flags: drmModeAtomicAllowModeset) ?? false
    }

    /// Apply `change` in one blocking modeset. `.draining` changed nothing: an
    /// output it retires has yet to flip.
    func apply(_ change: DeviceModeset) -> RendererRetirementResult {
        let retiring = change.disabled.union(change.shown.map(\.outputID)).sorted()
            .compactMap { bindings[$0] }
        guard !isSuspended else { return .failed }
        guard !retiring.contains(where: \.drm.pageFlipPending) else { return .draining }
        // No userspace event token crosses this ioctl. The buffers are held
        // through it, and by the renderer through the GPU's completion, even
        // where the kernel rejects the change.
        guard let request = modeset(change),
            request.commit(fd: fd, flags: drmModeAtomicAllowModeset) == 0
        else { return .failed }
        for binding in retiring {
            precondition(binding.drm.beginRetirement())
            binding.drm.noteScanoutDisabled()
            remove(binding)
        }
        for shown in change.shown {
            guard let binding = prepared.removeValue(forKey: shown.generation) else {
                preconditionFailure("the modeset showed a binding nobody prepared")
            }
            binding.drm.noteBlockingModeset(retaining: shown.buffer)
            bindings[shown.outputID] = binding
        }
        return .complete
    }

    /// The commit that disables what `change` disables and shows the first
    /// buffer of each new binding, once it is drawn.
    private func modeset(_ change: DeviceModeset) -> AtomicRequestBuilder? {
        guard var builder = AtomicRequestBuilder() else { return nil }
        for outputID in change.disabled.sorted() {
            guard let binding = bindings[outputID] else { continue }
            guard binding.drm.addAtomicState(.disabled, into: &builder) else { return nil }
        }
        for shown in change.shown {
            let state = DrmAtomicOutputState.Active(
                framebufferID: shown.buffer.buffer.fbId,
                inFenceFD: shown.drawn?.fileDescriptor ?? -1,
                vrrEnabled: false, cursor: nil)
            guard let binding = prepared[shown.generation],
                binding.drm.addAtomicState(.active(state), into: &builder)
            else { return nil }
        }
        return builder
    }

    /// Take `preference` for the variable refresh of the binding `generation`
    /// of `outputID`. Its next commit follows it.
    func setAdaptiveSync(_ preference: Bool?, outputID: UInt64, generation: UInt64) {
        binding(outputID, generation)?.drm.vrr.setAdaptiveSync(preference)
    }

    private func binding(_ outputID: UInt64, _ generation: UInt64) -> DisplayBinding? {
        guard let binding = bindings[outputID], binding.generation == generation else {
            return nil
        }
        return binding
    }

    // MARK: - Retirement

    /// Disable the outputs `outputIDs` and those whose binding is stale, all
    /// or none, with one commit. It never waits: `.draining` means that a flip
    /// is outstanding or the kernel busy, and the outputs take no more frames
    /// until a later call disables them.
    func retire(_ outputIDs: Set<UInt64>) -> RendererRetirementResult {
        let retiring = bindings.values
            .filter { $0.isStale || outputIDs.contains($0.outputID) }
            .sorted { $0.outputID < $1.outputID }
        guard !retiring.isEmpty else { return .complete }
        let result = disable(retiring)
        if result == .complete { for binding in retiring { remove(binding) } }
        return result
    }

    /// Show nothing from now on, and disable every output once its last frame
    /// flipped. `answer` hears whether that worked. If it did not, the
    /// bindings stay, and what they show with them.
    func suspend(_ answer: OwedAnswer<RendererRetirementResult>) {
        isSuspended = true
        suspensions.append(answer)
        for binding in bindings.values { refuseWaiting(binding, "authorization") }
    }

    /// Take no more frames, and clear the color programs once the last one
    /// flipped, while the outputs go on showing it: another session is about
    /// to take the display, and the device is revoked before anyone hears of
    /// it. `suspend` or `showAgain` follows.
    func clearColor(_ answer: OwedAnswer<RendererRetirementResult>) {
        isSuspended = true
        colorClearings.append(answer)
        for binding in bindings.values { refuseWaiting(binding, "authorization") }
    }

    /// Take frames again after `clearColor`: no other session took the
    /// display.
    func showAgain() {
        guard suspensions.isEmpty else { return }
        for binding in bindings.values {
            binding.retraceProbe = DrmRetraceProbe()
            binding.resetPhase()
            binding.refreshDemand = false
        }
        isSuspended = false
    }

    private func continueColorClearing() {
        guard !colorClearings.isEmpty,
            isLost || !bindings.values.contains(where: \.drm.pageFlipPending)
        else { return }
        let cleared = !isLost && DrmColorReset.clear(fd: fd) != nil
        for answer in colorClearings { answer.give(cleared ? .complete : .failed) }
        colorClearings = []
    }

    /// Show frames again. The bindings that outlived a suspension are stale.
    func resume() {
        isSuspended = false
        for binding in bindings.values { binding.isStale = true }
    }

    private func continueSuspension() {
        guard !suspensions.isEmpty else { return }
        let result = isLost ? .failed : retire(Set(bindings.keys))
        guard result != .draining else { return }
        if result == .complete, DrmColorReset.clear(fd: fd) == nil {
            rendererDrmLog.error("clearing the display's color failed errno=\(rendererErrno())")
        }
        for answer in suspensions { answer.give(result) }
        suspensions = []
    }

    /// Let go of a binding whose output is disabled.
    private func remove(_ binding: DisplayBinding) {
        binding.visibility.drain(now: rendererMonotonicNowNs(), retiring: true, report: report)
        refuseWaiting(binding, "binding")
        bindings[binding.outputID] = nil
    }

    private func disable(_ retiring: [DisplayBinding]) -> RendererRetirementResult {
        var commitErrno: Int32 = 0
        var diagnosticLines: [String] = []
        let result = retireDrmOutputs(retiring.map(\.drm)) { disabling in
            guard var builder = AtomicRequestBuilder() else {
                commitErrno = ENOMEM
                return .rejected(errno: commitErrno)
            }
            for output in disabling {
                guard output.addAtomicState(.disabled, into: &builder) else {
                    commitErrno = EINVAL
                    return .rejected(errno: commitErrno)
                }
            }
            guard
                builder.validates(
                    fd: fd,
                    flags: drmModeAtomicAllowModeset)
            else {
                let code = rendererErrno()
                commitErrno = code == 0 ? EINVAL : code
                diagnosticLines = builder.diagnosticLines()
                return .rejected(errno: commitErrno)
            }
            let rc = builder.commit(
                fd: fd,
                flags: drmModeAtomicAllowModeset)
            diagnosticLines = builder.diagnosticLines()
            guard rc == 0 else {
                let code = rendererErrno()
                commitErrno = code == 0 ? EINVAL : code
                return .rejected(errno: commitErrno)
            }
            return .accepted
        }
        switch result {
        case .draining:
            rendererDrmLog.debug(
                "outputs \(retiring.map(\.outputID)): retirement draining"
                    + (commitErrno == EBUSY
                        ? " after kernel EBUSY"
                        : " pending page flip"))
        case .failed:
            rendererDrmLog.error(
                "outputs \(retiring.map(\.outputID)): atomic retirement failed errno=\(commitErrno)"
            )
            for line in diagnosticLines { rendererDrmLog.error(line) }
        case .complete:
            break
        }
        return result
    }

    // MARK: - Frames

    /// Commit `offer` to its output's planes as `commit` says once it is drawn
    /// and the CRTC takes a commit, and tell `answer`, on this thread, what
    /// became of it. Until then the cursor plane still commits alone, so a
    /// frame still on the GPU does not hold the pointer. An accepted frame
    /// flips later. A refused one leaves the output as it was, as does one
    /// drawn for a binding that is gone.
    func show(
        _ offer: ScanoutOffer, as commit: FrameCommit,
        answer: @escaping (ScanoutAnswer) -> Void
    ) {
        guard let binding = binding(offer.outputID, offer.generation) else {
            answer(.refused(.init(reason: "binding")))
            return
        }
        precondition(binding.waiting == nil, "an output takes one frame at a time")
        let waiting = DisplayBinding.WaitingFrame(
            offer: offer, commit: commit,
            earliestNs: commit.bounds.earliestNs(for: offer.contributions),
            offeredNs: Trace.enabled ? rendererMonotonicNowNs() : 0,
            answer: answer)
        let undrawn = waiting.undrawn
        let now = rendererMonotonicNowNs()
        if !undrawn.isEmpty,
            let deadline = PlaneCursor.presentationNs(
                nowNs: now,
                lastFlipNs: binding.phaseNs(at: now),
                refreshNs: binding.refreshNs, variableRefresh: binding.drm.vrr.enabled)
        {
            // A commit would have the kernel give the fence the vblank it
            // aims at. The display waits for the fence itself instead.
            for fence in undrawn {
                DmaBufSync.setDeadline(syncFile: fence.fileDescriptor, deadline)
            }
        }
        binding.waiting = waiting
        binding.refreshDemand = true
    }

    /// Answer the frame `binding` waits with as refused for `reason`.
    private func refuseWaiting(_ binding: DisplayBinding, _ reason: String) {
        guard let waiting = binding.waiting.take() else { return }
        if !waiting.offer.isClientBuffer { noteCaptureCommitted(binding, accepted: false) }
        binding.cursor.frameAnswered()
        waiting.answer(.refused(.init(reason: reason)))
    }

    /// Commit what `binding` has to show now, and say when to look again: its
    /// frame once drawn, or else its cursor plane alone once due. Nil waits
    /// for a flip, a fence or the desktop.
    private func present(
        _ binding: DisplayBinding, nowNs: UInt64, wait: inout OwnerThread.Wait
    ) -> UInt64? {
        guard !binding.drm.pageFlipPending else { return nil }
        if let waiting = binding.waiting {
            let undrawn = waiting.undrawn
            if !undrawn.isEmpty {
                wait.descriptors += undrawn.map(\.fileDescriptor)
            } else if let hold = ScanoutPhase.deferUntil(
                earliestNs: waiting.earliestNs, now: nowNs,
                phase: binding.drm.vrr.enabled || waiting.requestedVrr(on: binding.drm)
                    ? nil : binding.phase, refreshNs: binding.refreshNs)
            {
                var wake = hold.releaseNs
                if binding.supportsTimedMotion, bindings.count == 1, binding.drm.active,
                    !waiting.timingRefused, !waiting.offer.isClientBuffer,
                    waiting.offer.cover == nil,
                    binding.waitingCapture == nil, let submitNs = hold.submitNs,
                    let threshold = hold.earliestPTimer
                {
                    if submitNs > nowNs {
                        wake = submitNs
                    } else if let answer = commit(waiting, threshold: threshold) {
                        binding.waiting = nil
                        waiting.answer(answer)
                        if case .accepted = answer { return nil }
                    } else {
                        // Keep the offer and its answer. A rejected threshold
                        // must neither poison the cursor nor turn into an
                        // immediate untimed retry on the next pointer wake.
                        binding.waiting?.timingRefused = true
                    }
                }
                let delay = wake - nowNs
                wait.timeoutNs = min(wait.timeoutNs ?? delay, delay)
                binding.cursor.frameAnswered()
            } else {
                binding.waiting = nil
                guard let answer = commit(waiting, threshold: nil) else {
                    preconditionFailure("untimed commit deferred")
                }
                waiting.answer(answer)
                if case .accepted = answer { return nil }
                binding.cursor.frameAnswered()
            }
        }
        guard !isSuspended, !binding.isStale, binding.drm.lifecycleState == .active,
            let plan = binding.cursor.due
        else { return nil }
        if let held = binding.cursorHeldUntilNs, held > nowNs { return held }
        binding.cursorHeldUntilNs = nil
        let commitNs = binding.cursorCommitNs(nowNs: nowNs)
        guard commitNs <= nowNs else { return commitNs }
        commitCursor(plan, on: binding, nowNs: nowNs)
        return binding.cursorHeldUntilNs
    }

    private func commit(_ waiting: DisplayBinding.WaitingFrame, threshold: UInt64?)
        -> ScanoutAnswer?
    {
        let offer = waiting.offer
        let zone = Trace.beginZone("display.commit")
        defer { zone.end() }
        guard let answer = submit(waiting, threshold: threshold) else {
            if Trace.enabled { Trace.plot("frame.timing_deferred", offer.requestID) }
            return nil
        }
        if Trace.enabled {
            if let earliest = waiting.earliestNs { Trace.plot("frame.bound_ns", earliest) }
            if let threshold { Trace.plot("frame.earliest_ptimer", threshold) }
            if waiting.offeredNs != 0 { Trace.plot("frame.offered_ns", waiting.offeredNs) }
            Trace.plot("frame.request_id", offer.requestID)
            Trace.plot("frame.output", offer.outputID)
            Trace.plot("frame.generation", offer.generation)
            switch answer {
            case .accepted(let accepted): Trace.plot("frame.submission", accepted.submissionID)
            case .refused(let refusal): Trace.plot("frame.refusal.\(refusal.reason)", UInt64(1))
            }
        }
        return answer
    }

    private func submit(_ waiting: DisplayBinding.WaitingFrame, threshold: UInt64?)
        -> ScanoutAnswer?
    {
        let offer = waiting.offer
        let commit = waiting.commit
        func refused(_ reason: String, cursor: CursorPlan? = nil) -> ScanoutAnswer {
            .refused(.init(reason: reason, refusedCursor: cursor?.image?.generation))
        }
        guard let binding = binding(offer.outputID, offer.generation) else {
            return refused("binding")
        }
        guard !isSuspended, !binding.isStale else {
            // Composition carries the capture a client's buffer does not.
            if !offer.isClientBuffer { noteCaptureCommitted(binding, accepted: false) }
            return refused("authorization")
        }
        var buffer: AnyObject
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
            guard framebufferID != 0 else { return refused("framebuffer-unavailable") }
        }
        if let cover = offer.cover { buffer = CoveredBuffer(under: cover, client: buffer) }
        let cursorPlan = binding.cursor.plan(for: commit.cursor)
        guard !binding.cursor.refuses(cursorPlan) else {
            return refused("cursor-plane", cursor: cursorPlan)
        }
        guard let cursor = cursorCommit(cursorPlan, on: binding, color: offer.planeColor?.cursor)
        else {
            binding.cursor.refuse(cursorPlan)
            return refused("cursor-plane", cursor: cursorPlan)
        }
        let needsModeset = !binding.drm.active
        let wasVariable = binding.drm.vrr.enabled
        let observe =
            binding.drm.props.crtcObserve != 0
            && binding.images.hasRoom(now: rendererMonotonicNowNs())
        if threshold != nil {
            guard observe, !binding.cursor.imageHoldsCursor, cursorPlan.composed == nil,
                cursorPlan.image == binding.cursor.shown, binding.drm.retainsCursor(cursor)
            else { return nil }
        }
        let result = binding.drm.commitScanout(
            retaining: buffer,
            fbId: framebufferID,
            // A converted fullscreen client composes through the final pass,
            // and the display still follows its cadence.
            requestedVrr: waiting.requestedVrr(on: binding.drm),
            modeset: needsModeset,
            observe: observe,
            earliestPTimer: threshold,
            // The plane takes the cursor from the image in the same commit.
            requiresTest: offer.isClientBuffer
                || (binding.cursor.imageHoldsCursor && cursorPlan.isOnPlane),
            inFenceFd: fence?.fileDescriptor ?? -1,
            cursor: cursor,
            writeback: binding.waitingCapture.map {
                DrmAtomicOutputState.WritebackRequest(
                    framebufferID: $0.framebuffer.id,
                    outFencePointer: UInt64(UInt(bitPattern: unsafe $0.outFence)))
            },
            planeColor: offer.planeColor,
            overlay: offer.cover.map {
                .init(
                    framebufferID: $0.buffer.buffer.fbId, inFenceFD: $0.fence.fileDescriptor,
                    area: $0.area, planeColor: $0.planeColor)
            })
        if threshold != nil && result != 0 { return nil }
        if offer.isClientBuffer {
            guard result == 0 else {
                return refused("promotion-\(binding.drm.lastAttempt)-rejected")
            }
        } else if cursor.reservation != nil && Self.rejectsConfiguration(result) {
            // Never retry the same framebuffer with the cursor missing.
            // Compose it into a fresh image on the bounded frame retry.
            logScanout(
                "output \(offer.outputID): atomic combination refused rc=\(result), "
                    + "composing the cursor")
            binding.cursor.refuse(cursorPlan)
            return refused("cursor-plane", cursor: cursorPlan)
        }
        noteCaptureCommitted(binding, accepted: result == 0)
        guard result == 0 else {
            logScanout(
                "output \(offer.outputID): atomic scanout commit failed rc=\(result) "
                    + "errno=\(rendererErrno()) modeset=\(needsModeset)")
            return refused("commit")
        }
        if wasVariable != binding.drm.vrr.enabled {
            binding.resetPhase()
            binding.refreshDemand = !binding.drm.vrr.enabled
        }
        guard let submissionID = binding.drm.pendingCookie else {
            preconditionFailure("accepted scanout has no commit identity")
        }
        let accepted = AcceptedScanout(
            submissionID: submissionID, acceptedNs: rendererMonotonicNowNs(),
            showsCursorOnPlane: cursor.reservation != nil,
            drivesVariableRefresh: binding.drm.vrr.isOffered)
        if observe {
            binding.images.accepted(submissionID, now: accepted.acceptedNs)
            binding.visibility.request(submissionID, covered: offer.cover != nil)
        }
        binding.cursor.committed(cursorPlan)
        binding.cursorColor = offer.planeColor?.cursor
        binding.pending = .init(
            timed: threshold != nil,
            submissionID: accepted.submissionID, acceptedNs: accepted.acceptedNs,
            composedSerial: offer.composedSerial,
            drawn: offer.isClientBuffer ? nil : fence)
        return .accepted(accepted)
    }

    /// Whether the kernel refused what a commit asks for, rather than when.
    private static func rejectsConfiguration(_ result: Int32) -> Bool {
        result == -EINVAL || result == -ENOSPC || result == -ERANGE
    }

    // MARK: - Cursor

    /// What a commit sets on `binding`'s cursor plane for `plan` over a frame
    /// that has it converted with `color`; nil when the plane cannot take the
    /// image.
    private func cursorCommit(
        _ plan: CursorPlan, on binding: DisplayBinding, color: PlaneColorConversion?
    ) -> DrmCursorCommit? {
        switch plan {
        case .hidden, .composed: .hidden
        case .plane(let image): binding.cursorPlane?.prepare(image, color: color)
        }
    }

    /// The desktop authorized `authorization` for `outputID`'s binding
    /// `generation`. The newest one wins: a lock, a constraint or hiding
    /// authorizes anew, and nothing older shows after it.
    func authorize(_ authorization: CursorAuthorization, outputID: UInt64, generation: UInt64) {
        guard let binding = binding(outputID, generation) else { return }
        binding.cursor.authorize(
            authorization, nowNs: rendererMonotonicNowNs(), refreshNs: binding.refreshNs)
        if !isSuspended, !binding.isStale, binding.pending?.timed == true {
            binding.cursor.moveAuthorized { image in
                let moved = binding.drm.movePendingCursor(x: image.x, y: image.y)
                if Trace.enabled {
                    Trace.plot(
                        moved ? "cursor.moved" : "cursor.deferred", binding.drm.pendingCookie ?? 0)
                }
                return moved
            }
        }
        if binding.cursor.due != nil { binding.refreshDemand = true }
    }

    /// Queue only after servicing the current work. No poll, wakeup timer or
    /// additional commit is needed. libdrm returns the target synchronously.
    private func requestRefresh(_ binding: DisplayBinding) {
        binding.refreshDemand = false
        guard !isSuspended, !binding.isStale, binding.drm.active,
            clock.kernelUsesMonotonic, driverPolicy.requestsIdleRefresh,
            !binding.drm.vrr.enabled
        else {
            binding.resetPhase()
            return
        }
        let cookie = nextRefreshCookie
        let crtc = binding.drm.crtcId
        let now = rendererMonotonicNowNs()
        binding.refreshRequest.demand(nowNs: now, phaseNs: binding.phaseNs(at: now), cookie: cookie)
        {
            nextRefreshCookie += 1
            var target: UInt64 = 0
            let flags = UInt32(DRM_CRTC_SEQUENCE_RELATIVE | DRM_CRTC_SEQUENCE_NEXT_ON_MISS)
            let rc = unsafe drmCrtcQueueSequence(fd, crtc, flags, 1, &target, cookie)
            if Trace.enabled {
                let zone = Trace.beginZone("display.refresh.request")
                Trace.plot("frame.output", binding.outputID)
                Trace.plot("frame.generation", binding.generation)
                Trace.plot("refresh.cookie", cookie)
                Trace.plot("refresh.queued", UInt64(rc == 0 ? 1 : 0))
                zone.end()
            }
            return rc == 0 ? target : nil
        }
    }

    func receivedSequence(cookie: UInt64, sequence: UInt64, timestampNs: UInt64) {
        guard !isLost, !isSuspended,
            let binding = bindings.values.first(where: {
                $0.refreshRequest.pending?.cookie == cookie
            }),
            !binding.isStale, binding.drm.active, !binding.drm.vrr.enabled
        else { return }
        let now = rendererMonotonicNowNs()
        let estimate = binding.refreshRequest.receive(
            cookie: cookie, sequence: sequence, timestampNs: timestampNs,
            nowNs: now, refreshNs: binding.refreshNs, blankNs: binding.blankNs)
        if Trace.enabled {
            let zone = Trace.beginZone("display.refresh.receive")
            Trace.plot("frame.output", binding.outputID)
            Trace.plot("frame.generation", binding.generation)
            Trace.plot("refresh.cookie", cookie)
            Trace.plot("refresh.timestamp_ns", timestampNs)
            Trace.plot("refresh.received_ns", now)
            Trace.plot("refresh.estimate_ns", estimate ?? 0)
            zone.end()
        }
        guard let estimate else { return }
        publish(ScanoutPhase(timestampNs: estimate), on: binding)
    }

    private func publish(_ phase: ScanoutPhase, on binding: DisplayBinding) {
        guard !isSuspended, !isLost, !binding.isStale, !binding.drm.vrr.enabled,
            phase.supersedes(binding.phase)
        else { return }
        binding.phase = phase
        report(.phase(binding.outputID, binding.generation, phase))
    }

    private func deliver(_ event: DisplayReport, on binding: DisplayBinding) {
        // A late image still belongs to its client, even after a refresh
        // policy transition invalidated its scheduling evidence.
        if case .visible(let flip, let time) = event, let image = time.image,
            flip.acceptedNs >= binding.phaseSinceNs
        {
            publish(ScanoutPhase(timestampNs: time.timestampNs, image: image), on: binding)
        }
        report(event)
    }

    /// Commit `binding`'s cursor plane alone, showing `plan`. A plane that
    /// refuses the image leaves it to a frame; a busy kernel has it wait a
    /// refresh.
    private func commitCursor(_ plan: CursorPlan, on binding: DisplayBinding, nowNs: UInt64) {
        let result = cursorCommit(plan, on: binding, color: binding.cursorColor).map {
            binding.drm.commitCursor($0)
        }
        if result == 0 {
            binding.cursor.committed(plan)
            binding.cursorFlipPending = true
            binding.cursorCommittedNs = nowNs
        } else if result.map(Self.rejectsConfiguration) ?? true, let image = plan.image {
            binding.cursor.refuse(plan)
            report(
                .cursorRefused(
                    outputID: binding.outputID, generation: binding.generation,
                    image: image.generation))
        } else {
            binding.cursorHeldUntilNs = nowNs &+ binding.refreshNs
        }
    }

    // MARK: - Flips

    /// Evidence may outlive the pending flip. Only the ordered drain can
    /// publish it, independently of buffer rotation and clock advancement.
    func receivedImage(_ image: nucleus_drm_image) {
        let now = rendererMonotonicNowNs()
        for binding in bindings.values where !binding.isStale {
            guard binding.images.receive(image, crtc: binding.drm.crtcId, now: now)
            else { continue }
            binding.visibility.observe(image, now: now)
            if Trace.enabled {
                let zone = Trace.beginZone("display.image")
                Trace.plot("frame.output", binding.outputID)
                Trace.plot("frame.generation", binding.generation)
                Trace.plot("frame.submission", image.cookie)
                Trace.plot("frame.crtc", UInt64(image.crtc))
                Trace.plot("frame.received_ns", now)
                Trace.plot("frame.image_status", UInt64(image.status))
                Trace.plot("frame.changed_layers", UInt64(image.changed))
                Trace.plot("frame.observed_layers", UInt64(image.observed))
                Trace.plot("frame.begun", image.begun)
                Trace.plot("frame.raster", image.raster)
                Trace.plot("frame.active_ns", image.active_ns)
                Trace.plot("frame.error_ns", image.error_ns)
                zone.end()
            }
            return
        }
    }

    /// Match on this descriptor before touching buffer ownership or timing.
    /// Cookie allocation outlives every binding, including CRTC reuse.
    func receivedFlip(cookie: UInt64, event: DrmPageFlipEvent) {
        guard let binding = bindings.values.first(where: { $0.drm.pendingCookie == cookie })
        else { return }
        let outputID = binding.outputID
        let generation = binding.generation
        let receivedNs = rendererMonotonicNowNs()
        guard binding.drm.notePageFlipComplete(cookie: cookie, crtc: event.crtcId) else {
            rendererDrmLog.warning(
                "output \(outputID) generation \(generation): ignored duplicate or late page flip")
            return
        }
        // Writeback can accompany a plane change with no desktop submission.
        // Its fence settles independently of presentation timing.
        if !binding.cursorFlipPending, let capture = binding.committedCapture.take() {
            binding.writtenCapture = capture
            binding.finishWrittenCapture()
        }
        guard binding.cursorFlipPending || binding.pending != nil else { return }
        let acceptedNs = binding.pending?.acceptedNs ?? binding.cursorCommittedNs
        let time: ScanoutFlip.Time
        if driverPolicy.usesImageTiming {
            time = binding.presentationEvents.acknowledge(
                receivedNs: receivedNs, cursor: binding.cursorFlipPending)
        } else {
            time = binding.presentationEvents.complete(
                event, clock: clock, acceptedNs: acceptedNs, receivedNs: receivedNs)
        }
        if !isSuspended && !binding.isStale {
            binding.retraceProbe.probe(fd: fd, crtc: binding.drm.crtcId)
        }
        let renderCompleteNs = binding.pending?.drawn?.signalTimestampNs()
        if Trace.enabled {
            let zone = Trace.beginZone("display.flip")
            Trace.plot("frame.output", outputID)
            Trace.plot("frame.generation", generation)
            if let pending = binding.pending {
                Trace.plot("frame.submission", pending.submissionID)
                Trace.plot("frame.accepted_ns", acceptedNs)
                if let renderCompleteNs {
                    Trace.plot("frame.render_complete_ns", renderCompleteNs)
                }
            } else {
                Trace.plot("frame.cursor_start_ns", acceptedNs)
            }
            Trace.plot("frame.cursor_only", UInt64(binding.cursorFlipPending ? 1 : 0))
            Trace.plot("frame.flip_order", time.sequence)
            Trace.plot("frame.crtc", UInt64(binding.drm.crtcId))
            Trace.plot("frame.event_ns", time.timestampNs)
            Trace.plot("frame.received_ns", receivedNs)
            Trace.plot("frame.raw_ns", event.timestampNs)
            Trace.plot("frame.monotonic", UInt64(clock.kernelUsesMonotonic ? 1 : 0))
            Trace.plot("frame.raw_sequence", UInt64(event.sequence))
            if let count = time.refreshCount { Trace.plot("frame.msc", count) }
            Trace.plot("frame.rejection", binding.presentationEvents.rejection.rawValue)
            Trace.plot("frame.period_ns", binding.refreshNs)
            Trace.plot("frame.vrr", UInt64(binding.drm.vrr.enabled ? 1 : 0))
            let probe = binding.retraceProbe
            Trace.plot("frame.probe", probe.state.rawValue)
            Trace.plot("frame.probe_ns", probe.queriedNs)
            Trace.plot("frame.probe_errno", Int64(probe.error))
            if let sample = probe.sample {
                Trace.plot("frame.probe_count", sample.count)
                Trace.plot("frame.probe_time", sample.timestampNs)
            }
            zone.end()
        }
        let cursor = binding.cursor.cursorAtFlip.map { CursorPlace(x: $0.x, y: $0.y) }
        if binding.cursorFlipPending {
            binding.cursorFlipPending = false
            var shown = time
            if time.isVblank {
                let (presentationNs, isVblank) = binding.vblanks.cursorFlipped(
                    atNs: time.timestampNs, committedNs: binding.cursorCommittedNs,
                    refreshNs: binding.refreshNs, variableRefresh: binding.drm.vrr.enabled)
                shown = ScanoutFlip.Time(
                    timestampNs: presentationNs, sequence: time.sequence,
                    refreshCount: isVblank ? time.refreshCount : nil, isVblank: isVblank)
            }
            binding.visibility.cursor(
                .cursorFlipped(
                    outputID: outputID, generation: generation, time: shown, place: cursor),
                now: receivedNs, report: { deliver($0, on: binding) })
            return
        }
        if time.isVblank { binding.vblanks.frameFlipped(atNs: time.timestampNs) }
        guard let pending = binding.pending.take() else { return }
        let flip = ScanoutFlip(
            outputID: outputID, outputGeneration: generation,
            submissionID: pending.submissionID, frameSerial: pending.composedSerial,
            time: time, variableRefresh: binding.drm.vrr.enabled,
            acceptedNs: pending.acceptedNs, renderCompleteNs: renderCompleteNs, cursor: cursor)
        report(.flipped(flip))
        if !driverPolicy.usesImageTiming {
            report(.visible(flip, time))
        } else {
            binding.visibility.complete(flip, receipt: receivedNs)
            binding.visibility.drain(now: receivedNs) { deliver($0, on: binding) }
        }
    }

    // MARK: - Captures

    /// Capture the next frame that the binding `generation` of `outputID`
    /// scans out, as its CRTC's writeback connector writes it. `answer` hears
    /// of the frame once the controller finished writing it, which on a
    /// controller that composes on the CPU is well after the flip. It replaces
    /// a capture no commit carried yet.
    func capture(
        _ capture: UInt64, outputID: UInt64, generation: UInt64,
        _ answer: OwedAnswer<WritebackFrame?>
    ) {
        guard let binding = binding(outputID, generation), binding.drm.writeback != nil,
            let made = WritebackCapture.make(
                id: capture, gbm: gbm, width: binding.drm.width, height: binding.drm.height,
                answer: answer)
        else {
            report(.captureTaken(capture: capture, outputID: outputID))
            return
        }
        binding.waitingCapture = made
    }

    /// A commit that carried `binding`'s capture was accepted or refused.
    private func noteCaptureCommitted(_ binding: DisplayBinding, accepted: Bool) {
        guard let capture = binding.waitingCapture.take() else { return }
        report(.captureTaken(capture: capture.id, outputID: binding.outputID))
        if accepted { binding.committedCapture = capture }
    }
}

extension DRMDisplayDevice: ThreadResident {
    /// Take the device's page flips, answer the captures its controllers
    /// finished writing, and go on disabling the outputs of a suspension.
    func turn() -> OwnerThread.Wait {
        if !isLost, !DrmEventPump.drain(fd: fd, owner: self) {
            isLost = true
            for binding in bindings.values {
                binding.visibility.drain(
                    now: rendererMonotonicNowNs(), retiring: true, report: report)
            }
            report(.lost)
            for binding in bindings.values { refuseWaiting(binding, "commit") }
        }
        for binding in bindings.values { binding.finishWrittenCapture() }
        continueColorClearing()
        continueSuspension()
        var wait = OwnerThread.Wait()
        // No page flip follows a capture to end the sleep.
        wait.descriptors = bindings.values.compactMap {
            $0.writtenCapture.map { unsafe $0.outFence.pointee }
        }
        let nowNs = rendererMonotonicNowNs()
        for binding in bindings.values where !isLost {
            if let due = binding.visibility.drain(
                now: nowNs, report: { deliver($0, on: binding) })
            {
                let delay = due - nowNs
                wait.timeoutNs = min(wait.timeoutNs ?? delay, delay)
            }
            if let wakeNs = present(binding, nowNs: nowNs, wait: &wait) {
                let sleepNs = wakeNs > nowNs ? wakeNs - nowNs : 0
                wait.timeoutNs = min(wait.timeoutNs ?? sleepNs, sleepNs)
            }
        }
        if !isLost {
            for binding in bindings.values where binding.refreshDemand {
                requestRefresh(binding)
            }
            wait.descriptors.append(fd)
        }
        // The kernel says nothing once it is no longer busy.
        if !suspensions.isEmpty, !bindings.values.contains(where: \.drm.pageFlipPending) {
            wait.timeoutNs = min(wait.timeoutNs ?? 5_000_000, 5_000_000)
        }
        return wait
    }
}
