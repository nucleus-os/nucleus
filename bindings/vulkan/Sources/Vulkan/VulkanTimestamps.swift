#if os(Linux) || os(Android) || os(Windows)
internal import VulkanC

/// Times spans of the command buffers that one slot submits.
///
/// A submission resets the spans it times, in its own commands. Nothing else
/// may use them until it completes.
@safe package final class VulkanTimestamps {
    private let pool: VkOwned<VK.QueryPool>
    private let count: Int
    /// The nanoseconds in a tick, and the bits that count them.
    private let period: Double
    private let mask: UInt64
    private let vkCmdResetQueryPool: PFN_vkCmdResetQueryPool
    private let vkCmdWriteTimestamp: PFN_vkCmdWriteTimestamp
    private let vkGetQueryPoolResults: PFN_vkGetQueryPoolResults

    /// Room for `count` spans on `device`'s graphics queue. Nil where that has
    /// no clock.
    package init?(_ device: VulkanDeviceLifetime, spans count: Int) {
        let (instance, table) = (device.instance.dispatch, device.dispatch)
        guard let getProperties = unsafe instance.vkGetPhysicalDeviceProperties,
            let getFamilies = unsafe instance.vkGetPhysicalDeviceQueueFamilyProperties,
            let create = unsafe table.vkCreateQueryPool,
            let destroy = unsafe table.vkDestroyQueryPool,
            let reset = unsafe table.vkCmdResetQueryPool,
            let write = unsafe table.vkCmdWriteTimestamp,
            let getResults = unsafe table.vkGetQueryPoolResults
        else { return nil }
        var familyCount: UInt32 = 0
        unsafe getFamilies(device.physicalDevice, &familyCount, nil)
        var families = Array(repeating: VkQueueFamilyProperties(), count: Int(familyCount))
        unsafe getFamilies(device.physicalDevice, &familyCount, &families)
        guard device.graphicsQueueFamily < familyCount else { return nil }
        let bits = families[Int(device.graphicsQueueFamily)].timestampValidBits
        guard (1...64).contains(bits) else { return nil }
        var properties = VkPhysicalDeviceProperties()
        unsafe getProperties(device.physicalDevice, &properties)

        var info = unsafe VkQueryPoolCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO
        unsafe info.queryType = VK_QUERY_TYPE_TIMESTAMP
        unsafe info.queryCount = UInt32(count * 2)
        var made: VkQueryPool?
        guard unsafe create(device.handle, &info, nil, &made) == VK_SUCCESS,
            let made = unsafe made
        else { return nil }
        pool = unsafe VkOwned(adopting: VK.QueryPool(made), device: device) {
            unsafe destroy($0, $1.raw, nil)
        }
        self.count = count
        period = Double(properties.limits.timestampPeriod)
        mask = UInt64.max >> (64 - bits)
        unsafe vkCmdResetQueryPool = reset
        unsafe vkCmdWriteTimestamp = write
        unsafe vkGetQueryPoolResults = getResults
    }

    /// Ready the first `spans` to be timed. Only outside a render pass.
    package func reset(_ spans: Int, in buffer: VK.CommandBuffer) {
        precondition(spans <= count, "no room to time \(spans) spans")
        unsafe vkCmdResetQueryPool(buffer.raw, pool.handle.raw, 0, UInt32(spans * 2))
    }

    /// `span` begins once every earlier command on the queue has passed `stage`.
    package func begin(
        _ span: Int, after stage: VK.PipelineStageFlags, in buffer: VK.CommandBuffer
    ) { write(span * 2, stage, buffer) }

    /// `span` ends once every earlier command on the queue has passed `stage`.
    package func end(
        _ span: Int, after stage: VK.PipelineStageFlags, in buffer: VK.CommandBuffer
    ) { write(span * 2 + 1, stage, buffer) }

    private func write(
        _ index: Int, _ stage: VK.PipelineStageFlags, _ buffer: VK.CommandBuffer
    ) {
        precondition(index < count * 2, "no room to time another span")
        unsafe vkCmdWriteTimestamp(
            // Windows imports the bits as signed.
            buffer.raw, VkPipelineStageFlagBits(rawValue: .init(stage.rawValue)),
            pool.handle.raw, UInt32(index))
    }

    /// The nanoseconds each of the first `spans` took. Nil while the device has
    /// yet to finish one: this never waits.
    package func elapsed(_ spans: Int) -> [UInt64]? {
        precondition(spans <= count, "no room to time \(spans) spans")
        guard spans > 0 else { return [] }
        let stride = MemoryLayout<UInt64>.stride
        var stamps = [UInt64](repeating: 0, count: spans * 2)
        let result = unsafe vkGetQueryPoolResults(
            pool.device.handle, pool.handle.raw, 0, UInt32(stamps.count),
            stamps.count * stride, &stamps, UInt64(stride),
            VK.bits(VK_QUERY_RESULT_64_BIT))
        guard result == VK_SUCCESS else { return nil }
        return (0..<spans).map {
            let ticks = (stamps[$0 * 2 + 1] &- stamps[$0 * 2]) & mask
            return UInt64((Double(ticks) * period).rounded())
        }
    }
}
#endif
