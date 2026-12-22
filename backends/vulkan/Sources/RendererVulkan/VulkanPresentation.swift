#if os(Linux) || os(Android) || os(Windows)
package import Vulkan
package import VulkanC
#if os(Windows)
import WinSDK
#endif

/// Borrow the resolved properties query and physical device only during
/// selection. The owner keeps the instance alive until the probe returns.
package typealias VulkanQueuePresentationProbe = (
    PFN_vkGetPhysicalDeviceProperties2, VkPhysicalDevice, UInt32
) -> Bool

/// The platform-specific evidence required while selecting the graphics queue.
@safe package enum VulkanPresentationQualification {
    case none
    case platformProbe(VulkanQueuePresentationProbe)
    case surface(VulkanSurface)
}

/// The native owner and instance both outlive the presentation surface.
@safe package final class VulkanSurface {
    let instance: VulkanInstanceLifetime
    let handle: VkSurfaceKHR
    /// Released after the `VkSurfaceKHR` is destroyed.
    private let nativeOwner: AnyObject
    private let destroy: PFN_vkDestroySurfaceKHR

    init(
        instance: VulkanInstanceLifetime, handle: VkSurfaceKHR, nativeOwner: AnyObject,
        destroy: @escaping PFN_vkDestroySurfaceKHR
    ) {
        unsafe self.destroy = destroy
        self.instance = instance
        unsafe self.handle = handle
        self.nativeOwner = nativeOwner
    }

    deinit {
        unsafe destroy(instance.handle, handle, nil)
    }
}

/// Instance-only bring-up. Android creates its real surface at this stage before
/// device selection; platforms with a pre-surface query finalize via a probe.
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
        #if os(Windows)
        // A program loads the loader at its first Vulkan call, which fails
        // the program where Windows has none.
        let loader = "vulkan-1.dll".withCString(encodedAs: UTF16.self) {
            unsafe LoadLibraryExW($0, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32))
        }
        guard unsafe loader != nil else { return nil }
        #endif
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
    /// owns; the surface retains it. Android creates its one surface before
    /// device selection; Windows creates one for each window, after it.
    package func createSurface(
        over nativeOwner: AnyObject,
        _ factory: (VkInstance, borrowing VK.InstanceDispatch) -> VkSurfaceKHR?
    ) -> VulkanSurface? {
        guard contract.presentation == .swapchain,
            let destroy = unsafe instance.dispatch.vkDestroySurfaceKHR,
            let handle = unsafe factory(instance.handle, instance.dispatch)
        else { return nil }
        return unsafe VulkanSurface(
            instance: instance, handle: handle, nativeOwner: nativeOwner, destroy: destroy)
    }

    #if os(Windows)
    /// Qualify each queue family by whether it presents to the windows of
    /// this process, which Windows answers before any window has a surface.
    package func win32Presentation() -> VulkanPresentationQualification? {
        guard
            let supports = unsafe instance.dispatch
                .vkGetPhysicalDeviceWin32PresentationSupportKHR
        else { return nil }
        return unsafe .platformProbe { _, device, family in
            unsafe supports(device, family) == VkBool32(VK_TRUE)
        }
    }
    #endif
}
#endif
