#if os(Linux)
import Vulkan
import VulkanC

/// A successful lookup binds these functions to one owner. Callers still
/// serialize queue and pool access and retain the parent through each use.
@safe internal final class TransferCommands {
    let vkResetFences: PFN_vkResetFences
    let vkBeginCommandBuffer: PFN_vkBeginCommandBuffer
    let vkEndCommandBuffer: PFN_vkEndCommandBuffer
    let vkCmdPipelineBarrier: PFN_vkCmdPipelineBarrier
    let vkQueueSubmit: PFN_vkQueueSubmit
    let vkGetFenceStatus: PFN_vkGetFenceStatus
    let vkWaitForFences: PFN_vkWaitForFences
    let vkDestroyCommandPool: PFN_vkDestroyCommandPool
    let vkDestroyFence: PFN_vkDestroyFence

    init?(_ table: VK.DeviceDispatch) {
        guard let vkResetFences = unsafe table.vkResetFences else { return nil }
        unsafe self.vkResetFences = vkResetFences
        guard let vkBeginCommandBuffer = unsafe table.vkBeginCommandBuffer else { return nil }
        unsafe self.vkBeginCommandBuffer = vkBeginCommandBuffer
        guard let vkEndCommandBuffer = unsafe table.vkEndCommandBuffer else { return nil }
        unsafe self.vkEndCommandBuffer = vkEndCommandBuffer
        guard let vkCmdPipelineBarrier = unsafe table.vkCmdPipelineBarrier else { return nil }
        unsafe self.vkCmdPipelineBarrier = vkCmdPipelineBarrier
        guard let vkQueueSubmit = unsafe table.vkQueueSubmit else { return nil }
        unsafe self.vkQueueSubmit = vkQueueSubmit
        guard let vkGetFenceStatus = unsafe table.vkGetFenceStatus else { return nil }
        unsafe self.vkGetFenceStatus = vkGetFenceStatus
        guard let vkWaitForFences = unsafe table.vkWaitForFences else { return nil }
        unsafe self.vkWaitForFences = vkWaitForFences
        guard let vkDestroyCommandPool = unsafe table.vkDestroyCommandPool else { return nil }
        unsafe self.vkDestroyCommandPool = vkDestroyCommandPool
        guard let vkDestroyFence = unsafe table.vkDestroyFence else { return nil }
        unsafe self.vkDestroyFence = vkDestroyFence
    }
}

/// A successful lookup binds these functions to one owner. Callers still
/// serialize queue and pool access and retain the parent through each use.
@safe internal final class TimestampCommands {
    let vkDestroyQueryPool: PFN_vkDestroyQueryPool
    let vkCmdResetQueryPool: PFN_vkCmdResetQueryPool
    let vkCmdWriteTimestamp: PFN_vkCmdWriteTimestamp
    let vkGetQueryPoolResults: PFN_vkGetQueryPoolResults

    init?(_ table: VK.DeviceDispatch) {
        guard let vkDestroyQueryPool = unsafe table.vkDestroyQueryPool else { return nil }
        unsafe self.vkDestroyQueryPool = vkDestroyQueryPool
        guard let vkCmdResetQueryPool = unsafe table.vkCmdResetQueryPool else { return nil }
        unsafe self.vkCmdResetQueryPool = vkCmdResetQueryPool
        guard let vkCmdWriteTimestamp = unsafe table.vkCmdWriteTimestamp else { return nil }
        unsafe self.vkCmdWriteTimestamp = vkCmdWriteTimestamp
        guard let vkGetQueryPoolResults = unsafe table.vkGetQueryPoolResults else { return nil }
        unsafe self.vkGetQueryPoolResults = vkGetQueryPoolResults
    }
}
#endif
