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
@safe final class ScanoutRenderer: DirectScanoutPresenter, ThreadResident {
    /// The render device whose frames the displays scan out.
    let renderer: CompositorRenderer
    var core: RenderCore<VulkanRenderGPU> { renderer.core }
    /// The display devices it draws for, by their places among the
    /// presenter's, which another GPU's renderer draws for the rest of.
    private(set) var devices: [Int: ScanoutDevice] = [:]
    /// The device that scans clients' buffers out, if one does: the GPU's own
    /// display device, where it can tell whether it reads a client's memory.
    /// A GPU has one display device of its own.
    private var clientScanout: ScanoutDevice? { devices.values.first(where: \.scansOutClients) }

    private(set) var swapchains: [UInt64: ScanoutSwapchain] = [:]
    /// The buffers of bindings that show nothing yet, by the binding, until
    /// the display took them or did without.
    private var prepared: [UInt64: ScanoutSwapchain] = [:]
    /// Every frame submitted to the GPU and not yet completed. Even a retired
    /// output can have a rejected frame still in flight.
    private var framesAwaitingGpuCompletion: [CompositeFrame] = []
    /// By client surface, the buffer a display may scan out: the one the
    /// renderer imported last, where its client synchronizes explicitly.
    private var clientBuffers: [UInt64: ClientScanoutBuffer] = [:]
    /// The client surfaces whose buffer the display cannot read.
    private var unreadableSurfaces: Set<UInt64> = []
    /// By buffer, what scans it out, kept while the buffer lives so every
    /// attachment shares one framebuffer.
    private var framebuffers = ClientImportCache<KeptFramebuffer>()

    /// A buffer's framebuffer as the renderer's thread keeps it.
    private final class KeptFramebuffer: ClientImport {
        weak var buffer: AnyObject?
        let client: UInt64
        let framebuffer: ClientFramebuffer
        /// Whether the display can read the buffer's memory, which never
        /// moves.
        let isReadable: Bool

        init(
            _ framebuffer: ClientFramebuffer, isReadable: Bool, buffer: AnyObject, client: UInt64
        ) {
            self.framebuffer = framebuffer
            self.isReadable = isReadable
            self.buffer = buffer
            self.client = client
        }
    }

    /// The request being served.
    private var request: ScanoutFrameRequest?
    private var scanoutReason = ""
    /// The frame drawn last, until its step returns it.
    private(set) var offer: ScanoutOffer?

    /// The scene adopted last while a frame is prepared or decided on. One
    /// that comes to nothing, or a client's buffer that is refused, is drawn
    /// again from it.
    private var newest: ScenePublication?
    /// Whether the frame shows an animated scene at its own time.
    private var samplesScene = false

    /// A write the GPU finished returned the buffer that the binding
    /// `generation` of `outputID` waited for.
    var onBufferReady: ((_ outputID: UInt64, _ generation: UInt64) -> Void)?

    private var eligibilityChangeCount: UInt64 = 0

    init(renderer: CompositorRenderer) {
        self.renderer = renderer
    }

    /// Draw for the display device at `place` from now on.
    func join(_ device: ScanoutDevice, at place: Int) {
        precondition(devices[place] == nil, "display device \(place) joined twice")
        devices[place] = device
    }

    /// Draw for the display device at `place` no more; its outputs are
    /// detached. Once the GPU finished every frame, nothing here holds the
    /// device, so whoever opened it closes it with its last use.
    func leave(_ place: Int) {
        guard let device = devices.removeValue(forKey: place) else { return }
        prepared = prepared.filter { DeviceConnector(outputID: $0.value.outputID).device != place }
        renderer.waitForGpuIdle()
        retireCompletedFrames()
        if device.scansOutClients {
            clientBuffers = [:]
            unreadableSurfaces = []
            framebuffers = ClientImportCache()
        }
    }

    /// The display device that shows `outputID`, one this renderer draws for.
    private func device(of outputID: UInt64) -> ScanoutDevice {
        guard let device = devices[DeviceConnector(outputID: outputID).device] else {
            preconditionFailure("output \(outputID) is another renderer's")
        }
        return device
    }

    /// Submitted frames still draw into the buffers and signal their fences.
    deinit {
        renderer.waitForGpuIdle()
        for outputID in swapchains.keys { core.detachOutputGeometry(outputID: outputID) }
        rendererDrmLog.info("released")
    }

    // MARK: - Frames

