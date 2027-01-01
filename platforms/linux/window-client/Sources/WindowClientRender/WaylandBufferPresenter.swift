internal import DmaBufLayout
internal import BitmeadowGraphics
// One Wayland surface's presentation from buffers the application allocates.
//
// GBM allocates every buffer for rendering and scanout in a format and
// modifier this presenter chooses, from the surface's DMA-BUF feedback, and
// the compositor imports it as a `wl_buffer`. When the feedback names
// another GPU, the one whose outputs show most of the surface, frames still
// render on this device and each is copied into linear memory that GPU
// samples, as Mesa's Vulkan WSI does. Every commit carries the
// buffer, its damage, the acquire point its rendering signals, the release
// point the compositor signals when it is done with it, the frame clock's
// frame and feedback requests in one `wl_surface.commit`. The animation
// target predicts presentation. Interactive content can show as soon as ready.
//
// LIFETIME: a buffer is reused only once its release point signals. A pool
// replaced by a new size, content range, or feedback keeps each buffer the
// compositor still holds until its release point signals. Releasing the
// presenter waits for its own rendering to finish; the compositor keeps any
// buffer it imported through the DMA-BUF's own reference.

#if os(Linux)
import Dispatch
internal import BitmeadowPresentation
import Glibc
internal import FrameExecution
internal import BitmeadowRendering
internal import RenderModel
import BitmeadowDiagnostics
internal import Drm
internal import Gbm
internal import Renderer
internal import RendererVulkan
internal import Tracy
internal import Vulkan
internal import BitmeadowWindowClientWayland
internal import WaylandClientDispatch
import WaylandProtocolTypes

/// Presents one Wayland surface from a pool of client-allocated DMA-BUFs with
/// per-buffer timelines. The compositor either signals a timeline point
/// directly or returns a buffer whose reservation supplies the release fence.
@safe final class WaylandBufferPresenter: PresentationBackend {

    /// The buffers a surface keeps: one the compositor shows, one queued, one
    /// rendering.
    static let poolCapacity = 3

    /// A buffer and the timeline its commits synchronize on. Each buffer has
    /// its own timeline, its acquire and release points alternating on it: a
    /// timeline is one counter, so a later point signaling implies every
    /// earlier one, and one timeline shared by several buffers would report a
    /// buffer released when the next frame's rendering ends, while the
    /// compositor still reads it.
    /// The linear memory a frame rendered on this device is copied into, for
    /// a compositor GPU that samples none of the layouts it renders in.
    private struct Handover {
        let destination: ExportedDmaBufImage
        let image: VkOwnedImageBox
        let copy: DmaBufImageCopy
        /// Signaled when the frame's rendering ends; its copy waits on it.
        let rendered: RenderCompletionSemaphore
    }

    private final class PoolBuffer {
        /// Where frames render.
        let image: GbmRenderTarget
        /// Where each frame is copied for the compositor; nil when it reads
        /// `image` itself.
        let handover: Handover?
        let buffer: WaylandRenderProxy<WlBufferClient>
        // Export consumes the binary payload. Keep the semaphore itself alive
        // until the release point permits another submission to this buffer.
        /// Signaled when the frame the compositor reads is ready.
        let completion: RenderCompletionSemaphore
        let timeline: DrmSyncobjTimeline
        let timelineProxy: WaylandRenderProxy<WpLinuxDrmSyncobjTimelineV1Client>?
        /// The point the compositor signals once it no longer reads the
        /// buffer; nil until the buffer is first committed.
        var releasePoint: DrmSyncPoint?
        var use: BitmeadowSurfaceUse?
        /// Whether a frame was rendered into it, whose pixels it keeps.
        var holdsFrame = false
        private var lastPoint: UInt64 = 0

