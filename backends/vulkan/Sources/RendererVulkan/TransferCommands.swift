#if os(Linux)
import Vulkan
import VulkanC

/// A successful lookup binds these functions to one owner. Callers still
/// serialize queue and pool access and retain the parent through each use.
@safe internal final class TransferCommands {
    var vkResetFences: PFN_vkResetFences
    let vkGetFenceStatus: PFN_vkGetFenceStatus
    let vkWaitForFences: PFN_vkWaitForFences

    init?(_ table: VK.DeviceDispatch) {
        guard let vkResetFences = unsafe table.vkResetFences else { return nil }
        unsafe self.vkResetFences = vkResetFences
        guard let vkGetFenceStatus = unsafe table.vkGetFenceStatus else { return nil }
        unsafe self.vkGetFenceStatus = vkGetFenceStatus
        guard let vkWaitForFences = unsafe table.vkWaitForFences else { return nil }
        unsafe self.vkWaitForFences = vkWaitForFences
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
