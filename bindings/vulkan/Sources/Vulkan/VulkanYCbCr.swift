#if os(Linux) || os(Android) || os(Windows)
package import VulkanC

/// How a sampler makes RGB of an image whose planes hold luma and chroma.
///
/// Vulkan fixes one into every descriptor layout and pipeline that reads such
/// an image, so each needs its own of both.
package struct VulkanYCbCrConversion: Hashable, Sendable {
    package let format: VkFormat
    package let model: VkSamplerYcbcrModelConversion
    package let range: VkSamplerYcbcrRange
    package let chromaX: VkChromaLocation
    package let chromaY: VkChromaLocation
    package let chromaFilter: VkFilter
    /// How the sampler filters. It has to be `chromaFilter` where the format
    /// reads both kinds of plane alike.
    package let filter: VkFilter

    package init(
        format: VkFormat, model: VkSamplerYcbcrModelConversion, range: VkSamplerYcbcrRange,
        chromaX: VkChromaLocation, chromaY: VkChromaLocation, chromaFilter: VkFilter,
        filter: VkFilter
    ) {
        self.format = format
        self.model = model
        self.range = range
        self.chromaX = chromaX
        self.chromaY = chromaY
        self.chromaFilter = chromaFilter
        self.filter = filter
    }
}
#endif