        init(
            image: GbmRenderTarget, handover: Handover?, buffer: WaylandRenderProxy<WlBufferClient>,
            completion: RenderCompletionSemaphore, timeline: DrmSyncobjTimeline,
            timelineProxy: WaylandRenderProxy<WpLinuxDrmSyncobjTimelineV1Client>?
        ) {
            self.completion = completion
            self.image = image
            self.handover = handover
            self.buffer = buffer
            self.timeline = timeline
            self.timelineProxy = timelineProxy
        }

        /// The DMA-BUF the compositor reads.
        var shared: (fileDescriptor: Int32, modifier: UInt64) {
            guard let memory = handover?.destination else {
                return (image.fileDescriptor, image.modifier)
            }
            return (memory.fileDescriptor, memory.modifier)
        }

        weak var presenter: WaylandBufferPresenter?

        // A Wayland release ends the compositor's ownership. Include all
        // submitted reads and writes in the fence before granting reuse.
        func release(_ identity: UInt) {
            guard timelineProxy == nil, let releasePoint, let presenter, let use,
                use.receiveRelease(bufferID: identity, point: releasePoint.point)
            else { return }
            guard
                let fence = DmaBufSync.exportSyncFile(
                    dmabufFd: shared.fileDescriptor, flags: DmaBufSync.write),
                releasePoint.importSyncFile(fence.fd)
            else {
                presenter.log.error("cannot acquire the compositor's DMA-BUF release fence")
                presenter.failed = true
                presenter.releaseWake.signalRenderWork()
                return
            }
        }

        var isReleased: Bool {
            guard releasePoint?.isSignaled ?? true else { return false }
            use?.finishRelease(.signalled)
            use = nil
            return true
        }

        /// The next point on the buffer's timeline.
        func nextPoint() -> DrmSyncPoint {
            lastPoint &+= 1
            return DrmSyncPoint(timeline: timeline, point: lastPoint)
        }

        deinit {
            use?.finishRelease(.detached)
        }
    }

    /// The buffer one frame renders into, from acquire to commit.
    private struct Frame {
        let buffer: PoolBuffer
        let permit: WaylandRenderState
        /// The description the frame renders in; nil for sRGB.
        let description: WaylandRenderProxy<WpImageDescriptionV1Client>?
        var acquirePoint: DrmSyncPoint?
    }

    /// What a pool's buffers are: their size, format, and modifiers.
    struct Layout: Equatable {
        var width: Int32
        var height: Int32
        var drmFormat: UInt32
        /// The modifiers of the buffers the compositor reads.
        var modifiers: [UInt64]
        /// The modifiers frames render in before each is copied into a
        /// linear buffer, for a compositor GPU other than this device; nil
        /// when frames render into the buffers the compositor reads.
        var copiedFrom: [UInt64]?

        /// Whether a pool buffer that renders in `image` and hands the
        /// compositor memory of `shared` modifier, copied from `image` or
        /// not, has this layout.
        func accepts(image: GbmRenderTarget, shared modifier: UInt64, copied: Bool) -> Bool {
            guard image.width == width, image.height == height, image.drmFormat == drmFormat,
                modifiers.contains(modifier)
            else { return false }
            guard let copiedFrom else { return !copied }
            return copied && copiedFrom.contains(image.modifier)
        }
    }

    /// DRM_FORMAT_MOD_LINEAR.
    static let linearModifier: UInt64 = 0

    let outputID: UInt64
    private let gpu: VulkanRenderGPU
    private let surface: WaylandRenderProxy<WlSurfaceClient>
    private let dmaBuf: WaylandRenderProxy<ZwpLinuxDmabufV1Client>
    private let syncobj: WaylandRenderProxy<WpLinuxDrmSyncobjManagerV1Client>?
    private let syncobjSurface: WaylandRenderProxy<WpLinuxDrmSyncobjSurfaceV1Client>?
    private let gbm: GbmDevice
    private let drmDevice: DrmDeviceLifetime
    var launchCheck: DesktopLaunchCheck?
    private let releaseWake: any AsyncRenderWakeSink
    private let endpoint: WaylandRenderEndpoint
    private let surfaceColor: WaylandRenderProxy<WpColorManagementSurfaceV1Client>?
    private let compositor: WaylandRenderProxy<WlCompositorClient>?
    private var targetDescription: WaylandRenderProxy<WpImageDescriptionV1Client>?
    private var extended = false
    private var opaqueSize: (width: Int32, height: Int32)?
    var state: WaylandRenderState?
    private var tranches: [BitmeadowDesktopDmaBufTranche]
    private var feedbackDirty = true
    private let log = BitmeadowLogger(subsystem: "window-client-present")

