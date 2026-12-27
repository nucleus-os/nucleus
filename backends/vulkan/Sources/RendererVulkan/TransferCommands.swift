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
#endif
