// extensions and modern features Nucleus requires. Device creation fails closed
// when a required feature is absent (no silent fallback).

#if os(Linux) || os(Android)
import Vulkan
import VulkanC

package enum VkRequirements {
    /// The integration declares its device requirements before bootstrap.
    package enum PresentationMode: Sendable, Equatable, CaseIterable {
        case dmaBuf
        case androidSwapchain
        case headless
    }

    enum Feature: String, CaseIterable, Sendable {
        case timelineSemaphore, synchronization2, samplerYcbcrConversion, swapchainMaintenance1
    }

    /// The complete, non-negotiable Vulkan contract for one presentation
    /// architecture. A physical device is selectable only when every extension,
    /// feature, entry point, API-version, and queue requirement is satisfied.
    package struct Contract: Sendable {
        package let presentation: PresentationMode
        package let minimumApiVersion: VkVersion
        package let instanceExtensions: [String]
        package private(set) var deviceExtensions: [String]

        /// Keep optional extensions identical for device creation and Graphite.
        func enabling(_ extensions: [String]) -> Self {
            var selected = self
            selected.deviceExtensions += extensions
            return selected
        }
        package let requiredInstanceEntryPoints: [String]
        package let requiredDeviceEntryPoints: [String]
        let requested: Set<Feature>

        package var requiresTimelineSemaphore: Bool { requested.contains(.timelineSemaphore) }
        package var requiresSynchronization2: Bool { requested.contains(.synchronization2) }
        package var requiresSamplerYcbcrConversion: Bool {
            requested.contains(.samplerYcbcrConversion)
        }
        package var requiresSwapchainMaintenance1: Bool {
            requested.contains(.swapchainMaintenance1)
        }
    }

    package static func contract(for mode: PresentationMode) -> Contract {
        let presentationEntryPoints: [String]
        switch mode {
        case .androidSwapchain:
            presentationEntryPoints = [
                "vkAcquireNextImageKHR", "vkCreateSwapchainKHR", "vkDestroySwapchainKHR",
                "vkGetSwapchainImagesKHR", "vkQueuePresentKHR", "vkReleaseSwapchainImagesKHR",
            ]
        case .dmaBuf:
            // Importing client and scanout buffers, and exporting render
            // targets another process samples.
            presentationEntryPoints = [
                "vkGetImageDrmFormatModifierPropertiesEXT", "vkGetImageSubresourceLayout",
                "vkGetMemoryFdKHR", "vkGetMemoryFdPropertiesKHR", "vkGetSemaphoreFdKHR",
                "vkImportSemaphoreFdKHR",
            ]
        case .headless:
            presentationEntryPoints = []
        }
        let commonDeviceEntryPoints = [
            "vkAllocateCommandBuffers", "vkAllocateMemory", "vkBeginCommandBuffer",
            "vkBindImageMemory", "vkBindImageMemory2", "vkCmdCopyImage", "vkCmdPipelineBarrier",
            "vkCreateBuffer", "vkCreateCommandPool", "vkCreateDescriptorPool",
            "vkCreateFence", "vkCreateImage", "vkCreateImageView",
            "vkCreatePipelineLayout", "vkCreateSemaphore", "vkDestroyBuffer",
            "vkDestroyCommandPool", "vkDestroyDescriptorPool", "vkDestroyDevice",
            "vkDestroyFence", "vkDestroyImage", "vkDestroyImageView",
            "vkDestroyPipelineLayout", "vkDestroySemaphore", "vkEndCommandBuffer", "vkFreeMemory",
            "vkGetDeviceQueue",
            "vkGetFenceStatus", "vkGetImageMemoryRequirements",
            "vkGetImageMemoryRequirements2", "vkQueueSubmit", "vkQueueWaitIdle",
            "vkResetCommandPool", "vkResetFences", "vkWaitForFences",
        ]
        let commonInstanceEntryPoints = [
            "vkCreateDevice", "vkDestroyInstance", "vkEnumerateDeviceExtensionProperties",
            "vkEnumeratePhysicalDevices", "vkGetDeviceProcAddr", "vkGetPhysicalDeviceFeatures2",
            "vkGetPhysicalDeviceFormatProperties2", "vkGetPhysicalDeviceMemoryProperties",
            "vkGetPhysicalDeviceProperties",
            "vkGetPhysicalDeviceQueueFamilyProperties",
        ]
        let wsiInstanceEntryPoints = [
            "vkDestroySurfaceKHR", "vkGetPhysicalDeviceSurfaceCapabilitiesKHR",
            "vkGetPhysicalDeviceSurfaceFormatsKHR", "vkGetPhysicalDeviceSurfaceSupportKHR",
        ]
        let requiresWSI = mode == .androidSwapchain
        return Contract(
            presentation: mode,
            minimumApiVersion: minimumApiVersion,
            instanceExtensions: instanceExtensions(for: mode),
            deviceExtensions: deviceExtensions(for: mode),
            requiredInstanceEntryPoints: commonInstanceEntryPoints
                + (requiresWSI ? wsiInstanceEntryPoints : [])
                + (requiresWSI ? ["vkCreateAndroidSurfaceKHR"] : []),
            requiredDeviceEntryPoints: commonDeviceEntryPoints + presentationEntryPoints,
            requested: requiresWSI
                ? [.timelineSemaphore, .samplerYcbcrConversion, .swapchainMaintenance1]
                : [.timelineSemaphore, .samplerYcbcrConversion])
    }

    /// Instance extensions required to create the Nucleus instance.
    package static func instanceExtensions(for mode: PresentationMode)
        -> [String]
    {
        let core = [VK.Ext.khrGetPhysicalDeviceProperties2]
        switch mode {
        case .dmaBuf:
            return core + [
                VK.Ext.khrExternalMemoryCapabilities, VK.Ext.khrExternalSemaphoreCapabilities,
            ]
        case .androidSwapchain:
            return core + [
                VK.Ext.khrSurface, VK.Ext.khrGetSurfaceCapabilities2,
                VK.Ext.khrSurfaceMaintenance1, VK.Ext.khrAndroidSurface,
            ]
        case .headless:
            return core
        }
    }

    /// Device extensions required for presentation + GPU resource sharing.
    package static func deviceExtensions(for mode: PresentationMode) -> [String] {
        let core: [String] = [
            VK.Ext.khrTimelineSemaphore,
            VK.Ext.khrGetMemoryRequirements2,
            VK.Ext.khrSamplerYcbcrConversion,
            VK.Ext.khrBindMemory2,
            VK.Ext.khrMaintenance1,
            VK.Ext.khrMaintenance3,
        ]
        switch mode {
        case .androidSwapchain:
            return [VK.Ext.khrSwapchain, VK.Ext.khrSwapchainMaintenance1] + core
        case .dmaBuf:
            return [
                VK.Ext.khrExternalMemoryFd,
                VK.Ext.extExternalMemoryDmaBuf,
                VK.Ext.extImageDrmFormatModifier,
                VK.Ext.extPhysicalDeviceDrm,
                VK.Ext.khrExternalSemaphoreFd,
                VK.Ext.extQueueFamilyForeign,
            ] + core
        case .headless:
            return core
        }
    }

    /// The minimum core feature level the device must advertise.
    package static let minimumApiVersion = VkVersion(major: 1, minor: 4)

}

/// A packed Vulkan API version (`VK_MAKE_API_VERSION`). Stored as the raw u32 the
/// API uses; `major`/`minor`/`patch` decode the bitfields.
package struct VkVersion: Equatable, Comparable, Sendable {
    package var raw: UInt32
    package init(raw: UInt32) { self.raw = raw }
    package init(variant: UInt32 = 0, major: UInt32, minor: UInt32, patch: UInt32 = 0) {
        self.raw = (variant << 29) | (major << 22) | (minor << 12) | patch
    }
    package var major: UInt32 { (raw >> 22) & 0x7F }
    package var minor: UInt32 { (raw >> 12) & 0x3FF }
    package var patch: UInt32 { raw & 0xFFF }
    package static func < (a: VkVersion, b: VkVersion) -> Bool { a.raw < b.raw }
}
#endif
