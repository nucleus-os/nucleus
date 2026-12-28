// What a frame composer needs of the images it does not make itself: those that
// windows are drawn into, and those that show what clients made.

#if os(Linux) || os(Android) || os(Windows)
internal import FrameExecution
package import Vulkan
package import VulkanC

/// An image that frames draw into or sample by turns with another device,
/// another process, a swapchain or this device's own transfers. Whoever submits
/// work on it keeps `owner` until that completes.
@safe package final class SharedImage {
    package let image: VkBorrowed<VK.Image>
    /// The image lives as long as this does. It keeps no `SharedImage`.
    package let owner: AnyObject
    package let width: Int32
    package let height: Int32
    package let format: VkFormat
    /// Whether its producer leaves anything in what the format has of alpha.
    package let ignoresAlpha: Bool
    /// What a composer knows the image as, made once. It keeps `owner`, and no
    /// reference to this.
    package var composed: AnyObject?

    /// Its size, and the colors it can store.
    var stored: CompositionFormat {
        CompositionFormat(
            width: width, height: height,
            range: format == VK_FORMAT_R16G16B16A16_SFLOAT ? .extended : .standard)
    }

    init(
        _ image: VkBorrowed<VK.Image>, of owner: AnyObject, width: UInt32, height: UInt32,
        format: VkFormat, ignoresAlpha: Bool = false
    ) {
        self.image = image
        self.owner = owner
        self.width = Int32(width)
        self.height = Int32(height)
        self.format = format
        self.ignoresAlpha = ignoresAlpha
    }

    package convenience init(
        _ image: VkOwnedImageBox, width: UInt32, height: UInt32, format: VkFormat,
        ignoresAlpha: Bool = false
    ) {
        self.init(
            image.borrowed, of: image, width: width, height: height, format: format,
            ignoresAlpha: ignoresAlpha)
    }
}

/// What a frame drawn into a window's image uses until the device is done with
/// it, though the presenter may have let go of it by then.
package final class FrameTargetBacking {
    package let image: SharedImage
    /// Whatever keeps the image's memory, and the semaphores that the frame
    /// waits for and signals.
    private let owners: [AnyObject]

    init(_ image: SharedImage, keeping owners: [AnyObject]) {
        self.image = image
        self.owners = owners
    }
}

/// What a client surface shows, as a composer finds it.
package enum ComposerClient {
    /// Its client's buffer, and how one of luma and chroma is read.
    case lent(SharedImage, VulkanYCbCrConversion?)
    /// An image that this queue's transfers fill from the client's memory, and
    /// leave as fragment shaders sample it. Frames leave it so too.
    case filled(SharedImage)
}
#endif