    private var opaqueBacking = false

    func prepareSurfaceHints(_ frame: PreparedFrame) {
        guard outputID == frame.outputID else { return }
        opaqueBacking = frame.isOpaque
    }

    /// The clock that paces the surface's frames.
    let frameClock: BitmeadowSurfaceFrameClock
    /// The presentation the frame being rendered aims at, which its commit
    /// asks the compositor to wait for; nil presents as soon as it is ready.
    var frameTarget: FrameTarget?
    /// Whether presentation failed beyond recovery: the device or the
    /// compositor connection is gone.
    private(set) var failed = false

    private(set) var pixelWidth: Int32 = 0
    private(set) var pixelHeight: Int32 = 0
    private var contentRange: ContentRange = .standard
    private var layout: Layout?
    private var pool: [PoolBuffer] = []
    /// Buffers of replaced pools the compositor still holds.
    private var retiring: [PoolBuffer] = []
    private var frame: Frame?
    /// What each buffer of the pool lacks.
    private let history = FinalPassHistory()
    /// What changed since the last frame the compositor received; nil when
    /// everything may have.
    private var unreported: Region?
    /// One watch per held buffer while no buffer is free; the first release
    /// wakes the run loop and cancels them all.
    private var releaseWatches: [any DispatchSourceRead] = []

    init(
        gpu: VulkanRenderGPU, outputID: UInt64, routes: SurfaceRoutes,
        drmDevice: DrmDeviceLifetime, gbm: GbmDevice, releaseWake: any AsyncRenderWakeSink,
        receive: @escaping WaylandRenderReceiver
    ) {
        let endpoint = WaylandRenderEndpoint(surface: routes.surface, receive: receive)
        self.endpoint = endpoint
        self.gpu = gpu
        self.outputID = outputID
        surface = endpoint.borrow(routes.surface)
        dmaBuf = endpoint.borrow(routes.dmaBuf)
        syncobj = routes.syncobj.map(endpoint.borrow)
        syncobjSurface = routes.syncSurface.map(endpoint.borrow)
        surfaceColor = routes.color.map(endpoint.borrow)
        compositor = routes.compositor.map(endpoint.borrow)
        frameClock = BitmeadowSurfaceFrameClock(
            surface: surface, presentation: routes.presentation.map(endpoint.borrow))
        self.drmDevice = drmDevice
        self.gbm = gbm
        self.releaseWake = releaseWake
        tranches = []
    }

    func receive(_ id: UInt, _ event: WaylandRenderEvent) {
        if case .released = event {
            (pool + retiring).first { $0.buffer.identity == id }?.release(id)
        } else {
            frameClock.receive(id, event)
        }
    }

    deinit {
        for watch in releaseWatches { watch.cancel() }
        // The exported signal can precede the end of the submission that
        // references the image and semaphore. Drain the producer queue on
        // final surface teardown only, never between frames or on resize.
        if !pool.isEmpty || !retiring.isEmpty { gpu.waitForIdle() }
    }

    /// Size the surface's buffers in device pixels. The pool reallocates
    /// before the next frame.
    func configure(_ config: SurfaceConfiguration) {
        pixelWidth = max(1, config.width)
        pixelHeight = max(1, config.height)
        targetDescription = config.description.map(endpoint.borrow)
        extended = config.color == nil
        opaqueSize = config.opaque
        if tranches != config.tranches { feedbackChanged(config.tranches) }
    }

