#if os(Linux) || os(Android) || os(Windows)
internal import Vulkan
internal import VulkanC

/// One frame's descriptor sets, reused once the GPU has finished the frame.
/// Ordinary sets need no extension, which push descriptors do on Android.
@safe final class DescriptorSets {
    private static let setsPerPool: UInt32 = 64
    /// More of each kind than one set can hold, so a new pool always serves.
    private static let descriptorsPerPool: UInt32 = 256

    private let gpu: VulkanDeviceLifetime
    private let api: QueueCommands
    private var pools: [VkDescriptorPool] = unsafe []
    private var active = 0

    init(_ gpu: VulkanDeviceLifetime, api: QueueCommands) {
        self.gpu = gpu
        self.api = api
    }

    deinit {
        for unsafe pool in unsafe pools {
            unsafe api.vkDestroyDescriptorPool(gpu.handle, pool, nil)
        }
    }

    /// The GPU has finished with every set.
    func reset() {
        for unsafe pool in unsafe pools {
            unsafe verify(
                api.vkResetDescriptorPool(gpu.handle, pool, 0), "vkResetDescriptorPool")
        }
        active = 0
    }

    @unsafe func allocate(_ layout: VkDescriptorSetLayout) -> VkDescriptorSet {
        while true {
            let isNew = unsafe active == pools.count
            if isNew { unsafe pools.append(makePool()) }
            var set: VkDescriptorSet?
            let result = unsafe withUnsafePointer(to: Optional(layout)) { layouts in
                var info = unsafe VkDescriptorSetAllocateInfo()
                unsafe info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO
                unsafe info.descriptorPool = pools[active]
                unsafe info.descriptorSetCount = 1
                unsafe info.pSetLayouts = layouts
                return unsafe api.vkAllocateDescriptorSets(gpu.handle, &info, &set)
            }
            if let set = unsafe set, result == VK_SUCCESS { return unsafe set }
            precondition(
                !isNew
                    && (result == VK_ERROR_OUT_OF_POOL_MEMORY
                        || result == VK_ERROR_FRAGMENTED_POOL),
                "vkAllocateDescriptorSets failed: \(result.rawValue)")
            active += 1
        }
    }

    private func makePool() -> VkDescriptorPool {
        let sizes = [
            VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER,
            VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE,
        ].map { VkDescriptorPoolSize(type: $0, descriptorCount: Self.descriptorsPerPool) }
        var pool: VkDescriptorPool?
        sizes.withUnsafeBufferPointer { sizes in
            var info = unsafe VkDescriptorPoolCreateInfo()
            unsafe info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO
            unsafe info.maxSets = Self.setsPerPool
            unsafe info.poolSizeCount = UInt32(sizes.count)
            unsafe info.pPoolSizes = sizes.baseAddress
            unsafe verify(
                api.vkCreateDescriptorPool(gpu.handle, &info, nil, &pool), "vkCreateDescriptorPool")
        }
        return unsafe pool!
    }

    private func verify(_ result: VkResult, _ operation: String) {
        precondition(result == VK_SUCCESS, "\(operation) failed: \(result.rawValue)")
    }
}
#endif
