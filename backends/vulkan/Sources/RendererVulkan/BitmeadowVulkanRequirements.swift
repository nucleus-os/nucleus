// extensions and modern features Bitmeadow requires. Device creation fails closed
// when a required feature is absent (no silent fallback).

#if os(Linux) || os(Android) || os(Windows)
import Vulkan
import VulkanC

package enum VkRequirements {
    /// The integration declares its device requirements before bootstrap.
    package enum PresentationMode: Sendable, Equatable, CaseIterable {
        case dmaBuf
        /// A swapchain over a native window: an Android `ANativeWindow` or
        /// a Win32 `HWND`.
        case swapchain
        case headless
    }

    enum Feature: String, CaseIterable, Sendable {
        case timelineSemaphore, synchronization2, dynamicRendering, samplerYcbcrConversion
        case swapchainMaintenance1
    }

    /// The complete, non-negotiable Vulkan contract for one presentation
    /// architecture. A physical device is selectable only when every extension,
    /// feature, entry point, API-version, and queue requirement is satisfied.
    package struct Contract: Sendable {
        package let presentation: PresentationMode
        package let minimumApiVersion: VkVersion
        /// The version to use a device through: the minimum until one is
        /// selected, then the newest that it and Bitmeadow both know.
        package private(set) var apiVersion: VkVersion
        package let instanceExtensions: [String]
        package private(set) var deviceExtensions: [String]

        /// All three extensions and all feature bits must be available
        /// before any timing commands can be resolved.
        private static let timing = [
            VK.Ext.extPresentTiming, VK.Ext.khrPresentId2, VK.Ext.khrCalibratedTimestamps,
        ]

        var presentsAtAbsoluteTime: Bool { deviceExtensions.contains(VK.Ext.extPresentTiming) }

        func selectingTiming(available: Set<String>, supported: () -> Bool) -> Self {
            guard requiresSwapchainMaintenance1, !presentsAtAbsoluteTime,
                Self.timing.allSatisfy(available.contains), supported()
            else { return self }
            var selected = self
            selected.deviceExtensions += Self.timing
            selected.deviceCommands += [
                .vkGetSwapchainTimeDomainPropertiesEXT, .vkGetCalibratedTimestampsKHR,
            ]
            return selected
        }

        func selectingVersion(of device: VkVersion) -> Self {
            var selected = self
            selected.apiVersion = min(
                VkRequirements.newestApiVersion,
                VkVersion(major: device.major, minor: device.minor))
            return selected
        }

        /// What imports an image an application drew. The window shows no
        /// such image where they are absent.
        #if os(Windows)
        private static let lentImages = [
            VK.Ext.khrExternalMemoryWin32, VK.Ext.khrExternalSemaphoreWin32,
        ]
        private static let lentImageCommands: [VK.DeviceDispatch.Command] = [
            .vkImportSemaphoreWin32HandleKHR
        ]
        #elseif os(Android)
        private static let lentImages = [
            VK.Ext.androidExternalMemoryAndroidHardwareBuffer, VK.Ext.extQueueFamilyForeign,
            VK.Ext.khrExternalSemaphoreFd,
        ]
        private static let lentImageCommands: [VK.DeviceDispatch.Command] = [
            .vkGetAndroidHardwareBufferPropertiesANDROID, .vkImportSemaphoreFdKHR,
        ]
        #else
        private static let lentImages: [String] = []
        private static let lentImageCommands: [VK.DeviceDispatch.Command] = []
        #endif

        package var showsLentImages: Bool {
            !Self.lentImages.isEmpty && Self.lentImages.allSatisfy(deviceExtensions.contains)
        }

        func selectingLentImages(available: Set<String>) -> Self {
            guard !Self.lentImages.isEmpty, !showsLentImages,
                Self.lentImages.allSatisfy(available.contains)
            else { return self }
            var selected = self
            selected.deviceExtensions += Self.lentImages
            selected.deviceCommands += Self.lentImageCommands
            return selected
        }

        let instanceCommands: [VK.InstanceDispatch.Command]
        private(set) var deviceCommands: [VK.DeviceDispatch.Command]
        let requested: Set<Feature>

        package var requiresTimelineSemaphore: Bool { requested.contains(.timelineSemaphore) }
        package var requiresSynchronization2: Bool { requested.contains(.synchronization2) }
        package var requiresDynamicRendering: Bool { requested.contains(.dynamicRendering) }
        package var requiresSamplerYcbcrConversion: Bool {
            requested.contains(.samplerYcbcrConversion)
        }
        package var requiresSwapchainMaintenance1: Bool {
            requested.contains(.swapchainMaintenance1)
        }
    }

    package static func contract(for mode: PresentationMode) -> Contract {
        let presentationEntryPoints: [VK.DeviceDispatch.Command]
        switch mode {
        case .swapchain:
            presentationEntryPoints = [
                .vkAcquireNextImageKHR, .vkCreateSwapchainKHR, .vkDestroySwapchainKHR,
                .vkGetSwapchainImagesKHR, .vkQueuePresentKHR, .vkReleaseSwapchainImagesKHR,
            ]
        case .dmaBuf:
            // Importing client and scanout buffers, and exporting render
            // targets another process samples.
            presentationEntryPoints = [
                .vkGetImageDrmFormatModifierPropertiesEXT, .vkGetImageSubresourceLayout,
                .vkGetMemoryFdKHR, .vkGetMemoryFdPropertiesKHR, .vkGetSemaphoreFdKHR,
                .vkImportSemaphoreFdKHR,
            ]
        case .headless:
            presentationEntryPoints = []
        }
        let commonDeviceEntryPoints: [VK.DeviceDispatch.Command] = [
            .vkBindBufferMemory, .vkGetBufferMemoryRequirements,
            .vkCmdCopyBufferToImage, .vkCmdCopyImageToBuffer,
            .vkCreateQueryPool, .vkDestroyQueryPool, .vkGetQueryPoolResults,
            .vkCmdResetQueryPool, .vkCmdWriteTimestamp,
            .vkAllocateCommandBuffers, .vkAllocateMemory, .vkBeginCommandBuffer,
            .vkBindImageMemory, .vkBindImageMemory2, .vkCmdCopyImage, .vkCmdPipelineBarrier2,
            .vkCreateBuffer, .vkCreateCommandPool, .vkCreateDescriptorPool,
            .vkCreateFence, .vkCreateImage, .vkCreateImageView,
            .vkCreatePipelineLayout, .vkCreateSemaphore, .vkDestroyBuffer,
            .vkDestroyCommandPool, .vkDestroyDescriptorPool, .vkDestroyDevice,
            .vkDestroyFence, .vkDestroyImage, .vkDestroyImageView,
            .vkDestroyPipelineLayout, .vkDestroySemaphore, .vkEndCommandBuffer, .vkFreeMemory,
            .vkGetDeviceQueue,
            .vkGetFenceStatus, .vkGetImageMemoryRequirements,
            .vkGetImageMemoryRequirements2, .vkQueueSubmit2, .vkQueueWaitIdle,
            .vkResetCommandPool, .vkResetFences, .vkWaitForFences,
        ]
        // What `CompositionVulkan` draws a frame with.
        let compositionEntryPoints: [VK.DeviceDispatch.Command] = [
            .vkAllocateDescriptorSets, .vkCmdBeginRendering, .vkCmdBindDescriptorSets,
            .vkCmdBindPipeline, .vkCmdBindVertexBuffers, .vkCmdClearAttachments, .vkCmdDraw,
            .vkCmdEndRendering, .vkCmdPushConstants, .vkCmdSetScissor, .vkCmdSetViewport,
            .vkCreateDescriptorSetLayout, .vkCreateGraphicsPipelines, .vkCreatePipelineCache,
            .vkCreateSampler, .vkCreateSamplerYcbcrConversion, .vkCreateShaderModule,
            .vkDestroyDescriptorSetLayout, .vkDestroyPipeline, .vkDestroyPipelineCache,
            .vkDestroySampler, .vkDestroySamplerYcbcrConversion, .vkDestroyShaderModule,
            .vkGetPipelineCacheData, .vkGetSemaphoreCounterValue,
            .vkMapMemory, .vkUpdateDescriptorSets, .vkWaitSemaphores,
        ]
        var commonInstanceEntryPoints: [VK.InstanceDispatch.Command] = [
            .vkGetPhysicalDeviceProperties2, .vkGetPhysicalDeviceImageFormatProperties2,
            .vkCreateDevice, .vkDestroyInstance, .vkEnumerateDeviceExtensionProperties,
            .vkEnumeratePhysicalDevices, .vkGetDeviceProcAddr, .vkGetPhysicalDeviceFeatures2,
            .vkGetPhysicalDeviceFormatProperties2, .vkGetPhysicalDeviceMemoryProperties,
            .vkGetPhysicalDeviceProperties,
            .vkGetPhysicalDeviceQueueFamilyProperties,
        ]
        #if os(Windows)
        // Whether timelines can be shared, for images an application lends.
        commonInstanceEntryPoints.append(.vkGetPhysicalDeviceExternalSemaphoreProperties)
        #endif
        var wsiInstanceEntryPoints: [VK.InstanceDispatch.Command] = [
            .vkGetPhysicalDeviceSurfaceCapabilities2KHR,
            .vkDestroySurfaceKHR, .vkGetPhysicalDeviceSurfaceCapabilitiesKHR,
            .vkGetPhysicalDeviceSurfaceFormatsKHR, .vkGetPhysicalDeviceSurfaceSupportKHR,
        ]
        #if os(Android)
        wsiInstanceEntryPoints.append(.vkCreateAndroidSurfaceKHR)
        #elseif os(Windows)
        wsiInstanceEntryPoints += [
            .vkCreateWin32SurfaceKHR, .vkGetPhysicalDeviceWin32PresentationSupportKHR,
        ]
        #endif
        let requiresWSI = mode == .swapchain
        let features: Set<Feature> = [
            .timelineSemaphore, .synchronization2, .dynamicRendering, .samplerYcbcrConversion,
        ]
        return Contract(
            presentation: mode,
            minimumApiVersion: minimumApiVersion,
            apiVersion: minimumApiVersion,
            instanceExtensions: instanceExtensions(for: mode),
            deviceExtensions: deviceExtensions(for: mode),
            instanceCommands: commonInstanceEntryPoints
                + (requiresWSI ? wsiInstanceEntryPoints : []),
            deviceCommands: commonDeviceEntryPoints + compositionEntryPoints
                + presentationEntryPoints,
            requested: requiresWSI ? features.union([.swapchainMaintenance1]) : features)
    }

    /// The extensions that make a surface over the platform's native window,
    /// which a swapchain presents to.
    #if os(Android)
    package static let nativeSurface = [VK.Ext.khrAndroidSurface]
    #elseif os(Windows)
    package static let nativeSurface = [VK.Ext.khrWin32Surface]
    #else
    package static let nativeSurface: [String] = []
    #endif

    /// Instance extensions required to create the Bitmeadow instance.
    package static func instanceExtensions(for mode: PresentationMode)
        -> [String]
    {
        let core = [VK.Ext.khrGetPhysicalDeviceProperties2]
        switch mode {
        case .dmaBuf:
            return core + [
                VK.Ext.khrExternalMemoryCapabilities, VK.Ext.khrExternalSemaphoreCapabilities,
            ]
        case .swapchain:
            return core + [
                VK.Ext.khrSurface, VK.Ext.khrGetSurfaceCapabilities2,
                VK.Ext.khrSurfaceMaintenance1,
            ] + nativeSurface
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
        case .swapchain:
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

    /// Every platform's floor. A device below it is refused.
    package static let minimumApiVersion = VkVersion(major: 1, minor: 3)

    /// The newest version Bitmeadow uses. An instance asks for it, and a device
    /// that offers it is used through it.
    package static let newestApiVersion = VkVersion(major: 1, minor: 4)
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
