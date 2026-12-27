import Vulkan
import VulkanC

/// The fixture has one in-flight recording. Only reuse its coherent vertex
/// allocation after the queue fence releases the previous read.
@safe final class ComparisonInstances {
    let buffer: VkOwned<VK.Buffer>
    private let memory: VkOwned<VK.DeviceMemory>
    private let mapped: UnsafeMutableRawPointer
    private let capacity: Int

    init(_ gpu: VulkanDeviceLifetime, capacity: Int) throws {
        self.capacity = capacity
        var info = unsafe VkBufferCreateInfo()
        unsafe info.size = UInt64(MemoryLayout<VulkanComposition.Instance>.stride * capacity)
        unsafe info.usage = VK_BUFFER_USAGE_VERTEX_BUFFER_BIT.rawValue
        guard let buffer = unsafe gpu.createBuffer(info: info) else {
            throw VulkanLaneTestFailure.requirement("instance buffer")
        }
        var req = VkMemoryRequirements()
        unsafe vkGetBufferMemoryRequirements(gpu.handle, buffer.handle.raw, &req)
        var properties = VkPhysicalDeviceMemoryProperties()
        unsafe vkGetPhysicalDeviceMemoryProperties(gpu.physicalDevice, &properties)
        let flags =
            VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT.rawValue
            | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT.rawValue
        let index = withUnsafeBytes(of: properties.memoryTypes) { bytes in
            let types = unsafe bytes.bindMemory(to: VkMemoryType.self)
            return (0..<Int(properties.memoryTypeCount)).first {
                unsafe req.memoryTypeBits & (1 << $0) != 0
                    && types[$0].propertyFlags & flags == flags
            }
        }
        var allocation = unsafe VkMemoryAllocateInfo()
        unsafe allocation.memoryTypeIndex = UInt32(
            try requireValue(index, "coherent instance memory"))
        unsafe allocation.allocationSize = req.size
        guard let memory = unsafe gpu.allocateMemory(info: allocation) else {
            throw VulkanLaneTestFailure.requirement("instance allocation")
        }
        try check(
            unsafe vkBindBufferMemory(gpu.handle, buffer.handle.raw, memory.handle.raw, 0),
            "bind instances")
        var ptr: UnsafeMutableRawPointer?
        try check(
            unsafe vkMapMemory(gpu.handle, memory.handle.raw, 0, req.size, 0, &ptr), "map instances"
        )
        unsafe mapped = try requireValue(ptr, "missing instance address")
        self.memory = consume memory
        self.buffer = consume buffer
    }

    deinit { unsafe vkUnmapMemory(memory.device.handle, memory.handle.raw) }

    func write(_ values: [VulkanComposition.Instance]) throws {
        try requireTrue(values.count <= capacity, "too many comparison instances")
        if values.isEmpty { return }
        values.withUnsafeBytes { bytes in
            unsafe mapped.copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
    }
}