    // MARK: PresentationBackend

    var defersGpuResourceRetirement: Bool { true }
    var sampling = false
    func samplesAnimation(_ outputID: UInt64) -> Bool { sampling && self.outputID == outputID }

    func presentableOutputIDs() -> [UInt64] {
        failed ? [] : [outputID]
    }

    func isReadyToPresent(_ outputID: UInt64) -> Bool {
        guard outputID == self.outputID, !failed, frame == nil,
            frameClock.ready, state?.current == true
        else { return false }
        retiring.removeAll { $0.isReleased }
        if pool.count + retiring.count < Self.poolCapacity || availableBuffer() != nil {
            return true
        }
        watchForRelease()
        return false
    }

    /// Hold `contentRange`'s colors from the next frame: the pool reallocates
    /// in the format that holds them.
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {
        guard outputID == self.outputID, contentRange != self.contentRange else { return }
        self.contentRange = contentRange
        log.info(
            "output \(outputID) holds "
                + (contentRange == .extended ? "extended-range" : "standard-range")
                + " content")
    }

    func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? {
        guard outputID == self.outputID, !failed, frame == nil,
            let permit = state, permit.current
        else { return nil }
        retiring.removeAll { $0.isReleased }
        guard let layout = currentLayout() else { return nil }
        if layout != self.layout { replacePool(with: layout) }
        let buffer: PoolBuffer
        if let available = availableBuffer() {
            buffer = available
        } else if pool.count + retiring.count < Self.poolCapacity, let allocated = allocate(layout)
        {
            pool.append(allocated)
            buffer = allocated
        } else {
            watchForRelease()
            return nil
        }
        for watch in releaseWatches { watch.cancel() }
        releaseWatches = []
        frame = Frame(buffer: buffer, permit: permit, description: targetDescription)
        if let handover = buffer.handover {
            return buffer.image.copiedFrameTarget(
                signaling: handover.rendered, holdingFrame: buffer.holdsFrame,
                measureGPU: Trace.enabled)
        }
        return buffer.image.frameTarget(
            signaling: buffer.completion, holdingFrame: buffer.holdsFrame,
            measureGPU: Trace.enabled)
    }

    /// The pool's format follows the content's colors, unless frames are
    /// encoded for the display.
    func holdsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool {
        outputID == self.outputID && (contentRange == .standard || extended)
    }

    func finalPassTarget(_ outputID: UInt64) -> FinalPassHistory.Target? {
        guard outputID == self.outputID, let frame else { return nil }
        return history.target(for: frame.buffer)
    }

    /// The frame's rendering is submitted: its completion fence becomes the
    /// buffer's acquire point, or that of its copy into the buffer the
    /// compositor reads.
    func didSubmitTarget(_ recorded: RecordedFrame) -> Bool {
        guard recorded.outputID == outputID, var frame else { return false }
        frame.buffer.holdsFrame = true
        if let handover = frame.buffer.handover {
            let image = frame.buffer.image
            guard
                handover.copy.submit(
                    .rendered(image.copySource, handover.rendered), into: handover.image,
                    width: image.width, height: image.height,
                    areas: recorded.written, signal: frame.buffer.completion)
                    != nil
            else {
                log.error("output \(outputID): the frame's copy for the compositor failed")
                failed = true
                return false
            }
        }
        guard let fence = frame.buffer.completion.exportSyncFile() else {
            log.error("output \(outputID): the frame's completion fence did not export")
            failed = true
            return false
        }
        defer { close(fence) }
        let acquire = frame.buffer.nextPoint()
        guard acquire.importSyncFile(fence) else {
            log.error("output \(outputID): the acquire point did not take the fence")
            failed = true
            return false
        }
        if syncobjSurface == nil
            && !DmaBufSync.importSyncFile(
                dmabufFd: frame.buffer.shared.fileDescriptor, flags: DmaBufSync.write,
                syncFd: fence)
        {
            log.error("output \(outputID): cannot attach the rendering fence to the DMA-BUF")
            failed = true
            return false
        }
        frame.acquirePoint = acquire
        self.frame = frame
        return true
    }