    /// Take `publication` as what frames show from now on, for a request that
    /// gets no frame: every output's damage needs each revision.
    func adopt(_ publication: ScenePublication) {
        renderer.adopt(publication)
        newest = core.awaitsFrame ? publication : nil
    }

    /// No frame needs the newest scene again, whose lease ends.
    private func releaseNewest() { if !core.awaitsFrame { newest = nil } }

    /// Take `publication` as what frames show from now on and start
    /// `request`'s frame of it in `colorAdjustment`'s colors, or offer its
    /// client's buffer where that fills the output by itself.
    func start(
        _ request: ScanoutFrameRequest, of publication: ScenePublication,
        colorAdjustment: OutputColorAdjustment
    ) -> ScanoutStep {
        tracing(request) {
            adopt(publication)
            if swapchains[request.outputID]?.generation == request.generation {
                renderer.setColorAdjustment(colorAdjustment, outputID: request.outputID)
            }
            defer { renderer.recoverIfLost() }
            return start(request, adopted: publication, scansOut: true)
        }
    }

    /// Start `request`'s composed frame of `publication`, whose display
    /// refused the client's buffer that `start` offered. It fails once a later publication
    /// is adopted.
    func compose(
        _ request: ScanoutFrameRequest, of publication: ScenePublication
    ) -> ScanoutStep {
        tracing(request) {
            defer { renderer.recoverIfLost() }
            defer { releaseNewest() }
            return start(
                request, adopted: newest ?? publication, scansOut: false, isWhole: true)
        }
    }

    /// Record `request`'s frame of `publication`, prepared as `draft`, into
    /// the output's next buffer. Where what the frame was prepared from moved
    /// on, it is prepared again here from the newest scene, where nothing
    /// moves on meanwhile.
    func complete(
        _ request: ScanoutFrameRequest, of publication: ScenePublication,
        _ frame: PreparingFrame, draft: FrameDraft
    ) -> ScanoutDrawing {
        let step = tracing(request) {
            defer {
                renderer.recoverIfLost()
                releaseNewest()
                renderer.settleClientChanges()
            }
            if let drawing = complete(request, frame, draft: draft) { return .drawn(drawing) }
            Trace.plot("swift.renderer.prepare.restarted", request.outputID)
            switch start(
                request, adopted: newest ?? publication, scansOut: false, isWhole: true)
            {
            case .drawn(let drawing): return .drawn(drawing)
            case .preparing(let again):
                return .drawn(
                    complete(request, again, draft: again.claim.draft())
                        ?? ScanoutDrawing(outcome: .failed(.planning)))
            }
        }
        guard case .drawn(let drawing) = step else { preconditionFailure("a frame is complete") }
        return drawing
    }

    /// Have the output's callbacks serve `request` while `body` runs.
    private func serving<Result>(
        _ request: ScanoutFrameRequest, reason: String, _ body: (ScanoutSwapchain) -> Result
    ) -> Result? {
        guard let swapchain = swapchains[request.outputID],
            swapchain.generation == request.generation
        else { return nil }
        retireCompletedFrames()
        self.request = request
        scanoutReason = reason
        defer {
            self.request = nil
            offer = nil
        }
        return body(swapchain)
    }

    private func start(
        _ request: ScanoutFrameRequest, adopted publication: ScenePublication, scansOut: Bool,
        isWhole: Bool = false
    ) -> ScanoutStep {
        serving(request, reason: "no-candidate") { swapchain in
            swapchain.compositionColor = nil
            let shown = publication.sampled(at: request.targetNs)
            samplesScene = shown != nil
            switch core.startFrame(
                request.outputID, backend: self, adopted: shown ?? publication,
                scansOut: scansOut,
                isWhole: isWhole)
            {
            case .reported(let report): return .drawn(drawing(report, on: swapchain))
            case .claimed(let claim):
                renderer.noteClaim(outputID: request.outputID)
                return .preparing(PreparingFrame(claim: claim, scanoutReason: scanoutReason))
            }
        } ?? .drawn(ScanoutDrawing(outcome: .failed(.unavailable)))
    }

    /// Nil where the frame came to nothing because what it was prepared from
    /// moved on.
    private func complete(
        _ request: ScanoutFrameRequest, _ frame: PreparingFrame, draft: FrameDraft
    ) -> ScanoutDrawing? {
        serving(request, reason: frame.scanoutReason) { swapchain in
            core.completeFrame(draft, of: frame.claim, backend: self).map {
                drawing($0, on: swapchain)
            }
        } ?? ScanoutDrawing(outcome: .failed(.unavailable))
    }

