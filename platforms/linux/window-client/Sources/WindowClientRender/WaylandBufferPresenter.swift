internal import DmaBufLayout
internal import NucleusGraphics
// One Wayland surface's presentation from buffers the application allocates.
//
// GBM allocates every buffer for rendering and scanout in a format and
// modifier this presenter chooses, from the surface's DMA-BUF feedback, and
// the compositor imports it as a `wl_buffer`. Every commit carries the
// buffer, its damage, the acquire point its rendering signals, the release
// point the compositor signals when it is done with it, the frame clock's
// frame and feedback requests, and the frame's target as a commit time, in
// one `wl_surface.commit`.
//
// LIFETIME: a buffer is reused only once its release point signals. A pool
// replaced by a new size, content range, or feedback keeps each buffer the
// compositor still holds until its release point signals. Releasing the
// presenter waits for its own rendering to finish; the compositor keeps any
// buffer it imported through the DMA-BUF's own reference.

#if os(Linux)
import Dispatch
internal import NucleusPresentation
import Glibc
internal import NucleusRendering
import NucleusDiagnostics
internal import Drm
internal import Gbm
internal import Renderer
internal import RendererVulkan
internal import NucleusWindowClientWayland
internal import WaylandClientDispatch
import WaylandProtocolTypes

/// Presents one Wayland surface from a pool of client-allocated DMA-BUFs with
/// per-buffer timelines. The compositor either signals a timeline point
/// directly or returns a buffer whose reservation supplies the release fence.
@MainActor
@safe final class WaylandBufferPresenter: @MainActor PresentationBackend {

    /// The buffers a surface keeps: one the compositor shows, one queued, one
    /// rendering.
    static let poolCapacity = 3

    /// A buffer and the timeline its commits synchronize on. Each buffer has
    /// its own timeline, its acquire and release points alternating on it: a
    /// timeline is one counter, so a later point signaling implies every
    /// earlier one, and one timeline shared by several buffers would report a
    /// buffer released when the next frame's rendering ends, while the
    /// compositor still reads it.
    @MainActor
    private final class PoolBuffer: WlBufferEvents {
        let image: GbmRenderTarget
        let buffer: WaylandProxy<WlBufferClient>
        // Export consumes the binary payload. Keep the semaphore itself alive
        // until the release point permits another submission to this buffer.
        let completion: RenderCompletionSemaphore
        let timeline: DrmSyncobjTimeline
        let timelineProxy: WaylandProxy<WpLinuxDrmSyncobjTimelineV1Client>?
        /// The point the compositor signals once it no longer reads the
        /// buffer; nil until the buffer is first committed.
        var releasePoint: DrmSyncPoint?
        var use: NucleusSurfaceUse?
        private var lastPoint: UInt64 = 0

        init(
            image: GbmRenderTarget, buffer: WaylandProxy<WlBufferClient>,
            completion: RenderCompletionSemaphore, timeline: DrmSyncobjTimeline,
            timelineProxy: WaylandProxy<WpLinuxDrmSyncobjTimelineV1Client>?
        ) {
            self.completion = completion
            self.image = image
            self.buffer = buffer
            self.timeline = timeline
            self.timelineProxy = timelineProxy
        }

        weak var presenter: WaylandBufferPresenter?

        // A Wayland release ends the compositor's ownership. Include all
        // submitted reads and writes in the fence before granting reuse.
        func release(_ proxy: WaylandBorrowedProxy<WlBufferClient>) {
            guard timelineProxy == nil, let releasePoint, let presenter, let use,
                use.receiveRelease(bufferID: proxy.identity, point: releasePoint.point)
            else { return }
            guard
                let fence = DmaBufSync.exportSyncFile(
                    dmabufFd: image.fileDescriptor, flags: DmaBufSync.write),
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

        isolated deinit {
            use?.finishRelease(.detached)
            try? buffer.destroy()
            try? timelineProxy?.destroy()
        }
    }

    /// The buffer one frame renders into, from acquire to commit.
    @MainActor
    private struct Frame {
        let buffer: PoolBuffer
        let permit: WaylandSurfacePermit
        /// The description the frame renders in; nil for sRGB.
        let description: NucleusDesktopImageDescriptionObject?
        var acquirePoint: DrmSyncPoint?
    }

