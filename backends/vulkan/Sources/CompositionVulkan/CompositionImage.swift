#if os(Linux) || os(Android) || os(Windows)
internal import Synchronization
package import Vulkan
package import VulkanC

/// What was last done with an image, or is done next.
package struct ImageUse: Equatable, Sendable {
    /// Who may touch an image. Handing it over is part of the submission that
    /// used it, and taking it back part of the next.
    package enum Holder: Sendable {
        /// The queue that draws frames.
        case device
        /// Another device, a display among them, or another process.
        case foreign
    }

    package var layout: VkImageLayout
    /// Those that wait for a semaphore, for an image that comes with one.
    package var stages: VK.PipelineStageFlags2
    package var access: VK.AccessFlags2
    package var holder: Holder

    package init(
        layout: VkImageLayout, stages: VK.PipelineStageFlags2, access: VK.AccessFlags2,
        holder: Holder = .device
    ) {
        self.layout = layout
        self.stages = stages
        self.access = access
        self.holder = holder
    }

    /// Another device or process has it, and says when it is done by a semaphore
    /// that `stages` wait for. What it holds is kept.
    package static func lent(until stages: VK.PipelineStageFlags2) -> ImageUse {
        ImageUse(layout: VK_IMAGE_LAYOUT_GENERAL, stages: stages, access: [], holder: .foreign)
    }

    /// A swapchain presents it, and says when it is done by a semaphore that
    /// `stages` wait for.
    package static func presented(until stages: VK.PipelineStageFlags2) -> ImageUse {
        ImageUse(layout: VK_IMAGE_LAYOUT_PRESENT_SRC_KHR, stages: stages, access: [])
    }

    /// Nothing has touched it, and what it holds does not matter.
    package static let untouched = ImageUse(
        layout: VK_IMAGE_LAYOUT_UNDEFINED, stages: [], access: [])
    /// A frame samples it.
    package static let sampled = ImageUse(
        layout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, stages: .fragmentShaderBit,
        access: .shaderSampledReadBit)
    /// A frame draws into it.
    package static let drawn = ImageUse(
        layout: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, stages: .colorAttachmentOutputBit,
        access: [.colorAttachmentReadBit, .colorAttachmentWriteBit])
    /// Pixels are copied into it.
    package static let filled = ImageUse(
        layout: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, stages: .copyBit, access: .transferWriteBit)
    /// Its pixels are copied out of it.
    package static let copied = ImageUse(
        layout: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, stages: .copyBit, access: .transferReadBit)

    /// What work that left the image in `layout` did with it last.
    static func last(leaving layout: VkImageLayout) -> ImageUse {
        switch layout {
        case VK_IMAGE_LAYOUT_UNDEFINED: .untouched
        case VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL: .sampled
        case VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL: .drawn
        case VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL: .filled
        default:
            ImageUse(
                layout: layout, stages: .allCommandsBit, access: [.memoryReadBit, .memoryWriteBit])
        }
    }

    private static let writes: VK.AccessFlags2 = [
        .colorAttachmentWriteBit, .transferWriteBit, .shaderWriteBit, .shaderStorageWriteBit,
        .memoryWriteBit, .hostWriteBit,
    ]

    /// What must be made visible to whatever comes next.
    var written: VK.AccessFlags2 { access.intersection(Self.writes) }

    /// Whether `next` can follow with nothing in between: it reads as this did.
    func allows(_ next: ImageUse) -> Bool {
        layout == next.layout && holder == next.holder && written.isEmpty && next.written.isEmpty
            && stages.isSuperset(of: next.stages) && access.isSuperset(of: next.access)
    }
}

