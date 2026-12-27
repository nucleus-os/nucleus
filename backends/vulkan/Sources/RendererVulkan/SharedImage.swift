// What a frame composer needs of the images this device shares with others:
// the buffers that windows are drawn into, and those that clients lend.

#if os(Linux)
package import Vulkan
package import VulkanC

/// An image that this device draws into or samples by turns with another device
/// or process. Whoever submits work on it keeps `image` until that completes.
@safe package final class SharedImage {
    package let image: VkOwnedImageBox
    package let width: Int32
    package let height: Int32
    package let format: VkFormat
    /// Whether its producer leaves anything in what the format has of alpha.
    package let ignoresAlpha: Bool
    /// What a composer knows the image as, made once. It keeps no reference to
    /// this.
    package var composed: AnyObject?

    init(
        _ image: VkOwnedImageBox, width: UInt32, height: UInt32, format: VkFormat,
        ignoresAlpha: Bool
    ) {
        self.image = image
        self.width = Int32(width)
        self.height = Int32(height)
        self.format = format
        self.ignoresAlpha = ignoresAlpha
    }
}

/// What a frame drawn into a window's buffer uses until the device is done with
/// it, though the presenter may have let go of its buffers by then.
package final class FrameTargetBacking {
    package let target: GbmRenderTarget
    /// Signals once the frame is drawn.
    package let completion: RenderCompletionSemaphore

    init(_ target: GbmRenderTarget, _ completion: RenderCompletionSemaphore) {
        self.target = target
        self.completion = completion
    }
}

/// What a client surface shows, as a composer finds it.
package enum ComposerClient {
    /// Its client's buffer.
    case lent(SharedImage)
    /// Content that only Graphite samples, by what it is.
    case graphite(String)
}
#endif