    /// What a pool's buffers are: their size, format, and modifiers.
    private struct Layout: Equatable {
        var width: Int32
        var height: Int32
        var drmFormat: UInt32
        var modifiers: [UInt64]
        func accepts(_ image: GbmRenderTarget) -> Bool {
            image.width == width && image.height == height && image.drmFormat == drmFormat
                && modifiers.contains(image.modifier)
        }
    }

    let outputID: UInt64
    private let gpu: VulkanRenderGPU
    private let surface: WaylandProxy<WlSurfaceClient>
    private let dmaBuf: WaylandProxy<ZwpLinuxDmabufV1Client>
    private let syncobj: WaylandProxy<WpLinuxDrmSyncobjManagerV1Client>?
    private let syncobjSurface: WaylandProxy<WpLinuxDrmSyncobjSurfaceV1Client>?
    private let gbm: GbmDevice
    private let drmDevice: DrmDeviceLifetime
    private let commitTimer: WaylandProxy<WpCommitTimerV1Client>?
    private let releaseWake: any AsyncRenderWakeSink
    private var surfaceFeedback: NucleusDesktopDmaBufFeedback?
    /// The surface's color management, when the compositor offers it.
    private var surfaceColor: NucleusDesktopSurfaceColor?
    /// The description frames render in from now on, the compositor's
    /// preference when it is a display's SDR space; nil renders sRGB.
    private var targetDescription: NucleusDesktopImageDescriptionObject?
    /// Told the color frames render to from now on: the preferred
    /// description's, or nil for sRGB.
    var onTargetColorChanged: ((OutputColorState?) -> Void)?
    /// The headroom of the display the compositor prefers the surface for:
    /// the largest extended-sRGB component it shows.
    private var displayHeadroom: Float = 1
    /// Told when that headroom changes.
    var onDisplayHeadroomChanged: ((Float) -> Void)?
    /// The surface's feedback, most preferred first: its own once the
    /// compositor sends it, the compositor's default until then.
    private var tranches: [NucleusDesktopDmaBufTranche]
    private var feedbackDirty = true
    private let log = NucleusLogger(subsystem: "window-client-present")

    weak var window: NucleusDesktopWindow?
    private var opaqueBacking = false

    func prepareSurfaceHints(_ frame: PlannedOutputFrame) {
        guard window != nil, outputID == frame.outputID else { return }
        opaqueBacking = frame.isOpaque
    }

    /// The clock that paces the surface's frames.
    var frameClock: NucleusSurfaceFrameClock?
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
    /// One watch per held buffer while no buffer is free; the first release
    /// wakes the run loop and cancels them all.
    private var releaseWatches: [any DispatchSourceRead] = []

    /// A presenter for `surface`, or nil when the compositor or the device
    /// cannot share synchronized buffers.
    init?(
        gpu: VulkanRenderGPU,
        outputID: UInt64,
        surface: WaylandProxy<WlSurfaceClient>,
        connection: NucleusDesktopConnection,
        drmDevice: DrmDeviceLifetime, gbm: GbmDevice,
        timedCommits: Bool,
        releaseWake: any AsyncRenderWakeSink
    ) {
        let log = NucleusLogger(subsystem: "window-client-present")
        let syncobj = connection.drmSyncobj
        guard let dmaBuf = connection.dmaBuf else {
            log.error(
                "the compositor lacks zwp_linux_dmabuf_v1")
            return nil
        }
        do {
            self.syncobjSurface = try syncobj?.getSurface(surface: surface)
            self.commitTimer =
                timedCommits ? try connection.commitTiming?.getTimer(surface: surface) : nil
        } catch {
            log.error("output \(outputID): explicit synchronization setup failed: \(error)")
            return nil
        }
        self.gpu = gpu
        self.outputID = outputID
        self.surface = surface
        self.dmaBuf = dmaBuf
        self.syncobj = syncobj
        self.drmDevice = drmDevice
        self.gbm = gbm
        self.releaseWake = releaseWake
        self.tranches = []
        feedbackChanged(connection.dmaBufTranches)
        if dmaBuf.version >= 4, let proxy = try? dmaBuf.getSurfaceFeedback(surface: surface) {
            let feedback = NucleusDesktopDmaBufFeedback(
                proxy: proxy,
                onTranchesChanged: { [weak self] tranches in
                    self?.feedbackChanged(tranches)
                },
                onMainDeviceChanged: { [weak self] id in
                    guard let self, id.map(self.drmDevice.matches) != true else { return }
                    self.log.error("surface moved away from the selected DRM device")
                    self.failed = true
                    self.releaseWake.signalRenderWork()
                })
            if feedback.start() { surfaceFeedback = feedback }
        }
        surfaceColor = NucleusDesktopSurfaceColor(surface: surface, connection: connection)
        surfaceColor?.onPreferredChanged = { [weak self] in self?.preferredColorChanged() }
    }

