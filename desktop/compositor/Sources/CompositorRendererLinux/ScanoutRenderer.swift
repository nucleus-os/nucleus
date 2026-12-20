internal import CompositorDisplayPlanning
internal import DmaBufLayout
internal import FramePlanning
import Glibc
import CompositorDrmC
internal import NucleusGraphics
internal import NucleusRendering
internal import RenderModel
internal import Renderer
internal import RendererVulkan
import Tracy
internal import Vulkan
internal import VulkanC

/// The drawing half of DRM presentation: the buffers each output's frames are
/// drawn into, the fences that complete them, and the clients' buffers a
/// display may show instead. It offers every frame and learns later whether
/// the display took it, and it makes no KMS commit. Nothing waits for it
/// except what asks it to draw or to make buffers.
///
/// LIFETIME: a buffer retains its framebuffer, GBM device and Vulkan device,
/// and the display keeps the ones it scans out by their reservations, so this
/// half and the display's release in any order.
@MainActor
@safe final class ScanoutRenderer: @MainActor DirectScanoutPresenter {
    /// The render device whose frames the displays scan out.
    let renderer: CompositorRenderer
    var core: RenderCore<VulkanRenderGPU> { renderer.core }
    let allocation: ScanoutAllocation
    /// The display device's buffer handles.
    private let gemHandles: GemHandleTable
    /// Whether the display device scans out memory a client allocated.
    private let clientStorage: ClientScanoutPolicy

    private(set) var swapchains: [UInt64: ScanoutSwapchain] = [:]
    /// Buffers of a binding that shows nothing yet, with the fence of the
    /// black its modeset shows.
    private struct PreparedSwapchain {
        let swapchain: ScanoutSwapchain
        var blank: DrmRenderSync?
    }
    /// By the binding, until the display took the buffers or did without.
    private var prepared: [UInt64: PreparedSwapchain] = [:]
    /// Every frame submitted to the GPU and not yet completed. Even a retired
    /// output can have a rejected frame still in flight.
    private var framesAwaitingGpuCompletion: [CompositeFrame] = []
    /// By client surface, the buffer a display may scan out: the one the
    /// renderer imported last, where its client synchronizes explicitly.
    private var clientBuffers: [UInt64: ClientScanoutBuffer] = [:]

    /// The frame being drawn, until `draw` returns.
    private var request: ScanoutFrameRequest?
    private var scanoutReason = ""
    /// The frame drawn last, until `draw` returns it.
    private(set) var offer: ScanoutOffer?

    /// A write the GPU finished returned the buffer that the binding
    /// `generation` of `outputID` waited for.
    var onBufferReady: ((_ outputID: UInt64, _ generation: UInt64) -> Void)?

    private var eligibilityChangeCount: UInt64 = 0

    init(
        renderer: CompositorRenderer, allocation: ScanoutAllocation, gemHandles: GemHandleTable,
        clientStorage: ClientScanoutPolicy
    ) {
        self.renderer = renderer
        self.allocation = allocation
        self.gemHandles = gemHandles
        self.clientStorage = clientStorage
    }

    /// Submitted frames still draw into the buffers and signal their fences.
    isolated deinit {
        renderer.waitForGpuIdle()
        for outputID in swapchains.keys { core.detachOutputGeometry(outputID: outputID) }
        rendererDrmLog.info("released")
    }

    // MARK: - Frames

    /// Take `publication` as what frames show from now on, for a request that
    /// gets no frame: every output's damage needs each revision.
    func adopt(_ publication: ScenePublication) { renderer.adopt(publication) }

    /// Take `publication` as what frames show from now on and draw `request`'s
    /// frame of it in `colorAdjustment`'s colors, or offer its client's buffer
    /// where that fills the output by itself.
    func draw(
        _ request: ScanoutFrameRequest, of publication: ScenePublication,
        colorAdjustment: OutputColorAdjustment
    ) async -> ScanoutDrawing {
        tracing(request) {
            renderer.adopt(publication)
            if swapchains[request.outputID]?.generation == request.generation {
                renderer.setColorAdjustment(colorAdjustment, outputID: request.outputID)
            }
            return draw(request, adopted: publication, composing: false)
        }
    }

