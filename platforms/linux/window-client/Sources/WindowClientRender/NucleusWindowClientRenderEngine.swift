#if os(Linux)
internal import FrameExecution
package import NucleusPresentation
package import NucleusRendering
internal import NucleusSynchronization
import NucleusDiagnostics
package import NucleusUI
import TextBackend
package import RenderModel
package import Renderer
internal import RendererVulkan
internal import Drm
internal import Gbm
package import NucleusWindowClientWayland
import VulkanC
package import Vulkan
internal import NucleusGraphics
package import WaylandClientDispatch

#if canImport(Glibc)
import Glibc
#endif

func linuxDeviceNumbers(_ deviceID: UInt64) -> (
    major: Int64, minor: Int64
) {
    (
        Int64(
            ((deviceID >> 8) & 0xfff)
                | ((deviceID >> 32) & ~0xfff)),
        Int64(
            (deviceID & 0xff)
                | ((deviceID >> 12) & ~0xff))
    )
}

@unsafe func physicalDeviceMatchesRenderDevice(
    _ physicalDevice: VkPhysicalDevice,
    matchesRenderDevice deviceID: UInt64,
    getProperties: PFN_vkGetPhysicalDeviceProperties2
) -> Bool {
    let drm = unsafe vulkanDRMProperties(physicalDevice, query: getProperties)
    let target = linuxDeviceNumbers(deviceID)
    let hasRender = unsafe drm.hasRender != 0
    let renderMajor = unsafe drm.renderMajor
    let renderMinor = unsafe drm.renderMinor
    let matches =
        hasRender
        && renderMajor == target.major
        && renderMinor == target.minor
    NucleusLogger(subsystem: "window-client-render").info(
        "Vulkan candidate render="
            + "\(hasRender ? "\(renderMajor):\(renderMinor)" : "none") "
            + "target=\(target.major):\(target.minor) match=\(matches)")
    return matches
}

@MainActor
private final class ClientSurface {
    let routes: SurfaceRoutes
    let proxy: WaylandProxy<WlSurfaceClient>
    let attachment = WaylandSurfaceAttachment()
    weak var window: NucleusDesktopWindow?
    let desktopBackground: Bool
    var feedback: NucleusDesktopDmaBufFeedback?
    let color: NucleusDesktopSurfaceColor?
    var config: SurfaceConfiguration
    /// The display's own SDR space, when it is not sRGB and the final pass
    /// encodes it.
    var displayColor: OutputColorState?
    var geometry: UInt64 = 1
    var target: FrameTarget?
    var busy = false
    var requested = false
    var input: [UInt64] = []
    var latency = InputLatencyLog()

    init?(
        surface: WaylandProxy<WlSurfaceClient>, connection: NucleusDesktopConnection,
        window: NucleusDesktopWindow?, desktopBackground: Bool,
        width: Int32, height: Int32, scale: Double
    ) {
        guard let dmaBuf = connection.dmaBuf else { return nil }
        proxy = surface
        self.window = window
        self.desktopBackground = desktopBackground
        let timed = connection.presentationClockID == UInt32(CLOCK_MONOTONIC)
        color = NucleusDesktopSurfaceColor(surface: surface, connection: connection)
        do {
            let sync = try connection.drmSyncobj?.getSurface(surface: surface)
            routes = SurfaceRoutes(
                surface: .init(surface), dmaBuf: .init(dmaBuf),
                syncobj: connection.drmSyncobj.map(WaylandRenderReference.init),
                syncSurface: sync.map(WaylandRenderReference.init),
                presentation: timed
                    ? connection.presentation.map(WaylandRenderReference.init) : nil,
                compositor: window == nil && !desktopBackground
                    ? nil : connection.compositor.map(WaylandRenderReference.init),
                color: color.map { .init($0.surface) })
        } catch { return nil }
        config = SurfaceConfiguration(
            width: max(1, width), height: max(1, height),
            logicalWidth: Double(width) / scale, logicalHeight: Double(height) / scale,
            scale: scale, tranches: connection.dmaBufTranches)
    }

    /// The space the next frame is rendered to; nil is sRGB. A buffer the
    /// display may show directly has to be in the display's own space. The
    /// compositor converts any other, once, as it composes.
    var renderedColor: OutputColorState? {
        config.tranches.contains(where: \.isScanout) ? displayColor : nil
    }

    var due: FrameTarget? {
        guard !busy, proxy.presentationPermit != nil else { return nil }
        let now = renderNow()
        return target?.reachable(at: now) ?? .immediate(now)
    }
}

