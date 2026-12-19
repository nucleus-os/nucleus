#if os(Linux) || os(Android)
import Vulkan
import VulkanC

/// A successful lookup binds these functions to one owner. Callers still
/// serialize queue and pool access and retain the parent through each use.
@safe internal final class SwapchainCommands {
    let vkDestroySemaphore: PFN_vkDestroySemaphore
    let vkDestroyFence: PFN_vkDestroyFence
    let vkDestroySwapchainKHR: PFN_vkDestroySwapchainKHR
    let vkGetSwapchainImagesKHR: PFN_vkGetSwapchainImagesKHR
    let vkCreateSemaphore: PFN_vkCreateSemaphore
    let vkCreateFence: PFN_vkCreateFence
    let vkGetFenceStatus: PFN_vkGetFenceStatus
    let vkCreateSwapchainKHR: PFN_vkCreateSwapchainKHR
    let vkAcquireNextImageKHR: PFN_vkAcquireNextImageKHR
    let vkResetFences: PFN_vkResetFences
    let vkQueueSubmit: PFN_vkQueueSubmit
    let vkQueuePresentKHR: PFN_vkQueuePresentKHR
    let vkQueueWaitIdle: PFN_vkQueueWaitIdle
    let vkReleaseSwapchainImagesKHR: PFN_vkReleaseSwapchainImagesKHR
    let vkWaitForFences: PFN_vkWaitForFences

    init?(_ table: VK.DeviceDispatch) {
        guard let vkDestroySemaphore = unsafe table.vkDestroySemaphore else { return nil }
        unsafe self.vkDestroySemaphore = vkDestroySemaphore
        guard let vkDestroyFence = unsafe table.vkDestroyFence else { return nil }
        unsafe self.vkDestroyFence = vkDestroyFence
        guard let vkDestroySwapchainKHR = unsafe table.vkDestroySwapchainKHR else { return nil }
        unsafe self.vkDestroySwapchainKHR = vkDestroySwapchainKHR
        guard let vkGetSwapchainImagesKHR = unsafe table.vkGetSwapchainImagesKHR else { return nil }
        unsafe self.vkGetSwapchainImagesKHR = vkGetSwapchainImagesKHR
        guard let vkCreateSemaphore = unsafe table.vkCreateSemaphore else { return nil }
        unsafe self.vkCreateSemaphore = vkCreateSemaphore
        guard let vkCreateFence = unsafe table.vkCreateFence else { return nil }
        unsafe self.vkCreateFence = vkCreateFence
        guard let vkGetFenceStatus = unsafe table.vkGetFenceStatus else { return nil }
        unsafe self.vkGetFenceStatus = vkGetFenceStatus
        guard let vkCreateSwapchainKHR = unsafe table.vkCreateSwapchainKHR else { return nil }
        unsafe self.vkCreateSwapchainKHR = vkCreateSwapchainKHR
        guard let vkAcquireNextImageKHR = unsafe table.vkAcquireNextImageKHR else { return nil }
        unsafe self.vkAcquireNextImageKHR = vkAcquireNextImageKHR
        guard let vkResetFences = unsafe table.vkResetFences else { return nil }
        unsafe self.vkResetFences = vkResetFences
        guard let vkQueueSubmit = unsafe table.vkQueueSubmit else { return nil }
        unsafe self.vkQueueSubmit = vkQueueSubmit
        guard let vkQueuePresentKHR = unsafe table.vkQueuePresentKHR else { return nil }
        unsafe self.vkQueuePresentKHR = vkQueuePresentKHR
        guard let vkQueueWaitIdle = unsafe table.vkQueueWaitIdle else { return nil }
        unsafe self.vkQueueWaitIdle = vkQueueWaitIdle
        guard let vkReleaseSwapchainImagesKHR = unsafe table.vkReleaseSwapchainImagesKHR else {
            return nil
        }
        unsafe self.vkReleaseSwapchainImagesKHR = vkReleaseSwapchainImagesKHR
        guard let vkWaitForFences = unsafe table.vkWaitForFences else { return nil }
        unsafe self.vkWaitForFences = vkWaitForFences
    }
}

