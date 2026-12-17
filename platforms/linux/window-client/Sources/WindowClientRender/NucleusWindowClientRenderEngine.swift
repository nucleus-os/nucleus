#if os(Linux)
package import NucleusPresentation
package import NucleusRendering
import NucleusDiagnostics
package import NucleusUI
import TextBackend
package import RenderModel
package import Renderer
package import RendererVulkan
internal import Drm
internal import Gbm
package import NucleusWindowClientWayland
import Tracy
import VulkanC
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

@unsafe private func physicalDeviceMatchesRenderDevice(
    _ physicalDevice: VulkanPhysicalDeviceHandle,
    matchesRenderDevice deviceID: UInt64,
    instance: VulkanInstanceHandle
) -> Bool {
    guard
        let raw = unsafe vkGetInstanceProcAddr(
            instance.vkInstance,
            "vkGetPhysicalDeviceProperties2")
    else { return false }
    let getProperties = unsafe unsafeBitCast(
        raw, to: PFN_vkGetPhysicalDeviceProperties2.self)
    var drm = unsafe VkPhysicalDeviceDrmPropertiesEXT()
    unsafe drm.sType =
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRM_PROPERTIES_EXT
    var properties = unsafe VkPhysicalDeviceProperties2()
    unsafe properties.sType =
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2
    withUnsafeMutablePointer(to: &drm) { drmPointer in
        unsafe properties.pNext = UnsafeMutableRawPointer(drmPointer)
        unsafe getProperties(
            physicalDevice.vkPhysicalDevice, &properties)
    }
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

// Owns the shared render core and one buffer presenter per desktop surface, and drives the
// per-frame record/present. Each desktop surface (bar, dock, lock, window, …) is its own
// presentable output with its own pool of client-allocated DMA-BUFs, all sharing one
// RenderCore on the compositor's main device.
//
// Native WindowScene publication commits into the engine-owned store through
// the runtime's RenderCommitSink. Each frame the engine ticks animations, then calls
// RenderCore.renderReady per presenter, which composites the retained tree into that surface's
// acquired client backing-store image and commits it.

package enum WindowClientImageResidency: Sendable, Equatable {
    case unknown
    case pending
    case resident
    case failed
}

@MainActor
@safe package final class NucleusWindowClientRenderEngine {
    package let textSystem = TextSystem()
    package let core: RenderCore<VulkanRenderGPU>
    /// The surfaces `ExternalImageView`s present DMA-BUF frames into.
    package let externalImages: WindowClientExternalImages
    private var presenters: [UInt64: WaylandBufferPresenter] = [:]
    /// Each surface's `onDisplayHeadroomChange`.
    fileprivate var headroomHandlers: [UInt64: (Float) -> Void] = [:]
    /// Each surface's presentation clock, which paces its presenter.
    private var frameClocks: [UInt64: NucleusSurfaceFrameClock] = [:]
    private var presentationContextIDByOutput: [UInt64: UInt32] = [:]
    private var presentationRootLayerIDByOutput: [UInt64: UInt64] = [:]
    private let connection: NucleusDesktopConnection
    /// The render node of the compositor's main device, which each
    /// surface's syncobj timeline lives on.
    private let gbm: GbmDevice
    private let drmDevice: DrmDeviceLifetime
    private let releaseWake: any AsyncRenderWakeSink
    private var nextOutputID: UInt64 = 1
    private var startupFrameDiagnosticsRemaining = 8
    package private(set) var deviceLost = false

    package init?(
        connection: NucleusDesktopConnection,
        enableValidation: Bool = false,
        store: RetainedTreeStore,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) {
        let log = NucleusLogger(subsystem: "window-client-render")
        guard SkiaTextLayoutBackend.install(in: textSystem) else {
            log.error("conflicting Graphite text borrow provider")
            return nil
        }
        guard connection.dmaBuf != nil else {
            log.error(
                "the compositor lacks zwp_linux_dmabuf_v1, "
                    + "which presenting requires")
            return nil
        }
        guard let mainDevice = connection.dmaBufMainDevice, mainDevice != 0 else {
            log.error("the compositor names no main DMA-BUF device")
            return nil
        }
        guard let drmDevice = DrmDeviceLifetime(renderNodeOf: mainDevice),
            let renderNode = drmDevice.deviceID, let gbm = GbmDevice(drmDevice)
        else {
            log.error("cannot open the render node of the compositor's main device")
            return nil
        }
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: "Nucleus Window Client", pipelineCache: .user(),
                presentation: .dmaBuf,
                enableValidation: enableValidation),
            let core = RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap,
                qualification: .platformProbe { instance, physicalDevice, _ in
                    unsafe physicalDeviceMatchesRenderDevice(
                        physicalDevice,
                        matchesRenderDevice: renderNode,
                        instance: instance)
                },
                store: store,
                resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink
            )
        else { return nil }
        self.core = core
        self.connection = connection
        self.drmDevice = drmDevice
        self.gbm = gbm
        self.releaseWake = asyncRenderWakeSink
        let externalImages = WindowClientExternalImages(
            core: core, renderDevice: renderNode)
        self.externalImages = externalImages
        core.onSurfaceReleaseSync = { [weak externalImages] surfaceID in
            externalImages?.surfaceReleased(surfaceID)
        }
    }

    /// Register a surface as a presentable output and build its buffer
    /// presenter. Call once per surface, after its first configure reports a
    /// size. The returned output owns the presenter: releasing it releases
    /// the surface's buffers as the compositor returns them.
    package func addSurface(
        waylandSurface: WaylandProxy<WlSurfaceClient>,
        window: NucleusDesktopWindow? = nil,
        width: Int32,
        height: Int32,
        scale: Double,
        presentationContextID: UInt32
    ) -> NucleusWindowClientRenderOutput? {
        let id = nextOutputID
        nextOutputID &+= 1
        Self.log(
            "window-client-render: add surface output=\(id) extent=\(width)x\(height)")
        // Feedback times frames on the compositor's presentation clock; a
        // frame aims at a presentation, and asks the compositor to wait for
        // it, only when that is the monotonic clock frames are timed by.
        let monotonicPresentation =
            connection.presentationClockID == UInt32(CLOCK_MONOTONIC)
        guard
            let presenter = WaylandBufferPresenter(
                gpu: core.gpu,
                outputID: id,
                surface: waylandSurface,
                connection: connection,
                drmDevice: drmDevice, gbm: gbm,
                timedCommits: monotonicPresentation,
                releaseWake: releaseWake)
        else {
            Self.log("window-client-render: output=\(id) presenter creation failed")
            return nil
        }
        presenter.window = window?.surface.identity == waylandSurface.identity ? window : nil
        presenter.configure(width: width, height: height)
        presenter.onDisplayHeadroomChanged = { [weak self] headroom in
            self?.core.setOutputHeadroom(outputID: id, headroom: headroom)
            self?.headroomHandlers[id]?(headroom)
        }
        presenter.onTargetColorChanged = { [weak self] color in
            guard let self else { return }
            if let color {
                self.core.setOutputColor(outputID: id, color: color, targetBits: 8)
            } else {
                self.core.clearOutputColor(outputID: id)
            }
        }
        let clock = NucleusSurfaceFrameClock(
            surface: waylandSurface,
            presentation: monotonicPresentation ? connection.presentation : nil,
            now: Self.monotonicNanoseconds)
        presenter.frameClock = clock
        presenters[id] = presenter
        frameClocks[id] = clock
        presentationContextIDByOutput[id] = presentationContextID
        attachGeometry(of: presenter, logicalX: 0, logicalY: 0, scale: scale)
        core.setOutputRoots(
            outputID: id,
            contextID: presentationContextID,
            rootLayerIDs: []
        )
        return NucleusWindowClientRenderOutput(id: id, engine: self)
    }

    private func attachGeometry(
        of presenter: WaylandBufferPresenter, logicalX: Double, logicalY: Double, scale: Double
    ) {
        core.attachOutputGeometry(
            outputID: presenter.outputID, logicalX: logicalX, logicalY: logicalY,
            logicalWidth: Double(presenter.pixelWidth) / scale,
            logicalHeight: Double(presenter.pixelHeight) / scale,
            pixelWidth: UInt32(max(0, presenter.pixelWidth)),
            pixelHeight: UInt32(max(0, presenter.pixelHeight)),
            fractionalScale: scale)
    }

    /// Route one Wayland backing store to the exact window root published for its
    /// Wayland surface. A missing root intentionally blanks the target until
    /// publication catches up with surface configuration.
    package func setSurfaceRoot(
        _ rootLayerID: UInt64?,
        forSurface id: UInt64,
        label: String
    ) {
        guard presenters[id] != nil,
            let contextID = presentationContextIDByOutput[id]
        else { return }
        let normalizedRootLayerID = rootLayerID ?? 0
        guard presentationRootLayerIDByOutput[id] != normalizedRootLayerID
        else { return }
        presentationRootLayerIDByOutput[id] = normalizedRootLayerID
        Self.log(
            "window-client-render: route output=\(id) context=\(contextID) "
                + "root=\(normalizedRootLayerID) label=\(label)")
        core.setOutputRoots(
            outputID: id,
            contextID: contextID,
            rootLayerIDs: rootLayerID.map { [$0] } ?? [])
    }

    /// Place a surface's target rectangle within the desktop client's shared logical
    /// coordinate space. Content identity is selected independently by
    /// `setSurfaceRoot`; geometry controls projection, never surface routing.
    package func placeSurface(
        _ id: UInt64,
        logicalX: Double, logicalY: Double,
        logicalWidth: Double, logicalHeight: Double,
        scale: Double
    ) {
        guard let presenter = presenters[id] else { return }
        core.attachOutputGeometry(
            outputID: id, logicalX: logicalX, logicalY: logicalY,
            logicalWidth: logicalWidth, logicalHeight: logicalHeight,
            pixelWidth: UInt32(max(0, presenter.pixelWidth)),
            pixelHeight: UInt32(max(0, presenter.pixelHeight)),
            fractionalScale: scale)
    }

    /// Size a surface's buffers after a configure; its pool reallocates
    /// before the next frame.
    package func resizeSurface(_ id: UInt64, width: Int32, height: Int32, scale: Double) {
        guard let presenter = presenters[id] else { return }
        presenter.configure(width: width, height: height)
        attachGeometry(of: presenter, logicalX: 0, logicalY: 0, scale: scale)
    }

    fileprivate func removeSurface(_ id: UInt64) {
        presenters[id] = nil
        headroomHandlers[id] = nil
        frameClocks[id]?.disarm()
        frameClocks[id] = nil
        presentationContextIDByOutput[id] = nil
        presentationRootLayerIDByOutput[id] = nil
        core.detachOutputGeometry(outputID: id)
    }

    /// Whether surface `id` may present a new frame now.
    package func isDue(_ id: UInt64) -> Bool {
        frameClocks[id]?.isDue ?? false
    }

    /// The frame about to render on surface `id` shows input that occurred
    /// at `timestamps`; the surface's presentation feedback closes their
    /// latency.
    package func noteFrameInput(_ timestamps: [UInt64], forSurface id: UInt64) {
        guard !timestamps.isEmpty else { return }
        frameClocks[id]?.noteFrameInput(timestamps)
    }

    /// Input-to-presentation latency on surface `id`.
    package func inputLatency(of id: UInt64) -> InputLatencyLog? {
        frameClocks[id]?.inputLatency
    }

    /// The target of surface `id`'s latest tick, while it is due.
    package func target(of id: UInt64) -> FrameTarget? {
        frameClocks[id]?.target
    }

    /// The earliest target among due surfaces: the presentation a scene's
    /// per-frame work samples before its surfaces render.
    package var earliestDueTarget: FrameTarget? {
        earliestDue?.target
    }

    /// The due surface whose target is earliest: the one a scene spanning
    /// several surfaces runs its frame for.
    package var earliestDueSurfaceID: UInt64? {
        earliestDue?.id
    }

    private var earliestDue: (id: UInt64, target: FrameTarget)? {
        frameClocks.compactMap { id, clock in clock.target.map { (id, $0) } }
            .min { $0.1.presentationNanoseconds < $1.1.presentationNanoseconds }
    }

    /// Render every due surface with damage, each with the retained tree's
    /// animations evaluated at that surface's own target, earliest first, and
    /// committed for that target: the compositor holds a frame finished early
    /// until then. A surface without a
    /// clock yet presents as soon as it can. Each group in
    /// `ticking` is work that continues past this
    /// frame, such as a running animation: when none of its surfaces
    /// presented, its first due surface asks its clock for the next tick, so
    /// the work advances at the rate the compositor shows it. Returns the
    /// surfaces that presented.
    @discardableResult
    package func renderDueSurfaces(ticking: [Set<UInt64>] = []) -> Set<UInt64> {
        Trace.zone("shell.renderer.frame", color: Trace.Color.green) {
            if startupFrameDiagnosticsRemaining > 0 {
                Self.log(
                    "window-client-render: frame begin presenters=\(presenters.count) "
                        + "revision=\(core.store.revision) "
                        + "damage=\(core.store.hasPendingDamage)")
            }
            let now = Self.monotonicNanoseconds()
            let targets = presenters.keys.map { outputID in
                (outputID, frameClocks[outputID].map(\.target) ?? .immediate(now))
            }
            var postedOutputIDs = Set<UInt64>()
            for (outputID, target) in targets.sorted(by: {
                ($0.1?.presentationNanoseconds ?? .max) < ($1.1?.presentationNanoseconds ?? .max)
            }) {
                // A surface that is not due renders nothing this frame.
                guard let target, let presenter = presenters[outputID] else { continue }
                core.store.evaluateAnimations(atPresentationNs: target.presentationNanoseconds)
                // A surface with a clock aims at a presentation, and its frame
                // waits for it; one without presents as soon as it is ready.
                presenter.targetPresentationNanoseconds =
                    frameClocks[outputID] != nil ? target.presentationNanoseconds : nil
                if core.renderReady(backend: presenter) {
                    postedOutputIDs.insert(outputID)
                }
                presenter.targetPresentationNanoseconds = nil
            }
            for group in ticking where group.isDisjoint(with: postedOutputIDs) {
                let clock = group.sorted().lazy.compactMap { self.frameClocks[$0] }
                    .first { $0.isDue }
                clock?.requestTick()
            }
            // A replaced external frame is released once the composition that
            // last sampled it completes, which an idle frame never polls.
            if externalImages.awaitingRelease {
                core.releaseRetiredGpuResources()
            }
            deviceLost = presenters.values.contains(where: \.failed)
            if startupFrameDiagnosticsRemaining > 0 {
                startupFrameDiagnosticsRemaining -= 1
                Self.log(
                    "window-client-render: frame end posted_outputs="
                        + "\(postedOutputIDs.sorted())")
            }
            return postedOutputIDs
        }
    }

    /// Every surface the engine presents.
    package var surfaceIDs: Set<UInt64> { Set(presenters.keys) }

    package func imageResidency(
        for handle: UInt64
    ) -> WindowClientImageResidency {
        switch core.imageResidency(for: handle) {
        case .unknown: .unknown
        case .pending: .pending
        case .resident: .resident
        case .failed: .failed
        }
    }

    private static func log(_ message: String) {
        NucleusLogger(subsystem: "window-client-render").info(message)
    }

    /// Releasing the engine stops its frame clocks and hands every external
    /// image back to its producer. Its presenters, the core, and the device
    /// release by ownership: each GPU object retains the device.
    isolated deinit {
        for clock in frameClocks.values { clock.disarm() }
        externalImages.invalidate()
    }

    static func monotonicNanoseconds() -> UInt64 {
        var now = timespec(tv_sec: 0, tv_nsec: 0)
        guard unsafe clock_gettime(CLOCK_MONOTONIC, &now) == 0 else { return 0 }
        return UInt64(now.tv_sec) * 1_000_000_000 + UInt64(now.tv_nsec)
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