    /// Draw `request`'s frame of `publication`, whose display refused the
    /// client's buffer that `draw` offered. It fails once a later publication
    /// is adopted.
    func compose(
        _ request: ScanoutFrameRequest, of publication: ScenePublication
    ) async -> ScanoutDrawing {
        tracing(request) { draw(request, adopted: publication, composing: true) }
    }

    private func draw(
        _ request: ScanoutFrameRequest, adopted publication: ScenePublication, composing: Bool
    ) -> ScanoutDrawing {
        guard let swapchain = swapchains[request.outputID],
            swapchain.generation == request.generation
        else { return ScanoutDrawing(outcome: .failed(.unavailable)) }
        retireCompletedFrames()
        swapchain.compositionColor = nil
        self.request = request
        scanoutReason = "no-candidate"
        defer {
            self.request = nil
            offer = nil
        }
        var report: OutputFrameReport?
        if composing {
            core.renderReady(
                backend: self, outputs: [request.outputID], adopted: publication
            ) { report = $0 }
        } else {
            core.renderWithScanout(
                backend: self, outputs: [request.outputID], adopted: publication
            ) { report = $0 }
        }
        guard let report else { preconditionFailure("each output asked for has a report") }
        swapchain.undecided?.telemetry = report.telemetry
        let waits = report.outcome == .failed(.acquisition) && swapchain.waitingForSlot
        return ScanoutDrawing(
            outcome: waits ? .blocked : report.outcome, offer: offer,
            scanoutReason: scanoutReason, copies: report.copies, telemetry: report.telemetry)
    }

    /// Trace `body` as the renderer's work on `request`. What is plotted
    /// meanwhile is about that request.
    private func tracing(
        _ request: ScanoutFrameRequest, _ body: () -> ScanoutDrawing
    ) -> ScanoutDrawing {
        let zone = Trace.beginZone("renderer.output_request")
        defer { zone.end() }
        guard Trace.enabled else { return body() }
        Trace.plot("frame.request_id", request.requestID)
        Trace.plot("swift.renderer.request.output_id", request.outputID)
        let drawing = body()
        // Closed sets of outcomes and reasons, none of which names a client.
        Trace.plot("frame.attempt.\(drawing.outcome)", UInt64(1))
        Trace.plot("frame.reason.\(drawing.scanoutReason)", UInt64(1))
        drawing.telemetry?.traceDrawing(uploads: renderer.clientUploadStats)
        return drawing
    }

    /// The display's answer to `offer`. One about a frame whose buffers were
    /// replaced meanwhile changes nothing.
    func settle(_ offer: ScanoutOffer, accepted: Bool) {
        core.settle(offer.frame, accepted: accepted)
        guard let swapchain = swapchains[offer.outputID],
            let undecided = swapchain.undecided, undecided.frame == offer.frame
        else { return }
        swapchain.undecided = nil
        guard accepted else { return }
        undecided.sync?.closeSyncFd()
        swapchain.accepted = undecided
        if case .client(let buffer, let clientSurfaceID) = offer.image {
            // The plane can replace a composed cursor without recording its
            // removal in any of the compositor's images.
            swapchain.finalPassHistory.invalidate()
            if clientBuffers[clientSurfaceID] === buffer {
                renderer.noteScannedOutDirectly(clientSurfaceID)
            }
        }
    }

    /// `flip` put the frame its output accepted last on the screen. Returns
    /// what a composed frame waited for and how long the GPU drew it; nil for
    /// a client's buffer, or a frame of buffers replaced since.
    @discardableResult
    func noteFlipped(_ flip: ScanoutFlip) -> CompositionCost? {
        defer { retireCompletedFrames() }
        var accepted: ScanoutSwapchain.OfferedFrame?
        if let swapchain = swapchains[flip.outputID],
            swapchain.generation == flip.outputGeneration
        {
            accepted = swapchain.accepted
            swapchain.accepted = nil
        }
        guard let serial = flip.frameSerial else { return nil }
        let gpuElapsedNs = core.takeCompletedSubmissionGpuElapsedNs(serial)
        core.releaseRetiredGpuResources(completedSubmissionSerial: serial)
        guard let accepted, accepted.frame.serial == serial, let sync = accepted.sync else {
            return nil
        }
        let cost = CompositionCost(
            clientAcquireCount: sync.clientAcquires.count,
            latestClientAcquireNs: sync.clientAcquires.compactMap { $0.signalTimestampNs() }.max(),
            gpuElapsedNs: gpuElapsedNs)
        accepted.telemetry?.traceFlip(flip, offeredNs: accepted.offeredNs, cost: cost)
        return cost
    }