    /// Commit the frame's buffer with its synchronization, damage, timing,
    /// and the frame clock's requests.
    var observation: (WindowFrameProbe, UInt64)?

    func present(_ recorded: RecordedFrame) -> PresentationAnswer {
        guard recorded.outputID == outputID, let frame, let acquire = frame.acquirePoint else {
            return .refused
        }
        self.frame = nil
        let target = frameTarget
        frameTarget = nil
        let release = frame.buffer.nextPoint()
        // The compositor may refuse this commit after it was sent, and then
        // still lacks what it changed.
        if let changed = recorded.changed {
            unreported = unreported?.union(changed).bounded(to: FrameDamage.maximumRectangles)
        } else {
            unreported = nil
        }
        let image = frame.buffer.image
        let damage =
            unreported?.rectangles
            ?? [RegionRect(x: 0, y: 0, width: Int32(image.width), height: Int32(image.height))]
        let use = BitmeadowSurfaceUse(
            bufferID: frame.buffer.buffer.identity, releasePoint: release.point)
        let check = launchCheck
        launchCheck = nil
        do {
            guard let target else { throw WaylandProxyError.staleSurface }
            use.onFeedback = { [permit = frame.permit, submission = recorded.submission] in
                submission.trace(
                    $0, presentedNanoseconds: $1, target: target.presentationNanoseconds)
                if $0 == .presented && permit.current { check?.resolve() }
            }
            try frameClock.commit(
                frame.permit, use: use, target: target,
                observe: observation.map { probe, generation in
                    let id = WindowFrameProbe.ID(
                        window: outputID, generation: generation, serial: recorded.serial)
                    return { probe.observe(id, $0) }
                },
                completion: {
                    [weak self, weak buffer = frame.buffer, submission = recorded.submission]
                    outcome in
                    submission.trace(outcome, of: use)
                    if outcome == .committed { self?.unreported = Region() }
                    guard outcome != .committed, let buffer, buffer.use === use else { return }
                    buffer.releasePoint = acquire
                    buffer.use = nil
                    self?.releaseWake.signalRenderWork()
                }
            ) { () throws(WaylandProxyError) in
                if let syncobjSurface, let timeline = frame.buffer.timelineProxy {
                    try syncobjSurface.setAcquirePoint(
                        timeline: timeline, point_hi: UInt32(acquire.point >> 32),
                        point_lo: UInt32(truncatingIfNeeded: acquire.point))
                    try syncobjSurface.setReleasePoint(
                        timeline: timeline, point_hi: UInt32(release.point >> 32),
                        point_lo: UInt32(truncatingIfNeeded: release.point))
                }
                if let surfaceColor, let description = frame.description {
                    try surfaceColor.setImageDescription(
                        image_description: description, render_intent: .perceptual)
                }
                if let compositor {
                    if opaqueBacking, let size = opaqueSize {
                        let region = try compositor.createRegion()
                        try region.add(x: 0, y: 0, width: size.width, height: size.height)
                        try surface.setOpaqueRegion(region: region)
                        try region.destroy()
                    } else {
                        try surface.setOpaqueRegion(region: nil)
                    }
                }
                try surface.attach(buffer: frame.buffer.buffer, x: 0, y: 0)
                for area in damage {
                    try surface.damageBuffer(
                        x: area.x, y: area.y, width: area.width, height: area.height)
                }
            }
        } catch {
            frame.buffer.releasePoint = acquire
            if let reason = error as? WaylandProxyError,
                reason == .staleSurface || reason == .queueFull
            {
                releaseWake.signalRenderWork()
                return .refused
            }
            log.error("output \(outputID): commit failed: \(error)")
            failed = true
            return .refused
        }
        frame.buffer.use = use
        frame.buffer.releasePoint = release
        return .accepted
    }

