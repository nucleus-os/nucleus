#if os(Linux) || os(Android) || os(Windows)
internal import Vulkan
internal import VulkanC

/// What frames read the images of one `VulkanYCbCrConversion` through. The
/// sampler is part of the descriptor sets' layout, and that of the pipelines',
/// so none of these serves an image of another conversion.
///
/// There are as many as clients declare encodings, which are few. A composer
/// keeps each it made.
@safe final class VideoSampling {
    let conversion: VulkanYCbCrConversion
    /// The views of its images are made for it.
    let handle: VkOwned<VK.SamplerYcbcrConversion>
    let images: ImageBindings
    /// Set 0 holds one of its images. The rest is as in any other pipeline.
    let layout: VkOwned<VK.PipelineLayout>

    init(
        _ device: VulkanDeviceLifetime, _ conversion: VulkanYCbCrConversion, tables: ImageBindings
    ) throws(CompositionError) {
        guard let create = unsafe device.dispatch.vkCreateSamplerYcbcrConversion,
            let destroy = unsafe device.dispatch.vkDestroySamplerYcbcrConversion
        else { throw .missingCommands }
        var info = unsafe VkSamplerYcbcrConversionCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_SAMPLER_YCBCR_CONVERSION_CREATE_INFO
        unsafe info.format = conversion.format
        unsafe info.ycbcrModel = conversion.model
        unsafe info.ycbcrRange = conversion.range
        unsafe info.xChromaOffset = conversion.chromaX
        unsafe info.yChromaOffset = conversion.chromaY
        unsafe info.chromaFilter = conversion.chromaFilter
        var made: VkSamplerYcbcrConversion?
        try device.check(
            unsafe create(device.handle, &info, nil, &made), .vkCreateSamplerYcbcrConversion)
        let handle = unsafe VkOwned(
            adopting: VK.SamplerYcbcrConversion(made!), device: device
        ) { unsafe destroy($0, $1.raw, nil) }
        let sampler = try Sampler(
            device, filter: conversion.filter, conversion: handle.handle)
        // The device may take a descriptor for every plane, of which no format
        // has more than three.
        images = try ImageBindings(device, sampler: sampler, count: 1, descriptorsPerImage: 3)
        layout = try PipelineMaker.makeLayout(device, images: images, tables: tables)
        self.handle = handle
        self.conversion = conversion
    }
}
#endif