    /// What `report` says of the frame just drawn for `swapchain`'s output.
    private func drawing(
        _ report: OutputFrameReport, on swapchain: ScanoutSwapchain
    ) -> ScanoutDrawing {
        swapchain.undecided?.telemetry = report.telemetry
        let waits = report.outcome == .failed(.acquisition) && swapchain.waitingForSlot
        return ScanoutDrawing(
            outcome: waits ? .blocked : report.outcome, offer: offer,
            scanoutReason: scanoutReason, copies: report.copies, telemetry: report.telemetry)
    }

    /// Trace `body` as the renderer's work on `request`. What is plotted
    /// meanwhile is about that request.
    private func tracing(
        _ request: ScanoutFrameRequest, _ body: () -> ScanoutStep
    ) -> ScanoutStep {
        let zone = Trace.beginZone("renderer.output_request")
        defer { zone.end() }
        guard Trace.enabled else { return body() }
        Trace.plot("frame.request_id", request.requestID)
        Trace.plot("swift.renderer.request.output_id", request.outputID)
        let step = body()
        guard case .drawn(let drawing) = step else { return step }
        // Closed sets of outcomes and reasons, none of which names a client.
        Trace.plot("frame.attempt.\(drawing.outcome)", UInt64(1))
        Trace.plot("frame.reason.\(drawing.scanoutReason)", UInt64(1))
        drawing.telemetry?.traceDrawing(
            request: request.requestID, uploads: renderer.clientUploadStats)
        return step
    }