    /// The frame was not committed. A submitted frame's buffer is free once
    /// its rendering ends; an unsubmitted one is free now.
    func discardAcquiredTarget(_ outputID: UInt64) {
        guard outputID == self.outputID, let frame else { return }
        self.frame = nil
        frame.buffer.releasePoint = frame.acquirePoint
    }

    func didPresentFrame() {
        retiring.removeAll { $0.isReleased }
    }

    // MARK: Pool

    private func availableBuffer() -> PoolBuffer? {
        pool.first { $0.isReleased }
    }

    private func feedbackChanged(_ tranches: [BitmeadowDesktopDmaBufTranche]) {
        feedbackDirty = true
        self.tranches = tranches
    }

    /// The layout the next frame's buffer has: the format that holds the
    /// content's colors, in the layouts the feedback prefers.
    private func currentLayout() -> Layout? {
        // A frame rendered to the compositor's preference is encoded for its
        // display: eight bits hold it.
        let preferred =
            contentRange == .extended && extended
            ? DrmFourcc.abgr16161616f : DrmFourcc.argb8888
        if !feedbackDirty, var current = layout, current.drmFormat == preferred {
            current.width = pixelWidth
            current.height = pixelHeight
            return current
        }
        feedbackDirty = false
        let linear = DmaBufFormatModifier(format: preferred, modifier: Self.linearModifier)
        if let chosen = Self.layout(
            from: tranches, format: preferred, width: pixelWidth, height: pixelHeight,
            isOwnDevice: drmDevice.matches,
            renderable: gpu.renderTargetDmaBufFormats.filter { $0.format == preferred }
                .map(\.modifier),
            copiesToLinear: gpu.copyDestinationDmaBufFormats.contains(linear))
        {
            if chosen.copiedFrom != nil, layout?.copiedFrom == nil {
                log.info(
                    "output \(outputID) shows on a GPU other than its own: each frame is "
                        + "copied into linear memory that GPU samples")
            }
            return chosen
        }
        if layout != nil || !failed {
            log.error("output \(outputID): no buffer format both sides share")
        }
        failed = true
        return nil
    }

    /// The layout of a surface's buffers in `format`, from its feedback's
    /// `tranches`, most preferred first, on a device that renders in the
    /// `renderable` modifiers and can copy into linear memory when
    /// `copiesToLinear`. Feedback for this device gives the modifiers of its
    /// most preferred tranches that the device renders in. Feedback that
    /// names only another GPU has frames render here and each copied into
    /// linear memory, which that GPU must sample. Nil when the two sides
    /// share no layout.
    static func layout(
        from tranches: [BitmeadowDesktopDmaBufTranche], format: UInt32, width: Int32,
        height: Int32, isOwnDevice: (UInt64) -> Bool, renderable: [UInt64],
        copiesToLinear: Bool
    ) -> Layout? {
        let own = tranches.filter { $0.targetDevice.map(isOwnDevice) == true }
        guard own.isEmpty else {
            let renderable = Set(renderable)
            let composable = Set(
                own.filter { !$0.isScanout }.flatMap(\.formats)
                    .filter { $0.format == format && renderable.contains($0.modifier) }
                    .map(\.modifier))
            var seen = Set<UInt64>()
            var modifiers: [UInt64] = []
            for tranche in own {
                for pair in tranche.formats
                where pair.format == format && composable.contains(pair.modifier)
                    && seen.insert(pair.modifier).inserted
                {
                    modifiers.append(pair.modifier)
                }
            }
            guard !modifiers.isEmpty else { return nil }
            return Layout(width: width, height: height, drmFormat: format, modifiers: modifiers)
        }
        let linear = BitmeadowDesktopDmaBufFormat(format: format, modifier: linearModifier)
        guard copiesToLinear, !renderable.isEmpty,
            tranches.contains(where: { !$0.isScanout && $0.formats.contains(linear) })
        else { return nil }
        return Layout(
            width: width, height: height, drmFormat: format, modifiers: [linearModifier],
            copiedFrom: renderable)
    }

