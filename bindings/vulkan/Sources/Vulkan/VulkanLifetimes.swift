// Retained owners for the two Vulkan parents. Every object created from an
// instance or device retains the lifetime of its parent, so the parent is
// destroyed only after the last child: no order of releases can reach a
// destroyed parent.

#if os(Linux) || os(Android) || os(Windows)
import Synchronization
package import VulkanC

/// Owns one `VkInstance` and destroys it when the last object built on it,
/// a device or a surface, releases it.
///
/// Its fields never change, so it may be released from any thread.
@safe package final class VulkanInstanceLifetime: @unchecked Sendable {
    package let handle: VkInstance
    package let dispatch: VK.InstanceDispatch
    /// What the Khronos validation layer reported; nil when the instance runs
    /// without it.
    package let validation: VulkanValidationReport?
    private let destroy: PFN_vkDestroyInstance
    private let messenger: (VkDebugUtilsMessengerEXT, PFN_vkDestroyDebugUtilsMessengerEXT)?

    /// Takes ownership of `handle`, created with entry points `dispatch`
    /// resolves, and of `messenger`, which reports to `validation`.
    @unsafe package init(
        adopting handle: VkInstance, dispatch: VK.InstanceDispatch,
        destroy: @escaping PFN_vkDestroyInstance, validation: VulkanValidationReport? = nil,
        messenger: (VkDebugUtilsMessengerEXT, PFN_vkDestroyDebugUtilsMessengerEXT)? = nil
    ) {
        unsafe self.handle = handle
        self.dispatch = dispatch
        self.validation = validation
        unsafe self.destroy = destroy
        unsafe self.messenger = messenger
    }

    deinit {
        if let messenger = unsafe messenger {
            unsafe messenger.1(handle, messenger.0, nil)
        }
        unsafe destroy(handle, nil)
    }
}

/// Counts what the Khronos validation layer reports for one instance and
/// hands each message to a sink. The layer may report from any thread.
@safe package final class VulkanValidationReport: Sendable {
    /// One validation message's severity.
    package enum Severity: Sendable { case warning, error }

    private let errors = Atomic<Int>(0)
    private let warnings = Atomic<Int>(0)
    private let sink: @Sendable (Severity, String) -> Void

    package init(sink: @escaping @Sendable (Severity, String) -> Void) {
        self.sink = sink
    }

    /// Errors reported so far.
    package var errorCount: Int { errors.load(ordering: .acquiring) }
    /// Warnings reported so far.
    package var warningCount: Int { warnings.load(ordering: .acquiring) }

    package func record(_ severity: Severity, _ message: String) {
        switch severity {
        case .error: errors.add(1, ordering: .releasing)
        case .warning: warnings.add(1, ordering: .releasing)
        }
        sink(severity, message)
    }

    /// Messenger create info whose callback records the layer's warnings and
    /// errors to this report, which must outlive the messenger.
    package var messengerCreateInfo: VkDebugUtilsMessengerCreateInfoEXT {
        var info = unsafe VkDebugUtilsMessengerCreateInfoEXT()
        unsafe info.sType = VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT
        unsafe info.messageSeverity =
            VK.bits(VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT)
            | VK.bits(VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT)
        // The layer's own findings; the loader's general messages about the
        // drivers it scans are not validation results.
        unsafe info.messageType =
            VK.bits(VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT)
            | VK.bits(VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT)
        unsafe info.pfnUserCallback = { severity, _, data, user in
            guard let user = unsafe user else { return 0 }
            let report = unsafe Unmanaged<VulkanValidationReport>.fromOpaque(user)
                .takeUnretainedValue()
            let message = unsafe data?.pointee.pMessage.map { unsafe String(cString: $0) } ?? ""
            let isError =
                severity.rawValue & VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT.rawValue != 0
            report.record(isError ? .error : .warning, message)
            return 0
        }
        unsafe info.pUserData = Unmanaged.passUnretained(self).toOpaque()
        return unsafe info
    }
}

/// Identity survives teardown without keeping the Vulkan device alive. Even
/// if the driver recycles a pointer, a replacement gets a distinct identity.
package final class VulkanDeviceGeneration: Sendable {
    fileprivate init() {}
}

/// Owns one `VkDevice` and its graphics queue, and retains the instance the
/// device was created on.
///
/// Every device child retains it: `VkOwned`, imported images and semaphores,
/// swapchains, and Graphite's context. The submitting owner drains work
/// before dropping submitted uses. The last child can disappear on another
/// thread and has no authority to synchronize a queue.
@safe package final class VulkanDeviceLifetime: @unchecked Sendable {
    package let generation = VulkanDeviceGeneration()
    package let instance: VulkanInstanceLifetime
    package let physicalDevice: VkPhysicalDevice
    package let handle: VkDevice
    package let dispatch: VK.DeviceDispatch
    /// The queue every submission and present uses, borrowed from the device.
    package let graphicsQueue: VK.Queue
    package let graphicsQueueFamily: UInt32
    private let destroy: PFN_vkDestroyDevice
    private let lost = Atomic(false)

    /// Whether the device's owner found it lost. Any thread reads it, and it
    /// never reverts.
    package var isLost: Bool { lost.load(ordering: .acquiring) }

    /// Record that the device is lost, for whoever holds one of its children.
    package func markLost() { lost.store(true, ordering: .releasing) }

    /// Takes ownership of `handle`, created on `physicalDevice` of `instance`
    /// with `graphicsQueue` in `graphicsQueueFamily`.
    @unsafe package init(
        adopting handle: VkDevice, dispatch: VK.DeviceDispatch,
        destroy: @escaping PFN_vkDestroyDevice,
        instance: VulkanInstanceLifetime, physicalDevice: VkPhysicalDevice,
        graphicsQueue: VkQueue, graphicsQueueFamily: UInt32
    ) {
        unsafe self.destroy = destroy
        self.instance = instance
        unsafe self.physicalDevice = physicalDevice
        unsafe self.handle = handle
        self.dispatch = dispatch
        unsafe self.graphicsQueue = VK.Queue(graphicsQueue)
        self.graphicsQueueFamily = graphicsQueueFamily
    }

    deinit {
        unsafe destroy(handle, nil)
    }
}
#endif