    /// The display's answer to `offer`. One about a frame whose buffers were
    /// replaced meanwhile changes nothing.
    func settle(_ offer: ScanoutOffer, accepted: Bool) {
        core.settle(offer.frame, accepted: accepted)
        // A client's buffer that is refused is composed next.
        if accepted || !offer.isClientBuffer { releaseNewest() }
        guard let swapchain = swapchains[offer.outputID],
            let undecided = swapchain.undecided, undecided.frame == offer.frame
        else { return }
        swapchain.undecided = nil
        guard accepted else { return }
        swapchain.shownCover = offer.cover
        undecided.sync?.dropFence()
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
        let tracing = Trace.enabled
        let passes = tracing ? core.completedSubmissionPassTimes(serial) : []
        let gpuElapsedNs = tracing ? core.takeCompletedSubmissionGpuElapsedNs(serial) : nil
        core.releaseRetiredGpuResources(completedSubmissionSerial: serial)
        guard let accepted, accepted.frame.serial == serial, let sync = accepted.sync else {
            return nil
        }
        let cost = CompositionCost(
            clientAcquireCount: sync.clientAcquires.count,
            latestClientAcquireNs: tracing
                ? sync.clientAcquires.compactMap { $0.signalTimestampNs() }.max() : nil,
            gpuElapsedNs: gpuElapsedNs, passes: passes)
        accepted.telemetry?.traceCompletion(flip, offeredNs: accepted.offeredNs, cost: cost)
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
                if done || frame.sync.fence?.hasSignaled == true {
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
    private var awaitedFences: [Int32] {
        framesAwaitingGpuCompletion.compactMap { frame in
            frame.swapchain?.waitingForSlot == true ? frame.sync.fence?.fileDescriptor : nil
        }
    }

    /// Collect what the GPU finished. A buffer some output waits for ends the
    /// sleep, and so does the next thing to look at.
    func turn() -> OwnerThread.Wait {
        retireCompletedFrames()
        renderer.pollGpuWork()
        return .init(descriptors: awaitedFences, timeoutNs: renderer.gpuWorkPollDelay)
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
        // The frame shows this surface alone, which no plan says when the
        // buffer goes to the screen as it is.
        renderer.provideClientContent([clientSurfaceID], forOutput: frame.outputID)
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
        let display = device(of: swapchain.outputID)
        guard !display.allocation.crossesDevices else { return nil }
        let eligibility = candidate.evaluate(
            primaryPlaneFormats: swapchain.planes.formats,
            storage: !display.scansOutClients
                ? .unverifiedStorage
                : unreadableSurfaces.contains(candidate.rootClientSurfaceID)
                    ? .unreadableStorage : nil)
        guard case .eligible(let clientSurfaceID, _) = eligibility,
            let format = candidate.surface?.dmabuf?.format
        else { return eligibility }
        // A buffer goes to the screen as it is in the space the output shows
        // as it is, and converted where the primary plane's color pipeline
        // can take its conversion.
        switch clientColor(candidate.rootClientSurfaceID, format: format, on: swapchain) {
        case .shown(let planeColor):
            return .eligible(rootClientSurfaceID: clientSurfaceID, planeColor: planeColor)
        case .needsComposition: return .blockedOutput(.colorConversion)
        }
    }

    private enum ClientColor {
        /// The primary plane shows it, converted or, for nil, as it is.
        case shown(DrmPlaneColorSolution?)
        case needsComposition
    }

    /// How `swapchain`'s primary plane shows the buffer of `clientSurfaceID`,
    /// in `format`.
    private func clientColor(
        _ clientSurfaceID: UInt64, format: UInt32, on swapchain: ScanoutSwapchain
    ) -> ClientColor {
        let shown = clientColor(
            clientSurfaceID, isFloat: format == DrmFourcc.abgr16161616f, on: swapchain)
        guard case .shown(let color) = shown,
            let video = DrmVideo(
                format: format, encoding: renderer.clientSurfaceEncoding(clientSurfaceID))
        else { return shown }
        return swapchain.planes.decoding.flatMap {
            DrmPlaneColorSolution.decoding(
                video, by: $0, then: color, on: swapchain.planes.colorPipelines)
        }.map { .shown($0) } ?? .needsComposition
    }

    /// How it shows that buffer once its values are R'G'B'.
    private func clientColor(
        _ clientSurfaceID: UInt64, isFloat: Bool, on swapchain: ScanoutSwapchain
    ) -> ClientColor {
        let color = core.clientSurfaceColor(clientSurfaceID)
        let signal = signalColor(on: swapchain)
        if core.outputScanoutSpace(swapchain.outputID) == color.space,
            fits(color, on: swapchain), signal == nil || !isFloat
        {
            return .shown(signal)
        }
        return planeColor(of: color, isFloat: isFloat, on: swapchain).map { .shown($0) }
            ?? .needsComposition
    }

    // MARK: - Covered clients

    /// A cover larger than this part of its output costs the display more to
    /// read than composing the output costs.
    private static let largestCover = 0.5

    func showsCovered(_ cover: ClientCover, outputID: UInt64) -> Bool {
        guard let swapchain = swapchains[outputID] else { return false }
        swapchain.covering = nil
        let refusal = arrangeCover(cover, on: swapchain)
        if let refusal { scanoutReason = "cover:\(refusal.rawValue)" }
        if swapchain.loggedCover != .some(refusal) {
            swapchain.loggedCover = refusal
            logScanout(
                "output \(outputID): covered client \(refusal.map { "composed: \($0)" } ?? "shown")"
            )
        }
        return refusal == nil
    }

    /// Why the display cannot show a client's buffer under what covers it.
    enum CoverRefusal: String {
        case clientBuffer = "client buffer"
        case clientColor = "client color"
        case noOverlay = "no overlay plane"
        case size
        case coverColor = "cover color"
        case outputCurve = "output curve"
    }

    /// Settle how the next frame shows `cover`'s client on `swapchain`'s
    /// planes. Returns why it cannot.
    private func arrangeCover(
        _ cover: ClientCover, on swapchain: ScanoutSwapchain
    ) -> CoverRefusal? {
        let outputID = swapchain.outputID
        let display = device(of: outputID)
        // What `finishFrame` brought in is what the frame shows.
        guard display.scansOutClients, !display.allocation.crossesDevices,
            let client = clientBuffers[cover.clientSurfaceID],
            core.gpu.hasImport(
                forClientSurface: cover.clientSurfaceID, retaining: client.attachment),
            client.framebuffer.width >= UInt32(swapchain.width),
            client.framebuffer.height >= UInt32(swapchain.height),
            swapchain.planes.formats.supportsFormatModifier(
                client.framebuffer.format, client.framebuffer.modifier)
        else { return .clientBuffer }
        guard
            case .shown(let clientColor) = clientColor(
                cover.clientSurfaceID, format: client.framebuffer.format, on: swapchain)
        else { return .clientColor }
        var coverColor: DrmPlaneColorSolution?
        if let area = cover.area {
            let pixels = Double(swapchain.width) * Double(swapchain.height)
            guard swapchain.overlayShowsBuffers else { return .noOverlay }
            guard Double(area.width) * Double(area.height) <= pixels * Self.largestCover
            else { return .size }
            if swapchain.convertsCompositions {
                coverColor = planeColor(
                    of: .sRGB, isFloat: false, on: swapchain, plane: \.overlayColors)
                if coverColor == nil { return .coverColor }
            } else {
                coverColor = signalColor(on: swapchain, plane: \.overlayColors)
            }
            // Both planes reach the screen through one curve.
            guard coverColor?.outputCurve == clientColor?.outputCurve else { return .outputCurve }
        }
        swapchain.covering = .init(
            client: client, clientColor: clientColor, coverColor: coverColor)
        return nil
    }

    func presentCovered(
        _ offer: FrameOffer, cover: ClientCover, contributions: [FrameContribution]
    ) -> PresentationAnswer {
        guard let swapchain = swapchains[offer.outputID],
            cover.area == nil || swapchain.shownCover != nil
        else { return .refused }
        return present(
            offer, over: cover, under: cover.area == nil ? nil : swapchain.shownCover, sync: nil,
            contributions: contributions, on: swapchain)
    }

    /// Offer the client `showsCovered` agreed to under `image`.
    private func present(
        _ frame: FrameOffer, over cover: ClientCover, under image: ScanoutOffer.Cover?,
        sync: DrmRenderSync?, contributions: [FrameContribution], on swapchain: ScanoutSwapchain
    ) -> PresentationAnswer {
        guard let request, let covering = swapchain.covering else { return .refused }
        swapchain.covering = nil
        swapchain.undecided = .init(
            frame: frame, sync: sync, offeredNs: rendererMonotonicNowNs())
        scanoutReason = image == nil ? "direct" : "covered"
        let direct = FrameContribution.direct(
            clientSurfaceID: cover.clientSurfaceID,
            content: core.clientContent(clientSurfaceID: cover.clientSurfaceID),
            width: UInt32(swapchain.width), height: UInt32(swapchain.height))
        offer = ScanoutOffer(
            frame: frame, generation: request.generation, requestID: request.requestID,
            image: .client(covering.client, clientSurfaceID: cover.clientSurfaceID),
            planeColor: covering.clientColor, cover: image,
            // The lowest is the client itself.
            contributions: [direct] + contributions.dropFirst())
        return .pending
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

    /// Whether content of `color`, in the output's own encoding, is no
    /// brighter than its display: the final pass fits what is.
    private func fits(_ color: SurfaceColor, on swapchain: ScanoutSwapchain) -> Bool {
        guard let output = core.colorPipeline(outputID: swapchain.outputID)?.color,
            output.headroom > 1
        else { return true }
        return color.peak.map { Double($0) <= output.headroom + 1e-3 } ?? false
    }

    private typealias PlaneColors = ReferenceWritableKeyPath<
        ScanoutSwapchain, ScanoutSwapchain.PlaneColors
    >

    private func pipelines(
        of plane: PlaneColors, on swapchain: ScanoutSwapchain
    ) -> DrmPlaneColorPipelines? {
        plane == \.primaryColors
            ? swapchain.planes.colorPipelines : swapchain.planes.overlay?.colorPipelines
    }

    /// What `plane` of `swapchain`'s output converts a buffer of `color` with;
    /// nil when its pipelines cannot. Solved once per kind of buffer and output
    /// color pipeline.
    private func planeColor(
        of color: SurfaceColor, isFloat: Bool, on swapchain: ScanoutSwapchain,
        plane: PlaneColors = \.primaryColors
    ) -> DrmPlaneColorSolution? {
        guard let planes = pipelines(of: plane, on: swapchain),
            let pipeline = core.colorPipeline(outputID: swapchain.outputID)
        else { return nil }
        let buffer = ScanoutBufferColor(color: color, isFloat: isFloat)
        if let known = swapchain[keyPath: plane].buffers[buffer], known.pipeline == pipeline {
            return known.solution
        }
        let conversion = PlaneColorConversion(from: color, isFloat: isFloat, to: pipeline)
        var solution = conversion.flatMap {
            DrmColorSolver.solve($0, isFloat: isFloat, on: planes)
        }
        if solution?.outputCurve != nil {
            // Without a way to show the signal, every frame is the signal.
            solution?.cursor = signalColor(on: swapchain, plane: plane)?.cursor
            if solution?.cursor == nil { solution = nil }
        }
        swapchain[keyPath: plane].buffers[buffer] = (pipeline, solution)
        logScanout(
            "output \(swapchain.outputID): "
                + (solution.map { "pipeline \($0.pipeline ?? 0) converts \(color)" }
                    ?? (conversion == nil
                        ? "no plane takes \(color): it leaves the display's range"
                        : "no pipeline of \(planes.pipelines.map(\.name)) converts \(color)"))
        )
        return solution
    }

    /// What `plane` of `swapchain`'s output shows a buffer in the display's own
    /// space through, on an output with a curve; nil on any other, whose
    /// signal reaches the screen as it is.
    ///
    /// The curve stays while the output's frames alternate between buffers
    /// that need converting and ones that do not: only the plane changes, in
    /// the commit that changes its buffer, and the cursor over it stays.
    private func signalColor(
        on swapchain: ScanoutSwapchain, plane: PlaneColors = \.primaryColors
    ) -> DrmPlaneColorSolution? {
        guard let planes = pipelines(of: plane, on: swapchain), planes.hasOutputCurve,
            let pipeline = core.colorPipeline(outputID: swapchain.outputID)
        else { return nil }
        if let known = swapchain[keyPath: plane].signal, known.pipeline == pipeline {
            return known.solution
        }
        let solution = DrmColorSolver.signal(of: pipeline, on: planes)
        swapchain[keyPath: plane].signal = (pipeline, solution)
        return solution
    }

    // MARK: - Composition

    var defersGpuResourceRetirement: Bool { true }

    func presentableOutputIDs() -> [UInt64] { swapchains.keys.sorted() }

    /// The display said it takes a commit before the frame was asked for.
    func isReadyToPresent(_ outputID: UInt64) -> Bool { swapchains[outputID] != nil }

    /// The cursor changed, or a capture waits for what the display scans out.
    func wantsPresent(_ outputID: UInt64) -> Bool { request?.wantsPresent ?? false }

    func samplesAnimation(_ outputID: UInt64) -> Bool { samplesScene }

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
            ? planeColor(of: .sRGB, isFloat: false, on: swapchain) : nil
        swapchain.compositionColor = solution ?? signalColor(on: swapchain)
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
                if frame.sync.fence == nil {
                    let signal = frame.sync.copy == nil ? frame.copyWait : nil
                    guard frame.sync.exportFence(from: signal) else { return false }
                }
                return frame.sync.fence?.hasSignaled == false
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
            let slot = swapchain.recording?.reservation.buffer
        else { return nil }
        return swapchain.finalPassHistory.target(for: slot)
    }

    private func target(
        for swapchain: ScanoutSwapchain, frame: CompositeFrame
    ) -> VulkanFrameTarget {
        let slot = frame.reservation.buffer
        let held =
            slot.destination == nil
            ? VK_IMAGE_LAYOUT_GENERAL : VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL
        // A copied frame signals its copy, which signals the fence KMS waits on.
        return VulkanFrameTarget(
            image: slot.imageHandle,
            width: swapchain.width,
            height: swapchain.height,
            format: swapchain.format,
            tiling:
                VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: frame.drawing.hasSubmitted ? held : VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: swapchain.queueFamily,
            hasAlpha: false,
            kind: slot.destination == nil ? .drmScanout : .copySource,
            measureGPU: Trace.enabled,
            signalSemaphore: frame.copyWait?.semaphore ?? frame.sync.semaphore)
    }

    func didSubmitTarget(_ recorded: RecordedFrame) -> Bool {
        guard let swapchain = swapchains[recorded.outputID], let frame = swapchain.recording else {
            return false
        }
        return finalize(
            swapchain, frame: frame, serial: recorded.serial, written: recorded.written,
            clientSurfaces: recorded.acquiredClientSurfaceIDs)
    }

    /// `frame` was submitted to the GPU at `serial`, having `written` those
    /// pixels of its buffer; all of them when nil.
    private func finalize(
        _ swapchain: ScanoutSwapchain, frame: CompositeFrame, serial: UInt64,
        written: Region?, clientSurfaces: [UInt64]
    ) -> Bool {
        let sync = frame.sync
        let slot = frame.reservation.buffer
        precondition(sync.submissionSerial == 0 && serial != 0)
        sync.submissionSerial = serial
        frame.drawing.hasSubmitted = true
        framesAwaitingGpuCompletion.append(frame)
        plotFramesAwaitingGpu()
        var copied = true
        if let destination = frame.drawing.copyDestination, let copy = frame.drawing.copy,
            let wait = frame.copyWait
        {
            let submission = copy.submit(
                .rendered(slot.buffer.image, wait), into: destination,
                width: UInt32(swapchain.width), height: UInt32(swapchain.height),
                areas: written, signal: sync.completion)
            sync.copy = submission.map { (copy, $0) }
            copied = submission != nil
            // The render signaled a binary semaphore that no copy waited on.
            // Keep it in this frame, never signal it on the next one.
            // The destination lacks what the slot now holds.
            if !copied {
                frame.drawing.copyWait = nil
                swapchain.finalPassHistory.invalidate()
            }
        }
        let clientAcquires = renderer.takeClientAcquires(for: clientSurfaces)
        guard copied, sync.exportFence() else {
            logScanout(
                "output \(swapchain.outputID): "
                    + (copied ? "vkGetSemaphoreFdKHR failed" : "the frame's copy was refused"))
            return false
        }
        sync.clientAcquires = clientAcquires
        return true
    }

    func discardAcquiredTarget(_ outputID: UInt64) { swapchains[outputID]?.recording = nil }

    /// Offer the recorded frame. Its display answers once `draw` returned it.
    func present(_ recorded: RecordedFrame) -> PresentationAnswer {
        guard let request, let swapchain = swapchains[recorded.outputID],
            let frame = swapchain.recording, let fence = frame.sync.fence
        else { return .refused }
        swapchain.recording = nil
        if let cover = recorded.cover, let area = cover.area {
            return present(
                recorded.offer, over: cover,
                under: .init(
                    buffer: frame.reservation, fence: fence, area: area,
                    planeColor: swapchain.covering?.coverColor),
                sync: frame.sync, contributions: recorded.contributions, on: swapchain)
        }
        swapchain.undecided = .init(
            frame: recorded.offer, sync: frame.sync, offeredNs: rendererMonotonicNowNs())
        offer = ScanoutOffer(
            frame: recorded.offer, generation: request.generation, requestID: request.requestID,
            image: .composed(frame.reservation, fence: fence),
            planeColor: swapchain.compositionColor, contributions: recorded.contributions)
        return .pending
    }

    func didPresentFrame() {}

    // MARK: - Outputs

    /// Make the buffers `request` asks for. Nothing its output shows changes
    /// before they are attached.
    func prepareBuffers(
        _ request: ScanoutBufferRequest
    ) throws(OutputAttachFailure) -> PreparedScanoutBuffers {
        let outputID = request.outputID
        let display = device(of: outputID)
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
                copyDestination: display.allocation.crossesDevices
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
        var slots: [SlotDrawing] = []
        for index in 0..<2 {
            guard
                let slot = makeSlot(
                    on: display, width: request.width, height: request.height, format: format)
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
        prepared[request.generation] = swapchain
        let preservesSRGB =
            OutputColorPipeline(color: request.color, targetBits: swapchain.bitsPerComponent)
            .preservesSRGB
        return PreparedScanoutBuffers(
            outputID: outputID, generation: request.generation, first: first, layouts: layouts,
            bitsPerComponent: swapchain.bitsPerComponent,
            description: "preserves_srgb=\(preservesSRGB) "
                + "scanout=\(drmFourccName(format.format)) "
                + "modifiers=\(slots.map { "0x" + String($0.slot.modifier, radix: 16) })"
                + (format.copySourceModifiers.isEmpty
                    ? "" : " copied_from=0x\(String(slots[0].slot.buffer.modifier, radix: 16))")
                + passedOver(format.format, planes: planes, hdr: hdr, on: display))
    }

    /// The preferred formats the output passed over for `chosen`, and which
    /// side lacked each: the plane, the renderer's render targets, or its
    /// linear copies.
    private func passedOver(
        _ chosen: UInt32, planes: DisplayPlaneFacts, hdr: Bool, on display: ScanoutDevice
    ) -> String {
        let preferred = scanoutFormatPreference(
            linkBitsPerComponent: planes.linkBitsPerComponent, hdr: hdr)
        let skipped = preferred.prefix { $0 != chosen }.map { format -> String in
            var lacking: [String] = []
            if planes.formats.get(format) == nil { lacking.append("plane") }
            if !core.gpu.renderTargetDmaBufFormats.contains(where: { $0.format == format }) {
                lacking.append("render")
            }
            if display.allocation.crossesDevices,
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

    private func makeSlot(
        on display: ScanoutDevice, width: UInt32, height: UInt32, format: ScanoutFormat
    ) -> SlotDrawing? {
        switch display.allocation {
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
            return SlotDrawing(ScanoutSlot(buffer: buffer, framebuffer: framebuffer))
        case .copied(let render):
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
            guard
                let framebuffer = destination.exported.makeFramebuffer(
                    importingInto: display.gemHandles)
            else {
                rendererDrmLog.error(
                    "importing the copied frame's buffer into the display failed "
                        + "errno=\(rendererErrno())")
                return nil
            }
            return SlotDrawing(
                ScanoutSlot(
                    buffer: buffer, framebuffer: framebuffer, destination: destination.exported),
                copy: copy, into: destination.image)
        }
    }

    /// Write black into the first of `buffers`, for a modeset that shows it
    /// before any frame. Returns the fence that signals the write.
    func drawBlack(into buffers: PreparedScanoutBuffers) -> SyncFile? {
        guard let swapchain = prepared[buffers.generation] else { return nil }
        swapchain.finalPassHistory.invalidate()
        guard
            let frame = CompositeFrame(
                swapchain: swapchain, reservation: buffers.first, device: core.gpu.device),
            let serial = core.clearForModeset(target(for: swapchain, frame: frame)),
            finalize(swapchain, frame: frame, serial: serial, written: nil, clientSurfaces: [])
        else { return nil }
        return frame.sync.fence
    }

    /// Draw the output of `buffers` into them from the next frame, placed as
    /// `attachment` says.
    func attach(_ buffers: PreparedScanoutBuffers, _ attachment: OutputAttachment) {
        guard let ready = prepared.removeValue(forKey: buffers.generation) else {
            preconditionFailure("output \(buffers.outputID): its buffers were discarded")
        }
        attach(ready, attachment)
    }

    /// Let go of the prepared buffers no display took, but those for the
    /// bindings `kept`.
    func discardPrepared(keeping kept: Set<UInt64> = []) {
        prepared = prepared.filter { kept.contains($0.key) }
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
        renderer.forgetDrawnSurfaces(of: outputID)
        releaseNewest()
    }
}

extension ScanoutRenderer: RendererPresenter {
    func clientBufferImported(
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquireFence: SyncFile
    ) {
        clientBufferReleased(buffer.clientSurfaceID)
        guard let clientScanout, let format = opaqueScanoutFormat(buffer.drmFormat),
            let kept = framebuffer(for: buffer, format: format, on: clientScanout)
        else { return }
        guard kept.isReadable else {
            unreadableSurfaces.insert(buffer.clientSurfaceID)
            return
        }
        clientBuffers[buffer.clientSurfaceID] = ClientScanoutBuffer(
            kept.framebuffer, attachment: attachment, acquireFence: acquireFence)
    }

    /// What scans out `buffer` on `display`: the framebuffer an earlier
    /// attachment of the buffer kept, or a new one.
    private func framebuffer(
        for buffer: ImportedClientBuffer, format: UInt32, on display: ScanoutDevice
    ) -> KeptFramebuffer? {
        framebuffers.dropReleased()
        if let kept = framebuffers.take(buffer.identity) {
            _ = framebuffers.keep(kept)
            return kept
        }
        guard
            let made = ClientFramebuffer.retain(
                gemTable: display.gemHandles, fd: buffer.fd, width: buffer.width,
                height: buffer.height, format: format, modifier: buffer.modifier,
                planes: buffer.planes)
        else { return nil }
        let kept = KeptFramebuffer(
            made, isReadable: made.isReadable(under: display.clientStorage),
            buffer: buffer.identity, client: buffer.client)
        _ = framebuffers.keep(kept)
        return kept
    }

    /// The framebuffer kept for the buffer `identity`, if any.
    func keptFramebuffer(_ identity: AnyObject) -> ClientFramebuffer? {
        framebuffers.imports.first { $0.buffer === identity }?.framebuffer
    }

    func clientBufferReleased(_ clientSurfaceID: UInt64) {
        clientBuffers[clientSurfaceID] = nil
        unreadableSurfaces.remove(clientSurfaceID)
    }

    /// Displays still showing the buffer keep its framebuffer until they
    /// replace it.
    func clientBufferDestroyed(_ identity: AnyObject) { framebuffers.release(identity) }

    /// Every output's buffers are imported into the replacement device and
    /// drawn in full, while the displays keep showing what they show. The
    /// lost device's queue was waited on, so none of its frames writes a
    /// buffer any more; an output that waited for one takes frames again.
    func deviceReplaced() -> Bool {
        framesAwaitingGpuCompletion.removeAll()
        plotFramesAwaitingGpu()
        let device = core.gpu.device
        let waiting = swapchains.values.filter(\.waitingForSlot)
        for swapchain in Array(swapchains.values) + Array(prepared.values) {
            guard swapchain.reimport(on: device) else {
                rendererDrmLog.error(
                    "output \(swapchain.outputID): its buffers could not be imported anew")
                return false
            }
        }
        for swapchain in waiting { onBufferReady?(swapchain.outputID, swapchain.generation) }
        return true
    }
}