    /// Replace the pool. Buffers the compositor still holds retire until it
    /// releases them; the rest are freed now.
    private func replacePool(with layout: Layout) {
        func accepts(_ buffer: PoolBuffer) -> Bool {
            layout.accepts(
                image: buffer.image, shared: buffer.shared.modifier,
                copied: buffer.handover != nil)
        }
        for buffer in pool where !accepts(buffer) && !buffer.isReleased {
            retiring.append(buffer)
        }
        for buffer in pool where !accepts(buffer) { history.forget(buffer) }
        pool.removeAll { !accepts($0) }
        self.layout = layout
    }

    private func allocate(_ layout: Layout) -> PoolBuffer? {
        // Let GBM choose within the intersection first. If that allocation
        // or its Vulkan import fails, try individual layouts in feedback order.
        func makeImage(_ modifiers: [UInt64]) -> GbmRenderTarget? {
            GbmRenderTarget(
                device: gpu.device, gbm: gbm, width: UInt32(layout.width),
                height: UInt32(layout.height), drmFormat: layout.drmFormat, modifiers: modifiers)
        }
        let rendered = layout.copiedFrom ?? layout.modifiers
        var candidate = makeImage(rendered)
        if candidate == nil && rendered.count > 1 {
            for modifier in rendered {
                candidate = makeImage([modifier])
                if candidate != nil { break }
            }
        }
        guard let image = candidate else {
            log.error(
                "output \(outputID): allocating a \(layout.width)x\(layout.height) buffer failed")
            failed = true
            return nil
        }
        var handover: Handover?
        if layout.copiedFrom != nil {
            // NVIDIA's GBM allocates no linear buffer to render in: the
            // device exports the memory it copies each frame into.
            guard
                let destination = ExportedDmaBufImage.allocate(
                    device: gpu.device, width: image.width, height: image.height,
                    drmFormat: layout.drmFormat, modifiers: layout.modifiers),
                let copy = DmaBufImageCopy(device: gpu.device),
                let rendered = RenderCompletionSemaphore(device: gpu.device)
            else {
                log.error(
                    "output \(outputID): the linear buffer frames are copied into could not be made"
                )
                failed = true
                return nil
            }
            handover = Handover(
                destination: destination.exported, image: destination.image, copy: copy,
                rendered: rendered)
        }
        // The memory the compositor reads.
        let memory = handover?.destination
        let sharedDescriptor = memory?.fileDescriptor ?? image.fileDescriptor
        let sharedModifier = memory?.modifier ?? image.modifier
        do {
            return try endpoint.createBuffer { () throws(WaylandProxyError) -> PoolBuffer in
                let params = try dmaBuf.createParams()
                defer { try? params.destroy() }
                for (index, plane) in (memory?.planes ?? image.planes).enumerated() {
                    let descriptor = fcntl(sharedDescriptor, F_DUPFD_CLOEXEC, 0)
                    guard descriptor >= 0 else { throw WaylandProxyError.destroyed }
                    try params.add(
                        fd: WaylandClientOwnedFileDescriptor(descriptor), plane_idx: UInt32(index),
                        offset: UInt32(plane.offset), stride: UInt32(plane.rowPitch),
                        modifier_hi: UInt32(sharedModifier >> 32),
                        modifier_lo: UInt32(truncatingIfNeeded: sharedModifier))
                }
                let buffer = try params.createImmed(
                    width: Int32(image.width), height: Int32(image.height),
                    format: image.drmFormat, flags: [])
                log.info(
                    "output \(outputID) allocates \(image.width)x\(image.height) "
                        + "\(Self.describe(image.drmFormat)) modifier 0x"
                        + String(image.modifier, radix: 16)
                        + (handover == nil ? " via GBM" : " via GBM, copied into linear memory"))
                guard let timeline = DrmSyncobjTimeline(creatingOn: drmDevice),
                    let completion = RenderCompletionSemaphore(device: gpu.device)
                else {
                    throw WaylandProxyError.destroyed
                }
                let proxy: WaylandRenderProxy<WpLinuxDrmSyncobjTimelineV1Client>?
                if let syncobj {
                    guard let exported = timeline.exportDescriptor() else {
                        throw WaylandProxyError.destroyed
                    }
                    proxy = try syncobj.importTimeline(
                        fd: WaylandClientOwnedFileDescriptor(exported.release()))
                } else {
                    proxy = nil
                }
                let slot = PoolBuffer(
                    image: image, handover: handover, buffer: buffer, completion: completion,
                    timeline: timeline, timelineProxy: proxy)
                if proxy == nil {
                    slot.presenter = self
                }
                return slot
            }
        } catch {
            log.error("output \(outputID): creating the wl_buffer failed: \(error)")
            failed = true
            return nil
        }
    }

