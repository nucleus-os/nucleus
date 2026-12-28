// The Vulkan frame target: the borrowed image a presentation backend hands the
// render core for one frame, with the semaphores its submission waits on and
// signals. The core's composer draws into it and submits against it according
// to its kind.

#if os(Linux) || os(Android) || os(Windows)
package import Vulkan
package import VulkanC

/// What becomes of the image a frame is drawn into, and so how its submission
/// leaves it. The image itself is owned by the backend (a GBM scanout BO on
/// Linux, a swapchain image on Android); the core only borrows it for the
/// duration of one frame.
package enum FrameTargetKind {
    /// A DRM/KMS scanout buffer object imported as a Vulkan image (Linux).
    case drmScanout
    /// The GPU's own image a frame is rendered into before the presenter
    /// copies it into memory another device reads: that device's scanout
    /// buffer, or a client buffer a compositor's GPU samples (Linux). The
    /// submission leaves it in `VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL` and
    /// signals the semaphore the copy waits on.
    case copySource
    /// A client DMA-BUF, which another device or queue reads: a window's, or
    /// the destination of a capture.
    case clientBackingStore
    /// A Vulkan swapchain image (Android `VK_KHR_android_surface`).
    case swapchainColor
    /// A GPU-only image a virtual output composites into and a capture reads
    /// back. Nothing waits on its completion but the render core's own serial.
    case offscreen

    /// Whether something other than the renderer reads the image once its
    /// semaphore says that it is drawn. Without one, nothing would tell.
    var requiresSignal: Bool {
        switch self {
        case .drmScanout, .copySource: true
        case .clientBackingStore, .swapchainColor, .offscreen: false
        }
    }
}

/// The Vulkan image the core draws one frame into. The backend keeps ownership
/// of the image, and the submission retains it with its semaphores until it
/// completes.
package struct VulkanFrameTarget {
    /// The image, and whatever must live as long as the submission uses it. The
    /// presenter can let go of either before the submission is known to be
    /// complete.
    package let backing: FrameTargetBacking
    /// The image's current layout when acquired (`VK_IMAGE_LAYOUT_UNDEFINED` for a
    /// fresh scanout BO or a just-acquired swapchain image).
    package let initialLayout: VkImageLayout
    /// The queue family that holds the image when it is acquired.
    package let queueFamily: UInt32
    package let kind: FrameTargetKind
    /// Request elapsed GPU time only when the presenter consumes it.
    /// Every submission still reports completion for resource retirement.
    package let measureGPU: Bool
    /// What the submission waits for before it draws: a swapchain's acquire
    /// semaphore, and nothing for any other kind.
    package let waitSemaphore: VkBorrowed<VK.Semaphore>?
    /// What the submission signals once the frame is drawn: the semaphore
    /// `vkQueuePresentKHR` waits on, the exportable one KMS consumes, the one a
    /// copy waits on, or the one whose sync file a Wayland presenter exports.
    package let signalSemaphore: VkBorrowed<VK.Semaphore>?

    /// Whether `device` can draw into it, and tell its reader so.
    package func canBeDrawn(on device: VulkanDeviceLifetime) -> Bool {
        backing.image.image.belongs(to: device) && waitSemaphore?.belongs(to: device) != false
            && signalSemaphore?.belongs(to: device) != false
            && (signalSemaphore != nil || !kind.requiresSignal)
    }

    /// All of `shared` for one frame. `owners` are whatever else must live
    /// until the device is done with it, which includes the semaphores.
    package init(
        _ shared: SharedImage,
        keeping owners: [AnyObject] = [],
        initialLayout: VkImageLayout,
        queueFamily: UInt32,
        kind: FrameTargetKind,
        measureGPU: Bool = false,
        waitSemaphore: VkBorrowed<VK.Semaphore>? = nil,
        signalSemaphore: VkBorrowed<VK.Semaphore>? = nil
    ) {
        backing = FrameTargetBacking(shared, keeping: owners)
        self.initialLayout = initialLayout
        self.queueFamily = queueFamily
        self.kind = kind
        self.measureGPU = measureGPU
        self.waitSemaphore = waitSemaphore
        self.signalSemaphore = signalSemaphore
    }
}
#endif