/// What the renderer has to tell the UI. A UI that is occupied for many ticks
/// finds the latest of each kind for each surface. Buffer retirement
/// notifications are never coalesced and have their own admission credits.
struct RenderReplies {
    private(set) var clocks: [UInt64: RenderReply] = [:]
    private(set) var posted: [UInt64: RenderReply] = [:]
    private(set) var settled: RenderReply?
    private(set) var retired: [UInt64] = []
    private(set) var lost = false
    private(set) var scheduled = false
    /// Whether the UI wants to know when a surface is ready for a frame.
    var awaited = true

    /// Returns whether to schedule a delivery, of which one is ever underway.
    mutating func add(_ reply: RenderReply) -> Bool {
        switch reply {
        case .due(let id, _, _), .idle(let id): clocks[id] = reply
        case .posted(let id, _): posted[id] = reply
        case .settled: settled = reply
        case .released(let id): retired.append(id)
        case .lost: lost = true
        }
        // The renderer may be moving content by itself, which is no reason
        // to run a UI that has nothing to add.
        if case .due = reply, !awaited { return false }
        defer { scheduled = true }
        return !scheduled
    }

    mutating func take() -> RenderReplies {
        let taken = self
        self = RenderReplies()
        awaited = taken.awaited
        return taken
    }
}

private final class RenderReceiver: Sendable {
    @MainActor weak var engine: NucleusWindowClientRenderEngine?
    private let pending = Lock(RenderReplies())

    func post(_ reply: RenderReply) {
        if pending.withLock({ $0.add(reply) }) { Task { @MainActor in deliver() } }
    }

    /// Returns whether replies the UI did not await are here now that it does.
    func setAwaited(_ awaited: Bool) -> Bool {
        pending.withLock { batch in
            batch.awaited = awaited
            return awaited && !batch.scheduled && !batch.clocks.isEmpty
        }
    }

    @MainActor func deliver() {
        let batch = pending.withLock { $0.take() }
        guard let engine else { return }
        if batch.lost { engine.receive(.lost) }
        for id in batch.retired { engine.receive(.released(id)) }
        if let settled = batch.settled { engine.receive(settled) }
        for result in batch.posted.values { engine.receive(result) }
        for clock in batch.clocks.values { engine.receive(clock) }
    }
}

