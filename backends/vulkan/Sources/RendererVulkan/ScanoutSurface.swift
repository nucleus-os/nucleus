// `ScanoutSurface` assembles a `nucleus.skia.VulkanImageDescriptor` from a borrowed
// Vulkan scanout image and wraps it as a Graphite render-target `Surface` — the BO the compositor
// composites into and KMS flips. This is the render-target analog of
// `Recorder.wrapBackendImage` (which produces a sampleable `Image`).
//
// The marshaling (`descriptor`) is hardware-independent and the verifiable unit.
// The wrap (`wrap`) couples to a live recorder. The bridge is image-source-
// agnostic: at the cutover the VkImage is the GBM-scanout-BO image from the
// attachment VkImage works.

#if os(Linux) || os(Android) || os(Windows)
import SkiaGraphiteBridge
package import Vulkan
package import VulkanC

/// A borrowed Vulkan scanout image plus the metadata the façade needs to wrap it
/// as a Graphite render target. Every handle is borrowed — see the lifetime
/// contract on `ScanoutSurface`.
/// Pure borrowed-handle metadata. No operation dereferences the handles until
/// `wrapBackendSurface`, whose caller owns the stated scanout lifetime.
@safe package struct ScanoutImageParams {
    /// The borrowed `VkImage`. Must include `VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT`
    /// in `usageFlags` for the wrap to produce a render target.
    package var image: VkImage?
    /// The borrowed backing `VkDeviceMemory`, or nil (the façade tolerates a null
    /// memory for render targets).
    package var memory: VkDeviceMemory?
    /// Bound allocation size; 0 → indeterminate / borrowed.
    package var allocSize: UInt64
    package var width: Int32
    package var height: Int32
    package var format: VkFormat
    package var tiling: VkImageTiling
    /// The image's current layout (e.g. `VK_IMAGE_LAYOUT_UNDEFINED` for a fresh BO).
    package var initialLayout: VkImageLayout
    package var usageFlags: VK.ImageUsageFlags
    package var queueFamilyIndex: UInt32
    /// Premultiplied alpha vs opaque (false for an XRGB-style scanout BO).
    package var hasAlpha: Bool
    package var sampleCount: UInt32

    package init(
        image: VkImage?,
        memory: VkDeviceMemory?,
        allocSize: UInt64,
        width: Int32,
        height: Int32,
        format: VkFormat,
        tiling: VkImageTiling,
        initialLayout: VkImageLayout,
        usageFlags: VK.ImageUsageFlags,
        queueFamilyIndex: UInt32,
        hasAlpha: Bool,
        sampleCount: UInt32 = 1
    ) {
        unsafe self.image = image
        unsafe self.memory = memory
        self.allocSize = allocSize
        self.width = width
        self.height = height
        self.format = format
        self.tiling = tiling
        self.initialLayout = initialLayout
        self.usageFlags = usageFlags
        self.queueFamilyIndex = queueFamilyIndex
        self.hasAlpha = hasAlpha
        self.sampleCount = sampleCount
    }
}

/// Bridges a borrowed Vulkan scanout image to a Graphite render-target `Surface`.
///
/// LIFETIME CONTRACT: the borrowed `VkImage` (and its `VkDeviceMemory`) MUST
/// outlive the returned `Surface` and every command buffer that uses it. Pass
/// their owner to have Graphite keep it that long. Without one, the `VkOwned`
/// holding the image must be destroyed only AFTER the Surface's scope ends, and
/// the whole chain torn down before the Graphite context. A Surface backed by a
/// backend texture faults if used after its backing is freed.
package enum ScanoutSurface {
    /// Pure marshaling: assemble the façade descriptor from the borrowed image.
    /// No GPU access — the hardware-independent unit. `VkImage`/`VkDeviceMemory`
    /// handles marshal to the descriptor's `void *` fields the same way device
    /// handles do (`UnsafeMutableRawPointer(handle)`); the `VkFormat` /
    /// `VkImageTiling` / `VkImageLayout` C enums lower to their `uint32_t` bits.
    package static func descriptor(_ params: ScanoutImageParams)
        -> nucleus.skia.VulkanImageDescriptor
    {
        var desc = unsafe nucleus.skia.VulkanImageDescriptor()
        if let image = unsafe params.image {
            unsafe desc.image = UnsafeMutableRawPointer(image)
        }
        if let memory = unsafe params.memory {
            unsafe desc.memory = UnsafeMutableRawPointer(memory)
        }
        unsafe desc.allocSize = params.allocSize
        unsafe desc.format = VK.bits(params.format)
        unsafe desc.width = params.width
        unsafe desc.height = params.height
        unsafe desc.imageTiling = VK.bits(params.tiling)
        unsafe desc.imageLayout = VK.bits(params.initialLayout)
        unsafe desc.imageUsageFlags = params.usageFlags.rawValue
        unsafe desc.sampleCount = params.sampleCount
        unsafe desc.queueFamilyIndex = params.queueFamilyIndex
        unsafe desc.hasAlpha = params.hasAlpha
        return unsafe desc
    }

    /// Wrap the borrowed image as a Graphite render-target `Surface`. The returned
    /// Surface is invalid (`isValid() == false`) on an unusable descriptor (e.g. a
    /// null image, or `usageFlags` lacking `VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT`).
    ///
    /// `owner` keeps the image and its memory. Graphite lets go of it on any
    /// thread, once nothing it recorded uses the image.
    package static func wrap(
        recorder: nucleus.skia.Recorder, params: ScanoutImageParams, owner: AnyObject? = nil
    ) -> nucleus.skia.Surface {
        let retained = unsafe owner.map { unsafe Unmanaged.passRetained($0).toOpaque() }
        return unsafe recorder.wrapBackendSurface(descriptor(params), retained) { owner in
            guard let owner = unsafe owner else { return }
            unsafe Unmanaged<AnyObject>.fromOpaque(owner).release()
        }
    }
}
#endif
