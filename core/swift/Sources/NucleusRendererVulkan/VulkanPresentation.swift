#if os(Linux) || os(Android)
import Vulkan
package import VulkanC

/// Opaque, non-owning Vulkan tokens passed across the renderer's platform-host
/// boundary. The unchecked sendability covers only immutable pointer bits:
/// construction and dereference remain platform SPI operations, and the
/// originating `VulkanBootstrap`/`VulkanSurface` lifetime must encompass every
/// use. No mutable Vulkan state is accessed through these values directly.
@safe package struct VulkanInstanceHandle: @unchecked Sendable {
    private let raw: UnsafeRawPointer
    package init(_ value: VkInstance) {
        unsafe raw = UnsafeRawPointer(value)
    }
    package var vkInstance: VkInstance {
        unsafe OpaquePointer(raw)
    }
}

@safe package struct VulkanPhysicalDeviceHandle: @unchecked Sendable {
    private let raw: UnsafeRawPointer
    package init(_ value: VkPhysicalDevice) {
        unsafe raw = UnsafeRawPointer(value)
    }
    package var vkPhysicalDevice: VkPhysicalDevice {
        unsafe OpaquePointer(raw)
    }
}

@safe package struct VulkanSurfaceHandle: @unchecked Sendable {
    private let raw: UnsafeRawPointer
    package init(_ value: VkSurfaceKHR) {
        unsafe raw = UnsafeRawPointer(value)
    }
    package var vkSurface: VkSurfaceKHR {
        unsafe OpaquePointer(raw)
    }
}

package typealias VulkanSurfaceFactory = (VulkanInstanceHandle) -> VulkanSurfaceHandle?
package typealias VulkanQueuePresentationProbe = (
    VulkanInstanceHandle, VulkanPhysicalDeviceHandle, UInt32
) -> Bool

/// The platform-specific evidence required while selecting the graphics queue.
package enum VulkanPresentationQualification {
    case none
    case platformProbe(VulkanQueuePresentationProbe)
    case surface(VulkanSurface)
}

/// Owns one platform `VkSurfaceKHR`, created through the same factory path on
/// every WSI platform. It retains the instance it was created on and the
/// platform object its native surface belongs to, such as a Wayland surface
/// or an Android window, and both outlive it.
@MainActor
@safe package final class VulkanSurface {
    let instance: VulkanInstanceLifetime
    let handle: VkSurfaceKHR
    /// Released after the `VkSurfaceKHR` is destroyed.
    private let nativeOwner: AnyObject

    init(instance: VulkanInstanceLifetime, handle: VkSurfaceKHR, nativeOwner: AnyObject) {
        self.instance = instance
        unsafe self.handle = handle
        self.nativeOwner = nativeOwner
    }

    isolated deinit {
        unsafe instance.dispatch.vkDestroySurfaceKHR?(instance.handle, handle, nil)
    }
}

/// Instance-only bring-up. Android creates its real surface at this stage before
/// device selection; platforms with a pre-surface query finalize via a probe.
@MainActor
package final class VulkanBootstrap {
    let contract: VkRequirements.Contract
    let instance: VulkanInstanceLifetime
    /// Where the device's Graphite contexts keep their pipeline cache across
    /// runs; nil keeps none.
    let pipelineCache: VulkanPipelineCache?
    var finalized = false

    private init(
        contract: VkRequirements.Contract, instance: VulkanInstanceLifetime,
        pipelineCache: VulkanPipelineCache?
    ) {
        self.contract = contract
        self.instance = instance
        self.pipelineCache = pipelineCache
    }

    /// Create the Vulkan instance. `pipelineCache` is where the renderer
    /// keeps compiled pipelines between runs; nil keeps them only for the
    /// process's lifetime.
    package static func create(
        applicationName: String,
        pipelineCache: VulkanPipelineCache?,
        presentation: VkRequirements.PresentationMode,
        enableValidation: Bool = false
    ) -> VulkanBootstrap? {
        let contract = VkRequirements.contract(for: presentation)
        guard
            let instance = unsafe VulkanInstanceLifetime.create(
                base: VK.loadBaseDispatch(), applicationName: applicationName,
                contract: contract, enableValidation: enableValidation
            )
        else { return nil }
        return VulkanBootstrap(contract: contract, instance: instance, pipelineCache: pipelineCache)
    }

    /// Create a platform `VkSurfaceKHR` over the native surface `nativeOwner`
    /// owns; the surface retains it.
    package func createSurface(
        over nativeOwner: AnyObject, _ factory: VulkanSurfaceFactory
    ) -> VulkanSurface? {
        guard !finalized, contract.presentation == .androidSwapchain,
            let token = unsafe factory(VulkanInstanceHandle(instance.handle))
        else { return nil }
        return unsafe VulkanSurface(
            instance: instance, handle: token.vkSurface, nativeOwner: nativeOwner)
    }
}
#endif
