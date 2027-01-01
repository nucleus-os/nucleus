#if os(Linux) || os(Android) || os(Windows)
internal import BitmeadowSynchronization
internal import Vulkan
internal import VulkanC

/// Descriptor sets of one shape: `count` images, all read through one sampler
/// that never changes.
///
/// A set is written when it is made and kept as long as its images are, so
/// frames only bind. One that is given back waits here for the next.
@safe final class ImageBindings {
    let layout: VkOwned<VK.DescriptorSetLayout>
    let count: Int
    private let device: VulkanDeviceLifetime
    /// The layout reads through it.
    private let sampler: Sampler
    private let allocate: PFN_vkAllocateDescriptorSets
    private let update: PFN_vkUpdateDescriptorSets
    private var pools: [Pool] = []
    private let free = Lock<[VK.DescriptorSet]>([])
    /// Sets written since the start.
    private(set) var written = 0
    private let descriptorsPerImage: UInt32

    private static let setsPerPool: UInt32 = 32

    /// `descriptorsPerImage` is how many of a pool's one image may take.
    init(
        _ device: VulkanDeviceLifetime, sampler: Sampler, count: Int,
        descriptorsPerImage: UInt32 = 1
    ) throws(CompositionError) {
        guard let create = unsafe device.dispatch.vkCreateDescriptorSetLayout,
            let destroy = unsafe device.dispatch.vkDestroyDescriptorSetLayout,
            let allocate = unsafe device.dispatch.vkAllocateDescriptorSets,
            let update = unsafe device.dispatch.vkUpdateDescriptorSets
        else { throw .missingCommands }
        self.device = device
        self.sampler = sampler
        self.count = count
        self.descriptorsPerImage = descriptorsPerImage
        unsafe self.allocate = allocate
        unsafe self.update = update
        let nested = VulkanParameters()
        defer { withExtendedLifetime(nested) {} }
        let reading = unsafe nested.copy(Optional(sampler.handle.handle.raw))
        var bindings: [VkDescriptorSetLayoutBinding] = unsafe []
        for index in 0..<UInt32(count) {
            var binding = unsafe VkDescriptorSetLayoutBinding()
            unsafe binding.binding = index
            unsafe binding.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
            unsafe binding.descriptorCount = 1
            unsafe binding.stageFlags = VK.ShaderStageFlags.fragmentBit.rawValue
            unsafe binding.pImmutableSamplers = reading
            unsafe bindings.append(binding)
        }
        var info = unsafe VkDescriptorSetLayoutCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO
        unsafe info.bindingCount = UInt32(bindings.count)
        unsafe info.pBindings = nested.array(bindings)
        var made: VkDescriptorSetLayout?
        try device.check(
            unsafe create(device.handle, &info, nil, &made), .vkCreateDescriptorSetLayout)
        layout = unsafe VkOwned(adopting: VK.DescriptorSetLayout(made!), device: device) {
            unsafe destroy($0, $1.raw, nil)
        }
    }