/// A successful lookup binds these functions to one owner. Callers still
/// serialize queue and pool access and retain the parent through each use.
@safe internal final class PresentTimingCommands {
    let vkGetSwapchainTimeDomainPropertiesEXT: PFN_vkGetSwapchainTimeDomainPropertiesEXT
    let vkGetCalibratedTimestampsKHR: PFN_vkGetCalibratedTimestampsKHR

    init?(_ table: VK.DeviceDispatch) {
        guard
            let vkGetSwapchainTimeDomainPropertiesEXT =
                unsafe table.vkGetSwapchainTimeDomainPropertiesEXT
        else { return nil }
        unsafe self.vkGetSwapchainTimeDomainPropertiesEXT = vkGetSwapchainTimeDomainPropertiesEXT
        guard let vkGetCalibratedTimestampsKHR = unsafe table.vkGetCalibratedTimestampsKHR else {
            return nil
        }
        unsafe self.vkGetCalibratedTimestampsKHR = vkGetCalibratedTimestampsKHR
    }
}

/// The first present resets a signaled fence before arming it.
@unsafe func presentFence(on device: VkDevice, create: PFN_vkCreateFence, result: inout VkFence?)
    -> VkResult
{
    var info = unsafe VkFenceCreateInfo()
    unsafe info.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO
    unsafe info.flags = VK_FENCE_CREATE_SIGNALED_BIT.rawValue
    return unsafe create(device, &info, nil, &result)
}

/// Acquisition can return a usable image even when the swapchain is suboptimal.
enum SwapchainAcquisition: Equatable {
    case acquired, retry, recreate, failed(Int32)

    init(_ result: VkResult) {
        switch result {
        case VK_SUCCESS, VK_SUBOPTIMAL_KHR: self = .acquired
        case VK_TIMEOUT, VK_NOT_READY: self = .retry
        case VK_ERROR_OUT_OF_DATE_KHR: self = .recreate
        default: self = .failed(result.rawValue)
        }
    }
}

enum SwapchainPresentation: Equatable {
    case posted, suboptimal, outOfDate, failed(Int32)

    init(_ result: VkResult) {
        switch result {
        case VK_SUCCESS: self = .posted
        case VK_SUBOPTIMAL_KHR: self = .suboptimal
        case VK_ERROR_OUT_OF_DATE_KHR: self = .outOfDate
        default: self = .failed(result.rawValue)
        }
    }
}
/// Both arrays use the same input capacity and output count. Throw away
/// partial pairs before retrying. Only copied values leave the buffer scopes.
@unsafe func presentTimeDomains(
    _ query: (UnsafeMutablePointer<VkSwapchainTimeDomainPropertiesEXT>) -> VkResult
) throws(VkEnumerationError) -> [(domain: VkTimeDomainKHR, id: UInt64)] {
    let command = VK.DeviceDispatch.Command.vkGetSwapchainTimeDomainPropertiesEXT.rawValue
    while true {
        var properties = unsafe VkSwapchainTimeDomainPropertiesEXT()
        unsafe properties.sType = VK_STRUCTURE_TYPE_SWAPCHAIN_TIME_DOMAIN_PROPERTIES_EXT
        let first = unsafe query(&properties)
        if first == VK_INCOMPLETE { continue }
        guard first == VK_SUCCESS else { throw .driver(command: command, result: first.rawValue) }
        let capacity = unsafe properties.timeDomainCount
        guard capacity > 0 else { return [] }
        var domains = [VkTimeDomainKHR](
            repeating: VkTimeDomainKHR(rawValue: 0), count: Int(capacity))
        var ids = [UInt64](repeating: 0, count: Int(capacity))
        let result = domains.withUnsafeMutableBufferPointer { domainBuffer in
            ids.withUnsafeMutableBufferPointer { idBuffer in
                unsafe properties.pTimeDomains = domainBuffer.baseAddress
                unsafe properties.pTimeDomainIds = idBuffer.baseAddress
                defer {
                    unsafe properties.pTimeDomains = nil
                    unsafe properties.pTimeDomainIds = nil
                }
                return unsafe query(&properties)
            }
        }
        if result == VK_INCOMPLETE { continue }
        guard result == VK_SUCCESS else { throw .driver(command: command, result: result.rawValue) }
        let written = unsafe properties.timeDomainCount
        guard written <= capacity else {
            throw .invalidCount(command: command, capacity: capacity, returned: written)
        }
        return (0..<Int(written)).map { (domains[$0], ids[$0]) }
    }
}
#endif