/// An image that frames draw into, sample, or both, with the view and the
/// descriptor set they do it through. Both are made once, so nothing is bound
/// anew while frames repeat.
///
/// The composer keeps it until the submissions that use it complete. Only the
/// thread that records frames uses it.
@safe package final class CompositionImage {
    /// What a `FramePainter` can do with an image that is made for it.
    package static let paintedUsage: VK.ImageUsageFlags = [
        .colorAttachmentBit, .inputAttachmentBit, .sampledBit, .transferSrcBit, .transferDstBit,
    ]

    private static let made = Atomic<UInt64>(0)

    /// What the device made for an image. It outlives the image where that goes
    /// back to a pool, which hands it on as another one.
    @safe final class Backing {
        let id = CompositionImage.made.wrappingAdd(1, ordering: .relaxed).newValue
        let image: VkBorrowed<VK.Image>
        let view: VkOwned<VK.ImageView>
        let binding: ImageBinding?
        /// An `OwnedImage`, or whoever lent it. The device's image lives as long
        /// as this.
        let owner: AnyObject
        let width: Int32
        let height: Int32
        let format: VkFormat
        let ignoresAlpha: Bool
        let isScratch: Bool
        let home: ImageUse?
        let video: VideoSampling?
        var use: ImageUse

        /// `bindings` are those that frames sample it through, which `video`
        /// has of its own for an image of luma and chroma.
        init(
            _ image: VkBorrowed<VK.Image>, of owner: AnyObject, on device: VulkanDeviceLifetime,
            width: Int32, height: Int32, format: VkFormat, use: ImageUse, home: ImageUse?,
            ignoresAlpha: Bool, isScratch: Bool, bindings: ImageBindings?,
            video: VideoSampling? = nil
        ) throws(CompositionError) {
            precondition(image.belongs(to: device), "an image of another device")
            let nested = VulkanParameters()
            defer { withExtendedLifetime(nested) {} }
            var info = unsafe VkImageViewCreateInfo()
            unsafe info.image = image.handle.raw
            unsafe info.viewType = VK_IMAGE_VIEW_TYPE_2D
            unsafe info.format = format
            if let video {
                // It has no alpha to replace, and may not be given one.
                unsafe info.pNext = nested.conversion(video.handle.handle)
            } else if ignoresAlpha {
                unsafe info.components.a = VK_COMPONENT_SWIZZLE_ONE
            }
            unsafe info.subresourceRange = CompositionImage.range
            guard let view = unsafe device.createImageView(info: info) else { throw .outOfMemory }
            binding = try bindings?.bind([view.handle])
            self.view = view
            self.image = image
            self.width = width
            self.height = height
            self.format = format
            self.ignoresAlpha = ignoresAlpha
            self.isScratch = isScratch
            self.home = home
            self.video = video
            self.use = use
            self.owner = owner
        }
    }

    private let backing: Backing
    /// Takes its backing when nothing uses the image any more.
    var letGo: ((Backing) -> Void)?

    /// Unlike that of any other image there is, and never 0. An image that comes
    /// from a pool has that of the one before it.
    package var id: UInt64 { backing.id }
    package var image: VkBorrowed<VK.Image> { backing.image }
    var view: VK.ImageView { backing.view.handle }
    /// Nil for one that no frame samples.
    var binding: ImageBinding? { backing.binding }
    package var width: Int32 { backing.width }
    package var height: Int32 { backing.height }
    package var format: VkFormat { backing.format }
    /// Whether every pixel counts as opaque, whatever its alpha holds: a client
    /// can leave anything in the unused bits of its format. Such an image is
    /// only ever sampled.
    package var ignoresAlpha: Bool { backing.ignoresAlpha }
    /// What it is read through, if it holds luma and chroma. Only
    /// `FrameDraws.Program.decoded` shows such an image.
    var video: VideoSampling? { backing.video }
    package var conversion: VulkanYCbCrConversion? { backing.video?.conversion }
    /// Whether nothing it holds outlasts the submission that draws it.
    package var isScratch: Bool { backing.isScratch }
    /// What every submission that uses it leaves it for; nil where it stays as
    /// the last one used it.
    var home: ImageUse? { backing.home }
    /// The last use that submitted work made of it.
    package internal(set) var use: ImageUse {
        get { backing.use }
        set { backing.use = newValue }
    }
    /// The painter's view of this use of the image. A pool keeps the
    /// device's layout, but must not keep a recorder's canvas alive.
    package var painterRecord: AnyObject?
    /// Whose image it is.
    package var owner: AnyObject { backing.owner }

    init(_ backing: Backing) { self.backing = backing }

    deinit { letGo?(backing) }

    /// A new image, which holds nothing yet.
    convenience init(
        _ device: VulkanDeviceLifetime, width: Int32, height: Int32, format: VkFormat,
        usage: VK.ImageUsageFlags, ignoresAlpha: Bool = false, isScratch: Bool = false,
        bindings: ImageBindings
    ) throws(CompositionError) {
        let owned = try OwnedImage(
            device, width: width, height: height, format: format, usage: usage)
        self.init(
            try Backing(
                owned.image.borrowed, of: owned, on: device, width: width, height: height,
                format: format, use: .untouched, home: nil, ignoresAlpha: ignoresAlpha,
                isScratch: isScratch, bindings: usage.contains(.sampledBit) ? bindings : nil))
    }

    /// Its painter used it, by work that the queue has taken, and that leaves it
    /// in `layout`.
    package func wasPainted(leaving layout: VkImageLayout) { use = .last(leaving: layout) }

    static var range: VkImageSubresourceRange {
        VkImageSubresourceRange(
            aspectMask: VK.ImageAspectFlags.colorBit.rawValue, baseMipLevel: 0, levelCount: 1,
            baseArrayLayer: 0, layerCount: 1)
    }
}

/// An image and the memory that is its alone.
@safe private final class OwnedImage {
    let image: VkOwned<VK.Image>
    private let memory: VkOwned<VK.DeviceMemory>

    init(
        _ device: VulkanDeviceLifetime, width: Int32, height: Int32, format: VkFormat,
        usage: VK.ImageUsageFlags
    ) throws(CompositionError) {
        var info = unsafe VkImageCreateInfo()
        unsafe info.imageType = VK_IMAGE_TYPE_2D
        unsafe info.format = format
        unsafe info.extent = VkExtent3D(
            width: UInt32(width), height: UInt32(height), depth: 1)
        unsafe info.mipLevels = 1
        unsafe info.arrayLayers = 1
        unsafe info.samples = VK_SAMPLE_COUNT_1_BIT
        unsafe info.tiling = VK_IMAGE_TILING_OPTIMAL
        unsafe info.usage = usage.rawValue
        guard let image = unsafe device.createImage(info: info) else { throw .outOfMemory }
        memory = try device.allocateMemory(for: image)
        self.image = image
    }
}
#endif