    /// A set that reads `views`, which must outlive it, in their order.
    func bind(_ views: [VK.ImageView]) throws(CompositionError) -> ImageBinding {
        precondition(views.count == count, "a set reads \(count) images, not \(views.count)")
        let recycled = free.withLock { $0.popLast() }
        let set = if let recycled { recycled } else { try makeSet() }
        let nested = VulkanParameters()
        defer { withExtendedLifetime(nested) {} }
        var writes: [VkWriteDescriptorSet] = unsafe []
        for (index, view) in views.enumerated() {
            let image = unsafe VkDescriptorImageInfo(
                sampler: nil, imageView: view.raw,
                imageLayout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
            var write = unsafe VkWriteDescriptorSet()
            unsafe write.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET
            unsafe write.dstSet = set.raw
            unsafe write.dstBinding = UInt32(index)
            unsafe write.descriptorCount = 1
            unsafe write.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
            unsafe write.pImageInfo = nested.copy(image)
            unsafe writes.append(write)
        }
        unsafe update(device.handle, UInt32(writes.count), nested.array(writes), 0, nil)
        written += 1
        return ImageBinding(set, from: self)
    }

    /// Any thread may release the last use of an image.
    fileprivate func recycle(_ set: VK.DescriptorSet) { free.withLock { $0.append(set) } }

    private func makeSet() throws(CompositionError) -> VK.DescriptorSet {
        if let pool = pools.last, let set = try allocate(from: pool) { return set }
        let pool = try Pool(
            device, sets: Self.setsPerPool, descriptorsPerSet: UInt32(count) * descriptorsPerImage)
        pools.append(pool)
        guard let set = try allocate(from: pool) else { throw .outOfMemory }
        return set
    }

    /// Nil when `pool` has no set left.
    private func allocate(from pool: Pool) throws(CompositionError) -> VK.DescriptorSet? {
        guard pool.left > 0 else { return nil }
        var made: VkDescriptorSet?
        let result = unsafe withUnsafePointer(to: Optional(layout.handle.raw)) { layout in
            var info = unsafe VkDescriptorSetAllocateInfo()
            unsafe info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO
            unsafe info.descriptorPool = pool.handle.handle.raw
            unsafe info.descriptorSetCount = 1
            unsafe info.pSetLayouts = layout
            return unsafe allocate(device.handle, &info, &made)
        }
        try device.check(result, .vkAllocateDescriptorSets)
        pool.left -= 1
        return unsafe VK.DescriptorSet(made!)
    }

    private final class Pool {
        let handle: VkOwned<VK.DescriptorPool>
        var left: UInt32

        init(_ device: VulkanDeviceLifetime, sets: UInt32, descriptorsPerSet: UInt32)
            throws(CompositionError)
        {
            left = sets
            let nested = VulkanParameters()
            defer { withExtendedLifetime(nested) {} }
            var info = unsafe VkDescriptorPoolCreateInfo()
            unsafe info.maxSets = sets
            unsafe info.poolSizeCount = 1
            unsafe info.pPoolSizes = nested.copy(
                VkDescriptorPoolSize(
                    type: VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
                    descriptorCount: sets * descriptorsPerSet))
            guard let made = unsafe device.createDescriptorPool(info: info) else {
                throw .outOfMemory
            }
            handle = made
        }
    }
}

/// A descriptor set, given back when its last user lets it go. Its images, and
/// so the frames that read them, keep it until the GPU is done with it.
@safe final class ImageBinding {
    let set: VK.DescriptorSet
    private let source: ImageBindings

    fileprivate init(_ set: VK.DescriptorSet, from source: ImageBindings) {
        self.set = set
        self.source = source
    }

    deinit { source.recycle(set) }
}

/// Filtering that stops at an image's edges.
@safe final class Sampler {
    let handle: VkOwned<VK.Sampler>

    /// `conversion` makes RGB of what the sampler reads.
    init(
        _ device: VulkanDeviceLifetime, filter: VkFilter = VK_FILTER_LINEAR,
        conversion: VK.SamplerYcbcrConversion? = nil
    ) throws(CompositionError) {
        guard let create = unsafe device.dispatch.vkCreateSampler,
            let destroy = unsafe device.dispatch.vkDestroySampler
        else { throw .missingCommands }
        let nested = VulkanParameters()
        defer { withExtendedLifetime(nested) {} }
        var info = unsafe VkSamplerCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO
        if let conversion { unsafe info.pNext = nested.conversion(conversion) }
        unsafe info.magFilter = filter
        unsafe info.minFilter = filter
        unsafe info.mipmapMode = VK_SAMPLER_MIPMAP_MODE_NEAREST
        unsafe info.addressModeU = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE
        unsafe info.addressModeV = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE
        unsafe info.addressModeW = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE
        var made: VkSampler?
        try device.check(unsafe create(device.handle, &info, nil, &made), .vkCreateSampler)
        handle = unsafe VkOwned(adopting: VK.Sampler(made!), device: device) {
            unsafe destroy($0, $1.raw, nil)
        }
    }
}

extension VulkanParameters {
    /// What names `conversion` to a sampler and to the views it reads.
    @unsafe func conversion(_ conversion: VK.SamplerYcbcrConversion) -> UnsafeRawPointer {
        var info = unsafe VkSamplerYcbcrConversionInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_SAMPLER_YCBCR_CONVERSION_INFO
        unsafe info.conversion = conversion.raw
        return unsafe UnsafeRawPointer(copy(info))
    }
}
#endif
