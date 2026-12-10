#if os(Linux)
package import NucleusAppHostProtocols
import NucleusDiagnostics
package import NucleusRenderModel
package import NucleusRenderer
package import NucleusRendererVulkan
import NucleusWindowClientVulkanWaylandC
package import NucleusWindowClientWayland
import Tracy
import VulkanC
import WaylandClientDispatch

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

@unsafe private func physicalDeviceSupportsWaylandPresentation(
    _ physicalDevice: VulkanPhysicalDeviceHandle,
    queueFamily: UInt32,
    display: OpaquePointer,
    instance: VulkanInstanceHandle
) -> Bool {
    guard
        let raw = unsafe vkGetInstanceProcAddr(
            instance.vkInstance,
            "vkGetPhysicalDeviceWaylandPresentationSupportKHR")
    else { return false }
    let function = unsafe unsafeBitCast(
        raw, to: UnsafeMutableRawPointer.self)
    return unsafe nucleus_vk_wayland_presentation_supported(
        function,
        UnsafeMutableRawPointer(
            physicalDevice.vkPhysicalDevice),
        queueFamily,
        UnsafeMutableRawPointer(display)) != 0
}

@unsafe private func createWaylandVulkanSurface(
    instance: VulkanInstanceHandle,
    display: OpaquePointer,
    surface: OpaquePointer
) -> VulkanSurfaceHandle? {
    guard
        let raw = unsafe vkGetInstanceProcAddr(
            instance.vkInstance, "vkCreateWaylandSurfaceKHR")
    else { return nil }
    let function = unsafe unsafeBitCast(
        raw, to: UnsafeMutableRawPointer.self)
    var created: UnsafeMutableRawPointer?
    let result = unsafe nucleus_vk_create_wayland_surface(
        function,
        UnsafeMutableRawPointer(instance.vkInstance),
        UnsafeMutableRawPointer(display),
        UnsafeMutableRawPointer(surface),
        &created)
    guard result == VK_SUCCESS.rawValue,
        unsafe created != nil
    else { return nil }
    return unsafe VulkanSurfaceHandle(
        OpaquePointer(unsafe created!))
}