    isolated deinit {
        for watch in releaseWatches { watch.cancel() }
        // The exported signal can precede the end of the submission that
        // references the image and semaphore. Drain the producer queue on
        // final surface teardown only, never between frames or on resize.
        if !pool.isEmpty || !retiring.isEmpty { gpu.waitForIdle() }
        try? commitTimer?.destroy()
        try? syncobjSurface?.destroy()
    }

    /// Size the surface's buffers in device pixels. The pool reallocates
    /// before the next frame.
    func configure(width: Int32, height: Int32) {
        pixelWidth = max(1, width)
        pixelHeight = max(1, height)
    }

    // MARK: PresentationBackend

    func presentableOutputIDs() -> [UInt64] {
        failed ? [] : [outputID]
    }

    func isReadyToPresent(_ outputID: UInt64) -> Bool {
        guard outputID == self.outputID, !failed, frame == nil,
            frameClock?.isDue ?? true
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
            let permit = surface.presentationPermit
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
        return buffer.image.frameTarget(signaling: buffer.completion)
    }

    /// The frame's rendering is submitted: its completion fence becomes the
    /// buffer's acquire point.
    func didSubmitTarget(_ recorded: RecordedFrame) -> Bool {
        guard recorded.outputID == outputID, var frame else { return false }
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
                dmabufFd: frame.buffer.image.fileDescriptor, flags: DmaBufSync.write, syncFd: fence)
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
    func present(_ recorded: RecordedFrame) -> PresentationAnswer {
        guard recorded.outputID == outputID, let frame, let acquire = frame.acquirePoint else {
            return .refused
        }
        self.frame = nil
        let target = frameTarget
        frameTarget = nil
        let release = frame.buffer.nextPoint()
        let image = frame.buffer.image
        let use = NucleusSurfaceUse(
            bufferID: frame.buffer.buffer.identity, releasePoint: release.point)
        do {
            guard let frameClock else { throw WaylandProxyError.staleSurface }
            try window?.setOpaqueBacking(opaqueBacking)
            try frameClock.commitFrame(
                frame.permit, use: use, aimingAt: target,
                completion: {
                    [weak self, weak buffer = frame.buffer] outcome in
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
                if let target = target?.presentationNanoseconds, let commitTimer {
                    let seconds = target / 1_000_000_000
                    try commitTimer.setTimestamp(
                        tv_sec_hi: UInt32(seconds >> 32),
                        tv_sec_lo: UInt32(truncatingIfNeeded: seconds),
                        tv_nsec: UInt32(target % 1_000_000_000))
                }
                if let surfaceColor, let description = frame.description ?? surfaceColor.sRGB {
                    try surfaceColor.declare(description)
                }
                try surface.attach(buffer: frame.buffer.buffer, x: 0, y: 0)
                try surface.damageBuffer(
                    x: 0, y: 0, width: Int32(image.width), height: Int32(image.height))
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

    private func feedbackChanged(_ tranches: [NucleusDesktopDmaBufTranche]) {
        feedbackDirty = true
        self.tranches = tranches.filter { $0.targetDevice.map(drmDevice.matches) == true }
    }

    /// Render to the compositor's preferred description when it is an SDR
    /// space the final pass encodes, so the surface shows without
    /// conversion; otherwise to sRGB, which the compositor converts.
    private func preferredColorChanged() {
        guard let preferred = surfaceColor?.preferred else { return }
        let headroom = Float(preferred.description.headroom)
        if headroom != displayHeadroom {
            displayHeadroom = headroom
            onDisplayHeadroomChanged?(headroom)
        }
        let color = OutputColorState(preferred: preferred.description)
        let next = color == nil ? nil : preferred.object
        guard next !== targetDescription else { return }
        targetDescription = next
        log.info(
            "output \(outputID) renders to "
                + (color.map { $0.summary } ?? "sRGB") + " for the compositor")
        onTargetColorChanged?(color)
        releaseWake.signalRenderWork()
    }

    /// The layout the next frame's buffer has: the format that holds the
    /// content's colors and the modifiers of the surface's most preferred
    /// tranche that offers it and that the device renders to.
    private func currentLayout() -> Layout? {
        // A frame rendered to the compositor's preference is encoded for its
        // display: eight bits hold it.
        let preferred =
            contentRange == .extended && targetDescription == nil
            ? DrmFourcc.abgr16161616f : DrmFourcc.argb8888
        if !feedbackDirty, var current = layout, current.drmFormat == preferred {
            current.width = pixelWidth
            current.height = pixelHeight
            return current
        }
        feedbackDirty = false
        let renderable = Set(
            gpu.renderTargetDmaBufFormats.filter { $0.format == preferred }.map(\.modifier))
        let composable = Set(
            tranches.filter { !$0.isScanout }.flatMap(\.formats)
                .filter { $0.format == preferred && renderable.contains($0.modifier) }
                .map(\.modifier))
        var seen = Set<UInt64>()
        var modifiers: [UInt64] = []
        for tranche in tranches {
            for pair in tranche.formats
            where pair.format == preferred && composable.contains(pair.modifier)
                && seen.insert(pair.modifier).inserted
            {
                modifiers.append(pair.modifier)
            }
        }
        if !modifiers.isEmpty {
            return Layout(
                width: pixelWidth, height: pixelHeight, drmFormat: preferred, modifiers: modifiers)
        }
        if layout != nil || !failed {
            log.error("output \(outputID): no buffer format both sides share")
        }
        failed = true
        return nil
    }

    /// Replace the pool. Buffers the compositor still holds retire until it
    /// releases them; the rest are freed now.
    private func replacePool(with layout: Layout) {
        for buffer in pool where !layout.accepts(buffer.image) && !buffer.isReleased {
            retiring.append(buffer)
        }
        pool.removeAll { !layout.accepts($0.image) }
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
        var candidate = makeImage(layout.modifiers)
        if candidate == nil && layout.modifiers.count > 1 {
            for modifier in layout.modifiers {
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
        do {
            let params = try dmaBuf.createParams()
            defer { try? params.destroy() }
            for (index, plane) in image.planes.enumerated() {
                let descriptor = fcntl(image.fileDescriptor, F_DUPFD_CLOEXEC, 0)
                guard descriptor >= 0 else { throw WaylandProxyError.destroyed }
                try params.add(
                    fd: WaylandClientOwnedFileDescriptor(descriptor), plane_idx: UInt32(index),
                    offset: UInt32(plane.offset), stride: UInt32(plane.rowPitch),
                    modifier_hi: UInt32(image.modifier >> 32),
                    modifier_lo: UInt32(truncatingIfNeeded: image.modifier))
            }
            let buffer = try params.createImmed(
                width: Int32(image.width), height: Int32(image.height),
                format: image.drmFormat, flags: [])
            log.info(
                "output \(outputID) allocates \(image.width)x\(image.height) "
                    + "\(Self.describe(image.drmFormat)) modifier 0x"
                    + String(image.modifier, radix: 16)
                    + " via GBM")
            guard let timeline = DrmSyncobjTimeline(creatingOn: drmDevice),
                let completion = RenderCompletionSemaphore(device: gpu.device)
            else {
                try? buffer.destroy()
                throw WaylandProxyError.destroyed
            }
            let proxy: WaylandProxy<WpLinuxDrmSyncobjTimelineV1Client>?
            if let syncobj {
                guard let exported = timeline.exportDescriptor() else {
                    try? buffer.destroy()
                    throw WaylandProxyError.destroyed
                }
                proxy = try syncobj.importTimeline(
                    fd: WaylandClientOwnedFileDescriptor(exported.release()))
            } else {
                proxy = nil
            }
            let slot = PoolBuffer(
                image: image, buffer: buffer, completion: completion, timeline: timeline,
                timelineProxy: proxy)
            if proxy == nil {
                slot.presenter = self
                try buffer.installListener(slot)
            }
            return slot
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
    fileprivate init?(preferred description: NucleusDesktopImageDescription) {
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
