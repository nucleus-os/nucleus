#if os(Linux) || os(Android) || os(Windows)
import Vulkan
import VulkanC

/// A successful lookup binds these functions to one owner. Callers still
/// serialize queue and pool access and retain the parent through each use.
@safe internal final class SwapchainCommands {
    let encoding: VK.EncodingCommands
    let vkDestroySwapchainKHR: PFN_vkDestroySwapchainKHR
    let vkGetSwapchainImagesKHR: PFN_vkGetSwapchainImagesKHR
    let vkGetFenceStatus: PFN_vkGetFenceStatus
    let vkCreateSwapchainKHR: PFN_vkCreateSwapchainKHR
    let vkAcquireNextImageKHR: PFN_vkAcquireNextImageKHR
    let vkResetFences: PFN_vkResetFences
    let vkQueuePresentKHR: PFN_vkQueuePresentKHR
    let vkQueueWaitIdle: PFN_vkQueueWaitIdle
    let vkReleaseSwapchainImagesKHR: PFN_vkReleaseSwapchainImagesKHR
    let vkWaitForFences: PFN_vkWaitForFences

    init?(_ table: VK.DeviceDispatch) {
        guard let encoding = VK.EncodingCommands(table) else { return nil }
        self.encoding = encoding
        guard let vkDestroySwapchainKHR = unsafe table.vkDestroySwapchainKHR else { return nil }
        unsafe self.vkDestroySwapchainKHR = vkDestroySwapchainKHR
        guard let vkGetSwapchainImagesKHR = unsafe table.vkGetSwapchainImagesKHR else { return nil }
        unsafe self.vkGetSwapchainImagesKHR = vkGetSwapchainImagesKHR
        guard let vkGetFenceStatus = unsafe table.vkGetFenceStatus else { return nil }
        unsafe self.vkGetFenceStatus = vkGetFenceStatus
        guard let vkCreateSwapchainKHR = unsafe table.vkCreateSwapchainKHR else { return nil }
        unsafe self.vkCreateSwapchainKHR = vkCreateSwapchainKHR
        guard let vkAcquireNextImageKHR = unsafe table.vkAcquireNextImageKHR else { return nil }
        unsafe self.vkAcquireNextImageKHR = vkAcquireNextImageKHR
        guard let vkResetFences = unsafe table.vkResetFences else { return nil }
        unsafe self.vkResetFences = vkResetFences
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

/// One borrowed image and the two objects this generation creates for it.
/// Dropping a partially constructed array releases exactly the successful
/// acquisitions. Only the swapchain destroys its images.
final class SwapchainImage {
    let shared: SharedImage
    let ready: VkOwned<VK.Semaphore>
    let completion: VkOwned<VK.Fence>
    private(set) var armed = false
    private var presentation: SwapchainAudit.Use?

    func arm(_ use: SwapchainAudit.Use?) {
        precondition(!armed)
        use?.finish(.image)
        use?.begin(.presentation)
        presentation = use
        armed = true
    }

    func retirePresentation() {
        precondition(armed)
        presentation?.finish(.presentation)
        presentation = nil
        armed = false
    }

    var presentationComplete: Bool {
        guard armed else { return true }
        let device = completion.device
        guard let status = unsafe device.dispatch.vkGetFenceStatus else { return false }
        return unsafe status(device.handle, completion.handle.raw) == VK_SUCCESS
    }

    private init?(_ shared: SharedImage, on device: VulkanDeviceLifetime) {
        guard let ready = device.createSemaphore(),
            let completion = device.createFence(signaled: true)
        else { return nil }
        self.shared = shared
        self.ready = ready
        self.completion = completion
    }

    /// The images `handles` of `swapchain`, which keeps them.
    @unsafe static func acquire(
        _ handles: [VkImage?], of swapchain: AnyObject, extent: VkExtent2D, format: VkFormat,
        on device: VulkanDeviceLifetime
    ) -> [SwapchainImage]? {
        guard unsafe !handles.isEmpty else { return nil }
        var images: [SwapchainImage] = []
        for unsafe handle in unsafe handles {
            guard let handle = unsafe handle else { return nil }
            let shared = unsafe SharedImage(
                VkBorrowed(VK.Image(handle), device: device), of: swapchain, width: extent.width,
                height: extent.height, format: format)
            guard let image = SwapchainImage(shared, on: device) else { return nil }
            images.append(image)
        }
        return images
    }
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