// Owns the shared render core and one WSI presenter per desktop surface, and drives the
// per-frame record/present. Mirrors the Android host's AndroidRenderEngine, generalized to N
// surfaces: each desktop surface (bar, dock, lock, …) is its own presentable output with its own
// swapchain, all sharing one RenderCore (one VkDevice — Skia can only draw into swapchain
// images on the device that owns them).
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
    package let core: RenderCore<VulkanRenderGPU>
    /// The surfaces `ExternalImageView`s present DMA-BUF frames into.
    package let externalImages: WindowClientExternalImages
    private var presenters: [UInt64: SwapchainPresenter] = [:]
    /// Each surface's presentation clock, which paces its presenter.
    private var frameClocks: [UInt64: NucleusSurfaceFrameClock] = [:]
    private var presentationContextIDByOutput: [UInt64: UInt32] = [:]
    private var presentationRootLayerIDByOutput: [UInt64: UInt64] = [:]
    private let connection: NucleusDesktopConnection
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
        guard let mainDevice = connection.dmaBufMainDevice,
            mainDevice != 0,
            let bootstrap = VulkanBootstrap.create(
                applicationName: "Nucleus Window Client",
                presentation: .waylandSwapchain,
                enableValidation: enableValidation),
            let core = RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap,
                qualification: .platformProbe {
                    instance, physicalDevice, queueFamily in
                    unsafe connection.withUnsafeNativeDisplay { display in
                        unsafe physicalDeviceMatchesRenderDevice(
                            physicalDevice,
                            matchesRenderDevice: mainDevice,
                            instance: instance)
                            && physicalDeviceSupportsWaylandPresentation(
                                physicalDevice,
                                queueFamily: queueFamily,
                                display: display,
                                instance: instance)
                    }
                },
                store: store,
                resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink
            )
        else { return nil }
        self.core = core
        self.connection = connection
        let externalImages = WindowClientExternalImages(
            core: core, renderDevice: mainDevice)
        self.externalImages = externalImages
        core.onSurfaceReleaseSync = { [weak externalImages] surfaceID in
            externalImages?.surfaceReleased(surfaceID)
        }
    }

    /// Register a surface as a presentable output and build its swapchain
    /// presenter. Call once per surface, after its first configure reports a
    /// size. The returned output owns the presenter: releasing it releases the
    /// swapchain, then its `VkSurfaceKHR`, then the Wayland surface it was
    /// created over, when nothing else holds that.
    package func addSurface(
        waylandSurface: WaylandProxy<WlSurfaceClient>,
        width: Int32,
        height: Int32,
        scale: Double,
        presentationContextID: UInt32
    ) -> NucleusWindowClientRenderOutput? {
        let id = nextOutputID
        nextOutputID &+= 1
        Self.log(
            "window-client-render: add surface output=\(id) extent=\(width)x\(height)")
        let vulkanSurface: VulkanSurface?
        do {
            vulkanSurface =
                try unsafe waylandSurface
                .withUnsafeNativeProxy { nativeSurface in
                    unsafe connection.withUnsafeNativeDisplay { display in
                        core.createSurface(over: waylandSurface) { instance in
                            unsafe createWaylandVulkanSurface(
                                instance: instance,
                                display: display,
                                surface: nativeSurface)
                        }
                    }
                }
        } catch {
            Self.log(
                "window-client-render: output=\(id) "
                    + "Wayland surface access failed: \(error)")
            return nil
        }
        guard let vulkanSurface,
            let presenter = SwapchainPresenter(
                gpu: core.gpu,
                outputID: id,
                surface: vulkanSurface)
        else {
            Self.log("window-client-render: output=\(id) presenter creation failed")
            return nil
        }
        Self.log("window-client-render: output=\(id) configuring swapchain")
        guard
            presenter.configure(
                width: width, height: height, hasAlpha: true)
        else {
            Self.log(
                "window-client-render: output=\(id) swapchain configuration failed")
            return nil
        }
        Self.log(
            "window-client-render: output=\(id) swapchain ready "
                + "extent=\(presenter.lastExtentWidth)x"
                + "\(presenter.lastExtentHeight)")
        // Feedback times frames on the compositor's presentation clock; it
        // predicts only when that is the monotonic clock frames are timed by.
        let clock = NucleusSurfaceFrameClock(
            surface: waylandSurface,
            presentation: connection.presentationClockID == UInt32(CLOCK_MONOTONIC)
                ? connection.presentation : nil,
            now: Self.monotonicNanoseconds)
        presenter.frameClock = clock
        presenters[id] = presenter
        frameClocks[id] = clock
        presentationContextIDByOutput[id] = presentationContextID
        core.attachOutputGeometry(
            outputID: id, logicalX: 0, logicalY: 0,
            logicalWidth: Double(presenter.lastExtentWidth) / scale,
            logicalHeight: Double(presenter.lastExtentHeight) / scale,
            pixelWidth: UInt32(max(0, presenter.lastExtentWidth)),
            pixelHeight: UInt32(max(0, presenter.lastExtentHeight)),
            fractionalScale: scale)
        core.setOutputRoots(
            outputID: id,
            contextID: presentationContextID,
            rootLayerIDs: []
        )
        return NucleusWindowClientRenderOutput(id: id, engine: self)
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
            pixelWidth: UInt32(max(0, presenter.lastExtentWidth)),
            pixelHeight: UInt32(max(0, presenter.lastExtentHeight)),
            fractionalScale: scale)
    }

    /// Replace a surface's swapchain generation after layer-shell configure.
    package func resizeSurface(_ id: UInt64, width: Int32, height: Int32, scale: Double) {
        guard let presenter = presenters[id] else { return }
        _ = presenter.configure(
            width: width, height: height, hasAlpha: true)
        core.attachOutputGeometry(
            outputID: id, logicalX: 0, logicalY: 0,
            logicalWidth: Double(presenter.lastExtentWidth) / scale,
            logicalHeight: Double(presenter.lastExtentHeight) / scale,
            pixelWidth: UInt32(max(0, presenter.lastExtentWidth)),
            pixelHeight: UInt32(max(0, presenter.lastExtentHeight)),
            fractionalScale: scale)
    }

    fileprivate func removeSurface(_ id: UInt64) {
        presenters[id] = nil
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
    /// presented for that target: a swapchain that presents at an absolute
    /// time holds a frame finished early until then. A surface without a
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
            deviceLost = presenters.values.contains {
                switch $0.lastStatus {
                case .acquireFailed, .renderFailed, .presentFailed:
                    true
                default:
                    false
                }
            }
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

extension NucleusSurfaceFrameClock: SwapchainFrameClock {}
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
}
#endif
