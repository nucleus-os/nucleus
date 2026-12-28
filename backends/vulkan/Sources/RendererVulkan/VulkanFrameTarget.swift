// The Vulkan frame target: the borrowed image a presentation backend hands the
// render core for one frame, with the semaphores its submission waits on and
// signals. `VulkanRenderGPU` wraps it as a Graphite surface and submits against
// it according to its kind.

#if os(Linux) || os(Android) || os(Windows)
package import Vulkan
package import VulkanC

/// What kind of GPU image the core is recording into — selects the Vulkan image
/// usage flags the Graphite render-target wrap needs. The image itself is owned by
/// the backend (a GBM scanout BO on Linux, a swapchain image on Android); the core
/// only borrows it for the duration of one recorded frame.
package enum FrameTargetKind {
    /// A DRM/KMS scanout buffer object imported as a Vulkan image (Linux).
    case drmScanout
    /// The GPU's own image a frame is rendered into before the presenter
    /// copies it into memory another device reads: that device's scanout
    /// buffer, or a client buffer a compositor's GPU samples (Linux). The
    /// submission leaves it in `VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL` and
    /// signals the semaphore the copy waits on.
    case copySource
    /// A client DMA-BUF. A Wayland presenter supplies the export owners
    /// for a foreign handoff. Local capture targets stay on the device.
    case clientBackingStore
    /// A Vulkan swapchain image (Android `VK_KHR_android_surface`).
    case swapchainColor
    /// A GPU-only image a virtual output composites into and a capture reads
    /// back. Nothing waits on its completion but the render core's own serial.
    case offscreen
}

/// The Vulkan image the core records one frame into. The backend keeps
/// ownership of the image. For Wayland the submission also retains the
/// image and semaphore until Graphite reports completion.
@safe package struct VulkanFrameTarget {
    /// The borrowed color-attachment `VkImage` the frame is composited into.
    package let image: VkBorrowed<VK.Image>
    package var width: Int32
    package var height: Int32
    package var format: VkFormat
    package var tiling: VkImageTiling
    /// The image's current layout when acquired (`VK_IMAGE_LAYOUT_UNDEFINED` for a
    /// fresh scanout BO or a just-acquired swapchain image).
    package var initialLayout: VkImageLayout
    /// The exact usage flags the backend used when the image was created. The
    /// render core forwards these unchanged to Graphite; it must not reconstruct
    /// them from the target kind because Vulkan validates the real image contract.
    package var usageFlags: VK.ImageUsageFlags
    package var queueFamily: UInt32
    /// Premultiplied alpha vs opaque (false for an XRGB-style scanout BO).
    package var hasAlpha: Bool
    package var kind: FrameTargetKind
    /// Request elapsed GPU time only when the presenter consumes it.
    /// Every submission still reports completion for resource retirement.
    package let measureGPU: Bool
    /// WSI swapchain only (`kind == .swapchainColor`): the acquire semaphore the
    /// GPU work waits on before rendering, and the semaphore signaled when it
    /// completes (the one `vkQueuePresentKHR` waits on). DRM scanout requires
    /// `signalSemaphore` as the exportable render-complete semaphore KMS consumes;
    /// only `waitSemaphore` is nil on that path. Wayland clients supply the
    /// signal semaphore whose sync file the presenter exports.
    package let waitSemaphore: VkBorrowed<VK.Semaphore>?
    package let signalSemaphore: VkBorrowed<VK.Semaphore>?
    /// The image as a composer knows it, and the owners of the semaphores. The
    /// presenter can let go of either before the submission is known to be
    /// complete. Only Graphite draws into a target without one.
    package private(set) var backing: FrameTargetBacking?

    package func belongs(to device: VulkanDeviceLifetime) -> Bool {
        image.belongs(to: device) && waitSemaphore?.belongs(to: device) != false
            && signalSemaphore?.belongs(to: device) != false
    }

    package init(
        image: VkBorrowed<VK.Image>,
        width: Int32,
        height: Int32,
        format: VkFormat,
        tiling: VkImageTiling,
        initialLayout: VkImageLayout,
        usageFlags: VK.ImageUsageFlags,
        queueFamily: UInt32,
        hasAlpha: Bool,
        kind: FrameTargetKind,
        measureGPU: Bool = false,
        waitSemaphore: VkBorrowed<VK.Semaphore>? = nil,
        signalSemaphore: VkBorrowed<VK.Semaphore>? = nil
    ) {
        self.image = image
        self.width = width
        self.height = height
        self.format = format
        self.tiling = tiling
        self.initialLayout = initialLayout
        self.usageFlags = usageFlags
        self.queueFamily = queueFamily
        self.hasAlpha = hasAlpha
        self.kind = kind
        self.measureGPU = measureGPU
        self.waitSemaphore = waitSemaphore
        self.signalSemaphore = signalSemaphore
    }

    /// All of `shared` for one frame. `owners` are whatever else must live
    /// until the device is done with it, which includes the semaphores.
    package init(
        _ shared: SharedImage,
        keeping owners: [AnyObject] = [],
        tiling: VkImageTiling,
        initialLayout: VkImageLayout,
        usageFlags: VK.ImageUsageFlags,
        queueFamily: UInt32,
        hasAlpha: Bool,
        kind: FrameTargetKind,
        measureGPU: Bool = false,
        waitSemaphore: VkBorrowed<VK.Semaphore>? = nil,
        signalSemaphore: VkBorrowed<VK.Semaphore>? = nil
    ) {
        self.init(
            image: shared.image, width: shared.width, height: shared.height,
            format: shared.format, tiling: tiling, initialLayout: initialLayout,
            usageFlags: usageFlags, queueFamily: queueFamily, hasAlpha: hasAlpha, kind: kind,
            measureGPU: measureGPU, waitSemaphore: waitSemaphore,
            signalSemaphore: signalSemaphore)
        backing = FrameTargetBacking(shared, keeping: owners)
    }
}
#endif