    /// Release what the GPU finished. A flip alone does not retire a Graphite
    /// submission or its PRIME copy.
    func retireCompletedFrames() {
        guard !framesAwaitingGpuCompletion.isEmpty else { return }
        let completedSerial = core.pollCompletedSubmissionSerial()
        var ready: [ScanoutSwapchain] = []
        framesAwaitingGpuCompletion.removeAll { frame in
            let done = frame.sync.submissionSerial <= completedSerial && frame.sync.copyCompleted
            if let swapchain = frame.swapchain, swapchain.waitingForSlot {
                // Consume a readable fence once. Graphite and the copy
                // fence still independently gate actual reuse.
                var poll = pollfd(fd: frame.sync.syncFd, events: Int16(POLLIN), revents: 0)
                if unsafe done || (poll.fd >= 0 && Glibc.poll(&poll, 1, 0) == 1) {
                    swapchain.waitingForSlot = false
                    ready.append(swapchain)
                }
            }
            return done
        }
        for swapchain in ready where swapchains[swapchain.outputID] === swapchain {
            onBufferReady?(swapchain.outputID, swapchain.generation)
        }
        core.releaseRetiredGpuResources(completedSubmissionSerial: completedSerial)
        plotFramesAwaitingGpu()
    }

    /// The fences of the writes that return a buffer some output waits for. A
    /// refused frame has no flip to wake that output.
    var awaitedFences: [Int32] {
        framesAwaitingGpuCompletion.compactMap { frame in
            guard frame.swapchain?.waitingForSlot == true, frame.sync.syncFd >= 0 else {
                return nil
            }
            return frame.sync.syncFd
        }
    }

    private func plotFramesAwaitingGpu() {
        Trace.plot(
            "swift.renderer.render_syncs_awaiting_gpu_completion",
            UInt64(framesAwaitingGpuCompletion.count))
    }

    // MARK: - Direct scanout

    func tryDirectScanout(_ frame: FrameOffer) -> DirectScanoutAnswer {
        guard let request, let candidate = request.candidate,
            let swapchain = swapchains[frame.outputID],
            let eligibility = evaluate(candidate, on: swapchain)
        else { return .compose }
        noteEligibility(eligibility, on: swapchain)
        guard request.cursor.image == nil else {
            scanoutReason = "software-cursor"
            return .compose
        }
        guard case .eligible(let clientSurfaceID, let planeColor) = eligibility,
            clientSurfaceID != 0
        else {
            scanoutReason = eligibility.reason
            return .compose
        }
        guard let buffer = clientBuffers[clientSurfaceID],
            core.gpu.hasImport(forClientSurface: clientSurfaceID, retaining: buffer.attachment)
        else {
            scanoutReason = "framebuffer-unavailable"
            return .compose
        }
        // The framebuffer holds the import the surface's texture does.
        swapchain.undecided = .init(
            frame: frame, sync: nil, offeredNs: rendererMonotonicNowNs())
        scanoutReason = "direct"
        offer = ScanoutOffer(
            frame: frame, generation: request.generation, requestID: request.requestID,
            image: .client(buffer, clientSurfaceID: clientSurfaceID), planeColor: planeColor,
            contributions: [
                .direct(
                    clientSurfaceID: clientSurfaceID,
                    content: core.clientContent(clientSurfaceID: clientSurfaceID),
                    width: UInt32(swapchain.width), height: UInt32(swapchain.height))
            ])
        return .pending(clientSurfaceID: clientSurfaceID)
    }