    /// Wake the run loop when any held buffer's release point signals.
    private func watchForRelease() {
        guard releaseWatches.allSatisfy(\.isCancelled) else { return }
        releaseWatches = []
        let wake = releaseWake
        for held in (pool + retiring).compactMap(\.releasePoint) {
            guard let signal = held.signalDescriptor() else { continue }
            releaseWatches.append(
                Self.watchRelease(descriptor: signal.release()) {
                    wake.signalRenderWork()
                })
        }
    }

    // Both handlers run on a Dispatch worker. Construct them outside the
    // main actor so neither inherits the presenter's executor requirement.
    // The source owns the descriptor until its last handler has returned.
    nonisolated static func watchRelease(
        descriptor: Int32, wake: @escaping @Sendable () -> Void
    ) -> any DispatchSourceRead {
        let source = DispatchSource.makeReadSource(
            fileDescriptor: descriptor, queue: .global(qos: .userInteractive))
        source.setEventHandler {
            source.cancel()
            wake()
        }
        source.setCancelHandler { close(descriptor) }
        source.activate()
        return source
    }

    static func describe(_ drmFormat: UInt32) -> String {
        switch drmFormat {
        case DrmFourcc.argb8888: "8-bit sRGB"
        case DrmFourcc.abgr16161616f: "half-float extended sRGB"
        default: "format 0x" + String(drmFormat, radix: 16)
        }
    }
}
extension OutputColorState {
    /// The display state a preferred description describes, when it is an
    /// SDR space other than sRGB that the final pass encodes; nil otherwise.
    init?(preferred description: BitmeadowDesktopImageDescription) {
        let transfer: OutputTransferFunction
        switch description.transfer {
        case .named(.compoundPower24), .named(.srgb), .named(.extSrgb): transfer = .sRGB
        case .named(.gamma22): transfer = .gamma(2.2)
        case .named(.gamma28): transfer = .gamma(2.8)
        case .named(.bt1886): transfer = .gamma(2.4)
        case .power(let exponent): transfer = .gamma(exponent)
        default: return nil
        }
        let p = description.primaries
        guard p.count == 8 else { return nil }
        let primaries = DisplayPrimaries(
            red: Chromaticity(x: p[0], y: p[1]), green: Chromaticity(x: p[2], y: p[3]),
            blue: Chromaticity(x: p[4], y: p[5]), white: Chromaticity(x: p[6], y: p[7]))
        let l = description.luminances
        self.init(
            source: .surfacePreference, primaries: primaries, transfer: transfer,
            luminance: OutputLuminance(
                minimum: l.minimum, referenceWhite: l.reference, maximum: l.maximum))
        let pipeline = OutputColorPipeline(
            color: self, nightLightKelvin: nil, gammaRamp: nil, targetBits: 8)
        if pipeline.preservesSRGB { return nil }
    }
}
#endif
