internal import NucleusAndroidC
package import NucleusRendering
package import NucleusRenderModel
internal import NucleusRenderer
internal import NucleusRendererVulkan
internal import NucleusTextRenderingBridge
internal import VulkanC

// The Android render engine: the `@MainActor` owner of the shared render stack on
// Android. It holds the platform-agnostic `RenderCore` (Vulkan instance/device +
// Graphite context + the retained NucleusUI tree) and the `AndroidVulkanPresenter`
// (the `PresentationBackend` over an ANativeWindow swapchain on the core's device),
// and drives one frame: tick animations, then `RenderCore.renderReady(backend:)`
// records the retained tree into the acquired swapchain image (Skia Vulkan
// Graphite) and presents it. When the tree has no pending damage (e.g. before any
// content mounts) the render core forces one initial Graphite frame so the surface
// is defined without a second Vulkan submission pipeline.
//
// `AndroidRenderer` (a value type on the JNI thread) holds this by reference and
// calls it through `MainActor.assumeIsolated` — the render path is main-actor
// isolated like the compositor's (the retained store + layers commit sink are).
// The thread the JNI frame callback runs on is treated as the main actor; that
// binding is part of the deferred on-device validation.

package enum RenderStatus: Int32 {
    case none = 0
    case posted = 1
    case no_surface = 2
    case invalid_surface = 3
    case recreated = 4
    case acquire_failed = 5
    case render_failed = 6
    case present_failed = 7
}

@MainActor
package final class AndroidRenderEngine {
    private let core: RenderCore<VulkanRenderGPU>
    private let presenter: AndroidVulkanPresenter
    /// Surface generation the swapchain was last configured for; .max = unconfigured.
    private var configuredGeneration: UInt64 = .max

    package var lastExtentWidth: Int32 { presenter.lastExtentWidth }
    package var lastExtentHeight: Int32 { presenter.lastExtentHeight }
    var lastStatus: RenderStatus { presenter.lastStatus }

    /// Bring up the render core (Vulkan instance/device + Graphite context) and the
    /// swapchain presenter over its device. Returns nil if the GPU stack is
    /// unavailable.
    package init?(
        window: UnsafeMutableRawPointer,
        cacheDirectory: String?,
        store: RetainedTreeStore,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) {
        guard
            nucleus.text.installTextRenderingBridge()
                != nucleus.text.TextRenderingBridgeInstallStatus
                .conflictingProvider
        else {
            return nil
        }
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: "Nucleus Android",
                pipelineCache: cacheDirectory.map {
                    VulkanPipelineCache(directory: $0 + "/nucleus/pipelines")
                }, presentation: .androidSwapchain),
            let surface = bootstrap.createSurface(
                over: unsafe AndroidNativeWindowReference(acquiring: window),
                { context in
                    let instance = unsafe context.vkInstance
                    guard
                        let raw = unsafe vkGetInstanceProcAddr(
                            instance,
                            "vkCreateAndroidSurfaceKHR")
                    else {
                        return nil
                    }
                    let function = unsafe unsafeBitCast(
                        raw,
                        to: UnsafeMutableRawPointer.self)
                    var surface: UnsafeMutableRawPointer?
                    let result = unsafe nucleus_vk_create_android_surface(
                        function,
                        UnsafeMutableRawPointer(instance),
                        window,
                        &surface)
                    guard result == VK_SUCCESS.rawValue,
                        let surface = unsafe surface
                    else {
                        return nil
                    }
                    return unsafe VulkanSurfaceHandle(OpaquePointer(surface))
                }),
            let core = RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap,
                qualification: .surface(surface),
                store: store,
                resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink)
        else { return nil }
        guard let presenter = AndroidVulkanPresenter(gpu: core.gpu, surface: surface) else {
            return nil
        }
        self.core = core
        self.presenter = presenter
    }

    /// Render one frame to the ANativeWindow. (Re)configures the swapchain when the
    /// surface generation changes, advances animations to `frameTimeNanos`, the
    /// presentation the frame aims at, then records + presents the NucleusUI scene
    /// for that presentation (or clears when there is no damage).
    package func frame(
        width: Int32, height: Int32,
        generation: UInt64, frameTimeNanos: Int64
    ) -> RenderStatus {
        if configuredGeneration != generation {
            guard presenter.configure(width: width, height: height) else {
                return presenter.lastStatus
            }
            // Register the output geometry at the swapchain's actual drawable extent
            // (logical == pixels, scale 1 — the host owns no fractional scale yet).
            core.attachOutputGeometry(
                outputID: AndroidVulkanPresenter.outputID,
                logicalX: 0, logicalY: 0,
                logicalWidth: Double(presenter.lastExtentWidth),
                logicalHeight: Double(presenter.lastExtentHeight),
                pixelWidth: UInt32(max(0, presenter.lastExtentWidth)),
                pixelHeight: UInt32(max(0, presenter.lastExtentHeight)),
                fractionalScale: 1)
            configuredGeneration = generation
        }

        let target = UInt64(max(0, frameTimeNanos))
        core.store.evaluateAnimations(atPresentationNs: target)
        presenter.targetPresentationNanoseconds = target
        defer { presenter.targetPresentationNanoseconds = nil }
        if core.renderReady(backend: presenter) { return .posted }
        return .none
    }
}

/// One acquired reference to an `ANativeWindow`, released with its owner, so
/// a Vulkan surface created over the window keeps it alive.
@safe private final class AndroidNativeWindowReference {
    private let window: UnsafeMutableRawPointer

    init(acquiring window: UnsafeMutableRawPointer) {
        unsafe self.window = window
        unsafe nucleus_android_window_acquire(window)
    }

    deinit {
        unsafe nucleus_android_window_release(window)
    }
}
