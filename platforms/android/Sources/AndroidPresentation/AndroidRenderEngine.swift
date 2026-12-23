internal import AndroidC
internal import AndroidImages
internal import NucleusDiagnostics
package import NucleusRendering
package import RenderModel
internal import Renderer
internal import RendererVulkan
internal import TextRenderingBridge
internal import Vulkan
internal import VulkanC

// Only the render looper may create, use and release this device.
package enum RenderStatus: Int32, Sendable {
    case none = 0
    case posted = 1
    case no_surface = 2
    case invalid_surface = 3
    case recreated = 4
    case acquire_failed = 5
    case render_failed = 6
    case present_failed = 7
}

package final class AndroidRenderEngine {
    // Only the dedicated validation APK owns process-wide diagnostics.
    private static let validationLog = NucleusLogging.install(maximumRecordBytes: 3900) { line in
        line.withCString { unsafe nucleus_android_validation_log($0) }
    }
    private let core: RenderCore<VulkanRenderGPU>
    private let presenter: AndroidVulkanPresenter
    /// Surface generation the swapchain was last configured for; .max = unconfigured.
    private var configuredGeneration: UInt64 = .max
    private var pendingTimings: [UInt64] = []
    /// The frame each application's surface shows on this device.
    private var shownImages: [UInt64: UInt64] = [:]

    package var heldSubmissions: Int { presenter.audit?.heldSubmissions ?? 0 }
    package var sampling: Bool { presenter.sampling }

    package var lastExtentWidth: Int32 { presenter.lastExtentWidth }
    package var lastExtentHeight: Int32 { presenter.lastExtentHeight }
    package var lastStatus: RenderStatus { presenter.lastStatus }

    /// Bring up the render core (Vulkan instance/device + Graphite context) and the
    /// swapchain presenter over its device. Returns nil if the GPU stack is
    /// unavailable.
    package init?(
        window: UnsafeMutableRawPointer,
        cacheDirectory: String?,
        reference: Bool,
        validation: Bool,
        resourceHost: SwiftResourceHost,
        images: AndroidImageStore,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) {
        guard
            nucleus.text.installTextRenderingBridge()
                != nucleus.text.TextRenderingBridgeInstallStatus
                .conflictingProvider
        else {
            return nil
        }
        if validation { _ = Self.validationLog }
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: "Nucleus Android",
                pipelineCache: cacheDirectory.map {
                    VulkanPipelineCache(directory: $0 + "/nucleus/pipelines")
                }, presentation: .swapchain, enableValidation: validation),
            let surface = unsafe bootstrap.createSurface(
                over: AndroidNativeWindowReference(acquiring: window),
                { instance, dispatch in
                    guard let create = unsafe dispatch.vkCreateAndroidSurfaceKHR else { return nil }
                    // The acquired ANativeWindow stays alive through surface destruction.
                    var info = unsafe VkAndroidSurfaceCreateInfoKHR()
                    unsafe info.sType = VK_STRUCTURE_TYPE_ANDROID_SURFACE_CREATE_INFO_KHR
                    unsafe info.window = OpaquePointer(window)
                    var surface: VkSurfaceKHR?
                    guard unsafe create(instance, &info, nil, &surface) == VK_SUCCESS else {
                        return nil
                    }
                    return unsafe surface
                }),
            let core = RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap,
                qualification: .surface(surface),
                resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink)
        else { return nil }
        guard
            let presenter = AndroidVulkanPresenter(
                gpu: core.gpu, surface: surface, audit: reference ? SwapchainAudit() : nil)
        else {
            return nil
        }
        self.core = core
        self.presenter = presenter
        images.opened(
            core.gpu.lentImageDeviceUUID.map { .opened(AndroidWindowDevice(uuid: $0)) }
                ?? .unsupported)
    }

    /// Take the frames applications lent the scene about to be drawn.
    private func adopt(_ images: AndroidPublishedImages) {
        for surface in shownImages.keys where images.images[surface] == nil {
            core.releaseSurfaceTexture(clientSurfaceID: surface)
            shownImages[surface] = nil
        }
        for (surface, image) in images.images where shownImages[surface] != image.id {
            // A frame that cannot be imported is not tried again. The core
            // logs why, and the surface keeps its last one.
            shownImages[surface] = image.id
            _ = core.registerClientSurfaceImage(
                clientSurfaceID: surface, image: image.client, width: UInt32(image.buffer.width),
                height: UInt32(image.buffer.height),
                contentGeneration: core.freshContentGeneration()
            )
        }
    }

    deinit { core.waitForGpuIdle() }

    /// Keep the report alive through destruction of the instance and its device.
    package static func retire(_ engine: inout AndroidRenderEngine?) {
        let report = engine?.core.gpu.device.instance.validation
        engine = nil
        if let report {
            nucleus_android_validation_report(Int64(report.errorCount), Int64(report.warningCount))
        }
    }

    /// Record a leased publication into this generation's Vulkan surface.
    package func frame(
        width: Int32, height: Int32, scale: Double,
        generation: UInt64, target: UInt64, publication: ScenePublication,
        images: AndroidPublishedImages,
        holdRetirement: Bool,
        current: @escaping @Sendable () -> Bool,
        acceptSubmission: @escaping @Sendable () -> Bool
    ) -> OutputRenderOutcome {
        if configuredGeneration != generation {
            guard presenter.configure(width: width, height: height) else {
                return .failed(.unavailable)
            }
            // Register the output geometry at the swapchain's actual drawable extent
            // using the same pixels per point as UI layout and input.
            core.attachOutputGeometry(
                outputID: AndroidVulkanPresenter.outputID,
                logicalX: 0, logicalY: 0,
                logicalWidth: Double(presenter.lastExtentWidth) / scale,
                logicalHeight: Double(presenter.lastExtentHeight) / scale,
                pixelWidth: UInt32(max(0, presenter.lastExtentWidth)),
                pixelHeight: UInt32(max(0, presenter.lastExtentHeight)),
                fractionalScale: scale)
            configuredGeneration = generation
        }

        presenter.audit?.holdingSubmissions = holdRetirement
        let sample = publication.scene.samplingAnimations(at: target)
        let frame = sample.map { ScenePublication(scene: $0, elapsedNs: 0) } ?? publication
        presenter.sampling = publication.scene.isAnimating
        adopt(images)
        core.adopt(frame)
        presenter.current = current
        presenter.acceptSubmission = acceptSubmission
        presenter.targetPresentationNanoseconds = target
        defer {
            presenter.current = nil
            presenter.acceptSubmission = nil
            presenter.targetPresentationNanoseconds = nil
        }
        let previous = presenter.presentedSerial
        var result = OutputRenderOutcome.failed(.unavailable)
        _ = core.renderReady(backend: presenter, adopted: frame) { result = $0.outcome }
        if presenter.audit != nil && nucleus_android_trace_enabled() != 0 {
            // Graphite timestamps describe completed work. Publish at observation
            // without waiting on a fence or attributing it to the current tick.
            let completed = core.pollCompletedSubmissionSerial()
            pendingTimings.removeAll { serial in
                guard serial <= completed else { return false }
                if let elapsed = core.takeCompletedSubmissionGpuElapsedNs(serial) {
                    nucleus_android_trace_gpu_ns(elapsed)
                }
                return true
            }
            if previous != presenter.presentedSerial {
                // Bound diagnostics to the two in-flight swapchain slots.
                if pendingTimings.count == 2 { pendingTimings.removeFirst() }
                pendingTimings.append(presenter.presentedSerial)
            }
        } else if !pendingTimings.isEmpty {
            pendingTimings.removeAll(keepingCapacity: true)
        }
        // A free submission slot can precede a free SurfaceView image.
        // Keep the publication and retry on the next Choreographer tick.
        if case .failed(.acquisition) = result, presenter.acquisitionDeferred { return .blocked }
        return result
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