/// Process hosts await this after closing admission. The UI executor
/// remains available for callbacks and release handlers during shutdown.
@MainActor
package final class WindowRenderShutdown {
    private var completed = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    package func wait() async {
        if completed { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    fileprivate func finish() {
        completed = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

/// The UI owns window policy and publishes immutable scenes. No device,
/// image or presenter enters a UI callback.
@MainActor
@safe package final class NucleusWindowClientRenderEngine {
    package let termination = WindowRenderShutdown()
    package let textSystem = TextSystem()
    package let externalImages = WindowClientExternalImages()
    package let validation: VulkanValidationReport?
    private let store: RetainedTreeStore
    private let connection: NucleusDesktopConnection
    private let mailbox: RenderMailbox
    private let receiver: RenderReceiver
    private var outputs: [UInt64: ClientSurface] = [:]
    private var contexts: [UInt64: [RenderModel.ContextID]] = [:]
    private var roots: [UInt64: [UInt64]] = [:]
    private var nextOutputID: UInt64 = 1
    fileprivate var headroomHandlers: [UInt64: (Float) -> Void] = [:]
    private var residency: [UInt64: RenderImageResidency] = [:]
    package var onPosted: ((Set<UInt64>) -> Void)?
    /// Whether the host has work for the next frame, and must be woken as a
    /// surface becomes ready for one. A host says so each time it goes to wait.
    package var awaitsFrame = true {
        didSet { if receiver.setAwaited(awaitsFrame) { receiver.deliver() } }
    }
    private var stopped = false
    package private(set) var deviceLost = false

    package init?(
        connection: NucleusDesktopConnection, enableValidation: Bool = false,
        store: RetainedTreeStore, resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink, composer: WindowComposer? = nil
    ) async {
        guard SkiaTextLayoutBackend.install(in: textSystem), connection.dmaBuf != nil,
            let device = connection.dmaBufMainDevice, device != 0
        else { return nil }
        let receiver = RenderReceiver()
        let mailbox = RenderMailbox(wake: asyncRenderWakeSink) { reply in
            receiver.post(reply)
        }
        let images = externalImages
        let termination = termination
        guard
            let startup = await mailbox.start(
                device: device, validation: enableValidation,
                resources: resourceHost, composer: composer,
                finished: {
                    Task { @MainActor in
                        images.invalidate(); termination.finish()
                    }
                })
        else { return nil }
        self.mailbox = mailbox
        self.receiver = receiver
        self.connection = connection
        self.store = store
        validation = startup.validation
        receiver.engine = self
        images.activate(mailbox, startup.target)
        store.publicationWake = { asyncRenderWakeSink.signalRenderWork() }
    }

    isolated deinit { stop() }

    package func stop() {
        guard !stopped else { return }
        stopped = true
        onPosted = nil
        for output in outputs.values { output.attachment.detach() }
        mailbox.stop()
    }

    fileprivate func receive(_ reply: RenderReply) {
        guard !stopped else { return }
        switch reply {
        case .due(let id, let target, let latency):
            guard let output = outputs[id] else { return }
            output.busy = false
            output.target = target
            output.latency = latency
            if awaitsFrame { mailbox.uiWake.signalRenderWork() }
        case .idle(let id):
            guard let output = outputs[id] else { return }
            output.busy = false
            if output.requested { mailbox.uiWake.signalRenderWork() }
        case .posted(let id, let statuses):
            guard outputs[id] != nil else { return }
            for (key, status) in statuses where residency[key] != nil { residency[key] = status }
            onPosted?([id])
        case .lost:
            deviceLost = true
            mailbox.uiWake.signalRenderWork()
        case .settled(let revision):
            if revision == store.revision { store.markPresented() }
        case .released(let id):
            externalImages.surfaceReleased(id)
        }
    }

    package func addSurface(
        waylandSurface: WaylandProxy<WlSurfaceClient>,
        window: NucleusDesktopWindow? = nil, desktopBackground: Bool = false,
        width: Int32, height: Int32, scale: Double,
        presentationContextID: UInt32
    ) -> NucleusWindowClientRenderOutput? {
        guard !stopped, outputs.count < 128,
            let output = ClientSurface(
                surface: waylandSurface, connection: connection,
                window: window?.surface.identity == waylandSurface.identity ? window : nil,
                desktopBackground: desktopBackground,
                width: width, height: height, scale: scale)
        else { return nil }
        let id = nextOutputID
        nextOutputID += 1
        outputs[id] = output
        contexts[id] = presentationContextID == 0 ? [] : [.init(raw: presentationContextID)]
        roots[id] = []
        if let dmaBuf = connection.dmaBuf, dmaBuf.version >= 4,
            let proxy = try? dmaBuf.getSurfaceFeedback(surface: waylandSurface)
        {
            let feedback = NucleusDesktopDmaBufFeedback(
                proxy: proxy,
                onTranchesChanged: { [weak output] in output?.config.tranches = $0 },
                onMainDeviceChanged: { [weak self] device in
                    guard let self, device != self.connection.dmaBufMainDevice else { return }
                    self.receive(.lost)
                })
            if feedback.start() { output.feedback = feedback }
        }
        output.color?.onPreferredChanged = { [weak self, weak output] in
            guard let self, let output, let preferred = output.color?.preferred else { return }
            let headroom = Float(preferred.description.headroom)
            output.displayColor = OutputColorState(preferred: preferred.description)
            if output.config.headroom != headroom {
                output.config.headroom = headroom
                self.headroomHandlers[id]?(headroom)
            }
            self.mailbox.uiWake.signalRenderWork()
        }
        return NucleusWindowClientRenderOutput(id: id, engine: self)
    }

    package func setSurfaceRoot(_ rootLayerID: UInt64?, forSurface id: UInt64, label: String) {
        guard outputs[id] != nil else { return }
        roots[id] = rootLayerID.map { $0 == 0 ? [] : [$0] } ?? []
    }

    package func placeSurface(
        _ id: UInt64, logicalX: Double, logicalY: Double,
        logicalWidth: Double, logicalHeight: Double, scale: Double
    ) {
        guard let output = outputs[id] else { return }
        output.config.x = logicalX
        output.config.y = logicalY
        output.config.logicalWidth = logicalWidth
        output.config.logicalHeight = logicalHeight
        output.config.scale = scale
        output.geometry += 1
    }

    package func resizeSurface(_ id: UInt64, width: Int32, height: Int32, scale: Double) {
        guard let output = outputs[id] else { return }
        output.config.width = max(1, width)
        output.config.height = max(1, height)
        placeSurface(
            id, logicalX: 0, logicalY: 0, logicalWidth: Double(width) / scale,
            logicalHeight: Double(height) / scale, scale: scale)
    }

    fileprivate func removeSurface(_ id: UInt64) {
        outputs.removeValue(forKey: id)?.attachment.detach()
        roots[id] = nil
        contexts[id] = nil
        headroomHandlers[id] = nil
        mailbox.send(.remove(id))
    }

    package func noteFrameInput(_ timestamps: [UInt64], forSurface id: UInt64) {
        guard let output = outputs[id] else { return }
        output.input = Array(
            (output.input + timestamps.suffix(InputLatencyLog.capacity)).suffix(
                InputLatencyLog.capacity))
    }

    package func inputLatency(of id: UInt64) -> InputLatencyLog? { outputs[id]?.latency }

    package func frameTargets() -> [UInt64: FrameTarget] {
        receiver.deliver()
        for output in outputs.values where output.busy { output.requested = true }
        return outputs.compactMapValues(\.due)
    }

    package func renderDueSurfaces(targets: [UInt64: FrameTarget], ticking: [Set<UInt64>] = []) {
        guard !stopped else { return }
        let due = targets.merging(outputs.compactMapValues(\.due)) { original, _ in original }
        guard let first = due.values.map(\.presentationNanoseconds).min() else { return }
        store.evaluateAnimations(atPresentationNs: first)
        guard let publication = store.publishScene(rootContexts: contexts, rootLayers: roots) else {
            if store.snapshotUsage.pending == 0 { mailbox.send(.baseline) }
            return
        }
        var frames: [SurfaceFrame] = []
        for (id, target) in due.sorted(by: {
            ($0.value.presentationNanoseconds, $0.key) < ($1.value.presentationNanoseconds, $1.key)
        }) {
            guard let output = outputs[id], !output.busy, let state = output.proxy.renderState
            else { continue }
            // A shell background has a layer surface instead of an application
            // window. The presenter still requires an opaque frame on each commit.
            output.config.opaque =
                output.desktopBackground
                ? output.config.logicalDestination : output.window?.opaqueDestination
            let color = output.renderedColor
            if output.config.color != color {
                output.config.color = color
                NucleusLogger(subsystem: "window-client-present").info(
                    "output \(id) renders to \(color?.summary ?? "sRGB")")
            }
            let description =
                output.config.color == nil ? output.color?.sRGB : output.color?.preferred?.object
            output.config.description = description.flatMap {
                $0.identity == nil ? nil : .init($0.proxy)
            }
            output.requested = false
            output.busy = true
            output.target = nil
            frames.append(
                SurfaceFrame(
                    id: id, routes: output.routes,
                    state: state.attached(output.attachment), config: output.config,
                    geometry: output.geometry,
                    target: target, input: output.input,
                    ticking: ticking.contains { $0.contains(id) }, watched: Set(residency.keys)))
            output.input.removeAll()
        }
        mailbox.send(.frame(frames, publication))
    }

    package var surfaceIDs: Set<UInt64> { Set(outputs.keys) }

    /// The machine is short of memory: have the renderer let go of what it can
    /// draw again.
    package func relieveMemory() { mailbox.send(.relieve) }

    package func observeRendering(_ observer: @escaping @Sendable (WindowRenderMilestone) -> Void) {
        mailbox.send(.observe(observer))
    }

    package func watchImages(_ handles: Set<UInt64>) {
        residency = Dictionary(
            uniqueKeysWithValues: handles.map { ($0, residency[$0] ?? .unknown) })
    }

    package func imageResidency(for handle: UInt64) -> RenderImageResidency {
        return residency[handle] ?? .unknown
    }
}

/// One surface's presenter in the render engine, which it retains. Its
/// release removes the presenter.
@MainActor
package final class NucleusWindowClientRenderOutput {
    /// The engine's output id, which geometry and routing calls name.
    nonisolated package let id: UInt64
    private let engine: NucleusWindowClientRenderEngine

    fileprivate init(id: UInt64, engine: NucleusWindowClientRenderEngine) {
        self.id = id
        self.engine = engine
    }

    isolated deinit {
        engine.removeSurface(id)
    }

    /// Told the headroom of the display the compositor prefers the surface
    /// for whenever it changes: the largest extended-sRGB component that
    /// display shows, one for SDR.
    package var onDisplayHeadroomChange: ((Float) -> Void)? {
        get { engine.headroomHandlers[id] }
        set { engine.headroomHandlers[id] = newValue }
    }
}
#endif