    private func evaluate(
        _ candidate: ScanoutCandidate, on swapchain: ScanoutSwapchain
    ) -> ScanoutEligibility? {
        // On another device's display a client's buffer is in a layout the
        // display cannot take.
        guard !allocation.crossesDevices else { return nil }
        let eligibility = candidate.evaluate(
            primaryPlaneFormats: swapchain.planes.formats, storage: clientStorage)
        guard case .eligible(let clientSurfaceID, _) = eligibility else { return eligibility }
        // A buffer goes to the screen as it is in the space the output shows
        // as it is, and converted where the primary plane's color pipeline
        // can take its conversion.
        let space = core.clientSurfaceColorSpace(candidate.rootClientSurfaceID)
        var planeColor: DrmPlaneColorSolution?
        if core.outputScanoutSpace(swapchain.outputID) != space {
            guard let solution = self.planeColor(of: space, on: swapchain) else {
                return .blockedOutput(.colorConversion)
            }
            planeColor = solution
        }
        return .eligible(rootClientSurfaceID: clientSurfaceID, planeColor: planeColor)
    }

    /// Log `eligibility` where it differs from the output's last frame's.
    private func noteEligibility(
        _ eligibility: ScanoutEligibility, on swapchain: ScanoutSwapchain
    ) {
        let reason = eligibility.reason
        guard swapchain.loggedEligibility != reason else { return }
        swapchain.loggedEligibility = reason
        eligibilityChangeCount &+= 1
        Trace.plot("swift.renderer.scanout.eligibility_changes", eligibilityChangeCount)
        Trace.plot("swift.renderer.scanout.eligible", UInt64(eligibility.isEligible ? 1 : 0))
        logScanout("output \(swapchain.outputID): direct-scanout \(reason)")
    }

    /// What `swapchain`'s primary plane converts a buffer in `space` with; nil
    /// when its pipelines cannot. Solved once per space and output color
    /// pipeline.
    private func planeColor(
        of space: SurfaceColorSpace, on swapchain: ScanoutSwapchain
    ) -> DrmPlaneColorSolution? {
        guard let planes = swapchain.planes.colorPipelines,
            let pipeline = core.colorPipeline(outputID: swapchain.outputID)
        else { return nil }
        if let known = swapchain.planeColors[space], known.pipeline == pipeline {
            return known.solution
        }
        let conversion = PlaneColorConversion(from: space, to: pipeline)
        let solution = conversion.flatMap { DrmColorSolver.solve($0, on: planes) }
        swapchain.planeColors[space] = (pipeline, solution)
        logScanout(
            "output \(swapchain.outputID): "
                + (solution.map { "pipeline \($0.pipeline) converts \(space)" }
                    ?? (conversion == nil
                        ? "no plane takes \(space): it leaves the display's unit cube"
                        : "no pipeline of \(planes.pipelines.map(\.name)) converts \(space)"))
        )
        return solution
    }

    /// The client layouts `outputID`'s planes scan out that the renderer also
    /// samples; nil when the output cannot scan out a client buffer.
    func clientScanoutFormats(outputID: UInt64) -> [DmaBufFormatModifier]? {
        // An output offers its planes' layouts when a buffer can go to its
        // screen: it shows some client space as it is, or its primary plane
        // converts.
        guard let planes = swapchains[outputID]?.planes, !allocation.crossesDevices,
            clientStorage == .supported,
            core.outputScanoutSpace(outputID) != nil || planes.colorPipelines != nil
        else { return nil }
        let formats = renderer.dmabufSupportedFormats().filter {
            planes.formats.get($0.format)?.modifiers.contains($0.modifier) ?? false
        }
        return formats.isEmpty ? nil : formats
    }

    // MARK: - Composition

    var defersGpuResourceRetirement: Bool { true }

    func presentableOutputIDs() -> [UInt64] { swapchains.keys.sorted() }

    /// The display said it takes a commit before the frame was asked for.
    func isReadyToPresent(_ outputID: UInt64) -> Bool { swapchains[outputID] != nil }

    /// The cursor changed, or a capture waits for what the display scans out.
    func wantsPresent(_ outputID: UInt64) -> Bool { request?.wantsPresent ?? false }

    func cursorComposition(_ outputID: UInt64) -> CursorComposition { request?.cursor ?? .init() }

    /// The scanout format is the output's, not the content's: the final pass
    /// converts the accumulator, whatever its range, into the output's color
    /// state.
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}

    /// The primary plane converts a composition in sRGB, written at ten bits
    /// or more so its own steps stay finer than the display's, where its
    /// color pipeline can take the conversion from sRGB.
    func convertsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool {
        guard let swapchain = swapchains[outputID] else { return false }
        let solution =
            contentRange == .standard && swapchain.bitsPerComponent >= 10
            ? planeColor(of: .sRGB, on: swapchain) : nil
        swapchain.compositionColor = solution
        if swapchain.convertsCompositions != (solution != nil) {
            swapchain.convertsCompositions = solution != nil
            rendererDrmLog.info(
                "output \(outputID): the \(solution != nil ? "primary plane" : "final pass") "
                    + "converts the composition")
        }
        return solution != nil
    }

    func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? {
        guard let swapchain = swapchains[outputID], swapchain.recording == nil else { return nil }
        guard let reservation = swapchain.slots.reserve() else {
            // On a failed PRIME submission the render itself is the last
            // writer. After a failed export the signal is still available.
            // If export remains unavailable, report acquisition failure
            // for bounded recovery instead of parking with no wake source.
            swapchain.waitingForSlot = framesAwaitingGpuCompletion.contains { frame in
                guard frame.swapchain === swapchain else { return false }
                if frame.sync.syncFd < 0 {
                    let signal = frame.sync.copy == nil ? frame.copyWait : nil
                    guard frame.sync.exportSyncFd(from: signal) else { return false }
                }
                var poll = pollfd(fd: frame.sync.syncFd, events: Int16(POLLIN), revents: 0)
                return unsafe Glibc.poll(&poll, 1, 0) == 0
            }
            return nil
        }
        swapchain.waitingForSlot = false
        guard
            let frame = CompositeFrame(
                swapchain: swapchain, reservation: reservation, device: core.gpu.device)
        else {
            logScanout(
                "output \(outputID): failed to allocate required explicit render fence")
            return nil
        }
        swapchain.recording = frame
        return target(for: swapchain, frame: frame)
    }

    func finalPassTarget(_ outputID: UInt64) -> FinalPassHistory.Target? {
        guard let swapchain = swapchains[outputID],
            let slot = swapchain.recording?.reservation.buffer, slot.crossDevice == nil
        else { return nil }
        return swapchain.finalPassHistory.target(for: slot)
    }

    private func target(
        for swapchain: ScanoutSwapchain, frame: CompositeFrame
    ) -> VulkanFrameTarget {
        let slot = frame.reservation.buffer
        // A copied frame signals its copy, which signals the fence KMS waits on.
        return VulkanFrameTarget(
            image: slot.imageHandle,
            width: swapchain.width,
            height: swapchain.height,
            format: swapchain.format,
            tiling:
                VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: slot.hasSubmitted ? VK_IMAGE_LAYOUT_GENERAL : VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: swapchain.queueFamily,
            hasAlpha: false,
            kind: slot.crossDevice == nil ? .drmScanout : .drmScanoutCopySource,
            signalSemaphore: frame.copyWait?.semaphore ?? frame.sync.semaphore)
    }

    func didSubmitTarget(_ recorded: RecordedFrame) -> Bool {
        guard let swapchain = swapchains[recorded.outputID], let frame = swapchain.recording else {
            return false
        }
        return finalize(
            swapchain, frame: frame, serial: recorded.serial,
            clientSurfaces: recorded.acquiredClientSurfaceIDs)
    }

    /// `frame` was submitted to the GPU at `serial`.
    private func finalize(
        _ swapchain: ScanoutSwapchain, frame: CompositeFrame, serial: UInt64,
        clientSurfaces: [UInt64]
    ) -> Bool {
        let sync = frame.sync
        let slot = frame.reservation.buffer
        precondition(sync.submissionSerial == 0 && serial != 0)
        sync.submissionSerial = serial
        slot.hasSubmitted = slot.crossDevice == nil
        framesAwaitingGpuCompletion.append(frame)
        plotFramesAwaitingGpu()
        var copied = true
        if let crossDevice = slot.crossDevice, let wait = frame.copyWait {
            let submission = crossDevice.copy.submit(
                source: slot.buffer.image, destination: crossDevice.destination.owner,
                width: UInt32(swapchain.width), height: UInt32(swapchain.height),
                waitingOn: wait, signal: sync.completion)
            sync.copy = submission.map { (crossDevice.copy, $0) }
            copied = submission != nil
            // The render signaled a binary semaphore that no copy waited on.
            // Keep it in this frame, never signal it on the next one.
            if !copied { slot.copyWait = nil }
        }
        let diagnostics = renderer.takeAcquireFenceDiagnostics(for: clientSurfaces)
        guard copied, sync.exportSyncFd() else {
            logScanout(
                "output \(swapchain.outputID): "
                    + (copied ? "vkGetSemaphoreFdKHR failed" : "the frame's copy was refused"))
            return false
        }
        sync.clientAcquires = diagnostics
        return true
    }

    func discardAcquiredTarget(_ outputID: UInt64) { swapchains[outputID]?.recording = nil }

    /// Offer the recorded frame. Its display answers once `draw` returned it.
    func present(_ recorded: RecordedFrame) -> PresentationAnswer {
        guard let request, let swapchain = swapchains[recorded.outputID],
            let frame = swapchain.recording
        else { return .refused }
        swapchain.recording = nil
        swapchain.undecided = .init(
            frame: recorded.offer, sync: frame.sync, offeredNs: rendererMonotonicNowNs())
        offer = ScanoutOffer(
            frame: recorded.offer, generation: request.generation, requestID: request.requestID,
            image: .composed(frame.reservation, fence: frame.sync.syncFd),
            planeColor: swapchain.compositionColor, contributions: recorded.contributions)
        return .pending
    }

    func didPresentFrame() {}

    // MARK: - Outputs

    /// Make the buffers `request` asks for. Nothing its output shows changes
    /// before they are attached.
    func prepareBuffers(
        _ request: ScanoutBufferRequest
    ) async throws(OutputAttachFailure) -> PreparedScanoutBuffers {
        let outputID = request.outputID
        let planes = request.planes
        let hdr = request.color.hdr != nil
        // The slots allocate in layouts the primary plane scans out and the
        // renderer draws into, never in the driver's implicit choice.
        var format: ScanoutFormat
        do {
            format = try selectScanoutFormat(
                plane: planes.formats,
                renderTarget: FormatSet(
                    core.gpu.renderTargetDmaBufFormats.map { ($0.format, $0.modifier) }),
                copyDestination: allocation.crossesDevices
                    ? FormatSet(
                        core.gpu.copyDestinationDmaBufFormats.map { ($0.format, $0.modifier) })
                    : nil,
                linkBitsPerComponent: planes.linkBitsPerComponent, hdr: hdr)
        } catch {
            rendererDrmLog.error("output \(outputID): \(error)")
            if hdr {
                throw .hdrUnavailable("no ten-bit layout is both scanned out and rendered to")
            }
            throw .noScanoutFormat
        }
        let layouts = format.modifiers
        if let modifier = request.modifier {
            guard layouts.contains(modifier) else { throw .noScanoutFormat }
            format.modifiers = [modifier]
        }
        // One on screen and one to draw the next frame into.
        var slots: [ScanoutSlot] = []
        for index in 0..<2 {
            guard
                let slot = makeSlot(width: request.width, height: request.height, format: format)
            else {
                rendererDrmLog.error(
                    "output \(outputID): scanout slot \(index) allocation failed")
                throw .scanoutAllocationFailed
            }
            slots.append(slot)
        }
        let swapchain = ScanoutSwapchain(
            outputID: outputID, generation: request.generation, planes: planes, slots: slots,
            format: vulkanFormatForDrm(format.format),
            queueFamily: core.gpu.device.graphicsQueueFamily,
            width: Int32(request.width), height: Int32(request.height))
        guard let first = swapchain.slots.reserve() else {
            preconditionFailure("new buffers are already taken")
        }
        prepared[request.generation] = PreparedSwapchain(swapchain: swapchain)
        let preservesSRGB =
            OutputColorPipeline(color: request.color, targetBits: swapchain.bitsPerComponent)
            .preservesSRGB
        return PreparedScanoutBuffers(
            outputID: outputID, generation: request.generation, first: first, layouts: layouts,
            description: "preserves_srgb=\(preservesSRGB) "
                + "scanout=\(drmFourccName(format.format)) "
                + "modifiers=\(slots.map { "0x" + String($0.modifier, radix: 16) })"
                + (format.copySourceModifiers.isEmpty
                    ? "" : " copied_from=0x\(String(slots[0].buffer.modifier, radix: 16))")
                + passedOver(format.format, planes: planes, hdr: hdr))
    }

    /// The preferred formats the output passed over for `chosen`, and which
    /// side lacked each: the plane, the renderer's render targets, or its
    /// linear copies.
    private func passedOver(_ chosen: UInt32, planes: DisplayPlaneFacts, hdr: Bool) -> String {
        let preferred = scanoutFormatPreference(
            linkBitsPerComponent: planes.linkBitsPerComponent, hdr: hdr)
        let skipped = preferred.prefix { $0 != chosen }.map { format -> String in
            var lacking: [String] = []
            if planes.formats.get(format) == nil { lacking.append("plane") }
            if !core.gpu.renderTargetDmaBufFormats.contains(where: { $0.format == format }) {
                lacking.append("render")
            }
            if allocation.crossesDevices,
                !core.gpu.copyDestinationDmaBufFormats.contains(where: {
                    $0.format == format && $0.modifier == drmFormatModLinear
                })
            {
                lacking.append("linear-copy")
            }
            return "\(drmFourccName(format)):\(lacking.joined(separator: "+"))"
        }
        return skipped.isEmpty ? "" : " passed_over=\(skipped.joined(separator: ","))"
    }

    private func makeSlot(width: UInt32, height: UInt32, format: ScanoutFormat) -> ScanoutSlot? {
        switch allocation {
        case .native(let display):
            guard
                let buffer = ScanoutBuffer.allocate(
                    gbm: display, drmFormat: format.format, width: width, height: height,
                    modifiers: format.modifiers, usage: .scanout, device: core.gpu.device)
            else {
                rendererDrmLog.error("GBM scanout buffer/Vulkan DMA-BUF import failed")
                return nil
            }
            guard let framebuffer = buffer.makeFramebuffer(device: display.drm) else {
                rendererDrmLog.error(
                    "drmModeAddFB2WithModifiers failed errno=\(rendererErrno()) "
                        + "modifier=\(buffer.modifier)")
                return nil
            }
            return ScanoutSlot(buffer: buffer, framebuffer: framebuffer)
        case .prime(let render):
            // The GPU renders in its own memory and layout, then copies the
            // frame into linear system memory the display device reads.
            guard
                let buffer = ScanoutBuffer.allocate(
                    gbm: render, drmFormat: format.format, width: width, height: height,
                    modifiers: format.copySourceModifiers, usage: .renderableOnly,
                    device: core.gpu.device),
                let destination = ExportedDmaBufImage.allocate(
                    device: core.gpu.device, width: width, height: height,
                    drmFormat: format.format, modifiers: format.modifiers),
                let copy = DmaBufImageCopy(device: core.gpu.device)
            else {
                rendererDrmLog.error(
                    "the frame's image or the buffer it is copied into could not be made")
                return nil
            }
            guard let framebuffer = destination.makeFramebuffer(importingInto: gemHandles)
            else {
                rendererDrmLog.error(
                    "importing the copied frame's buffer into the display failed "
                        + "errno=\(rendererErrno())")
                return nil
            }
            return ScanoutSlot(
                buffer: buffer, framebuffer: framebuffer,
                crossDevice: (destination, copy))
        }
    }

    /// Write black into the first of `buffers`, for a modeset that shows it
    /// before any frame. Returns the fence that signals the write, which this
    /// keeps open until the buffers are attached or discarded.
    func drawBlack(into buffers: PreparedScanoutBuffers) async -> Int32? {
        guard let swapchain = prepared[buffers.generation]?.swapchain else { return nil }
        swapchain.finalPassHistory.invalidate()
        guard
            let frame = CompositeFrame(
                swapchain: swapchain, reservation: buffers.first, device: core.gpu.device),
            let serial = core.clearForModeset(target(for: swapchain, frame: frame)),
            finalize(swapchain, frame: frame, serial: serial, clientSurfaces: [])
        else { return nil }
        prepared[buffers.generation]?.blank = frame.sync
        return frame.sync.syncFd
    }

    /// Draw the output of `buffers` into them from the next frame, placed as
    /// `attachment` says.
    func attach(_ buffers: PreparedScanoutBuffers, _ attachment: OutputAttachment) {
        guard let ready = prepared.removeValue(forKey: buffers.generation) else {
            preconditionFailure("output \(buffers.outputID): its buffers were discarded")
        }
        ready.blank?.closeSyncFd()
        attach(ready.swapchain, attachment)
    }

    /// Let go of the prepared buffers no display took, but those `kept`.
    func discardPrepared(keeping kept: [PreparedScanoutBuffers] = []) {
        let kept = Set(kept.map(\.generation))
        for (generation, unused) in prepared where !kept.contains(generation) {
            unused.blank?.closeSyncFd()
            prepared[generation] = nil
        }
    }

    /// Draw `swapchain`'s output into it from the next frame, placed as
    /// `attachment` says.
    func attach(_ swapchain: ScanoutSwapchain, _ attachment: OutputAttachment) {
        let outputID = swapchain.outputID
        swapchains[outputID] = swapchain
        core.attachOutputGeometry(
            outputID: outputID,
            logicalX: attachment.logicalX, logicalY: attachment.logicalY,
            logicalWidth: attachment.logicalWidth, logicalHeight: attachment.logicalHeight,
            pixelWidth: UInt32(swapchain.width), pixelHeight: UInt32(swapchain.height),
            fractionalScale: attachment.fractionalScale)
        core.setOutputColor(
            outputID: outputID, color: attachment.color, targetBits: swapchain.bitsPerComponent)
    }

    /// Place an attached output as `attachment` says, keeping its buffers. The
    /// next frame composes the new placement in full.
    func reconfigure(_ outputID: UInt64, _ attachment: OutputAttachment) {
        guard let swapchain = swapchains[outputID] else { return }
        core.setOutputColor(
            outputID: outputID, color: attachment.color, targetBits: swapchain.bitsPerComponent)
        core.updateOutputGeometry(
            outputID: outputID,
            logicalX: attachment.logicalX, logicalY: attachment.logicalY,
            logicalWidth: attachment.logicalWidth, logicalHeight: attachment.logicalHeight,
            fractionalScale: attachment.fractionalScale)
    }

    func detach(_ outputID: UInt64) {
        guard swapchains.removeValue(forKey: outputID) != nil else { return }
        core.detachOutputGeometry(outputID: outputID)
    }
}

extension ScanoutRenderer: RendererPresenter {
    func clientBufferImported(
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquireFenceFD: Int32
    ) {
        clientBuffers[buffer.clientSurfaceID] = nil
        var retained: ClientScanoutBuffer?
        if clientStorage == .supported, !allocation.crossesDevices,
            let format = opaqueScanoutFormat(buffer.drmFormat)
        {
            retained = ClientScanoutBuffer.retain(
                gemTable: gemHandles,
                fd: buffer.fd,
                width: buffer.width,
                height: buffer.height,
                format: format,
                modifier: buffer.modifier,
                planes: buffer.planes,
                attachment: attachment,
                acquireFenceFd: acquireFenceFD)
        }
        clientBuffers[buffer.clientSurfaceID] = retained
        if retained == nil, acquireFenceFD >= 0 { close(acquireFenceFD) }
    }

    func clientBufferReleased(_ clientSurfaceID: UInt64) { clientBuffers[clientSurfaceID] = nil }
}
