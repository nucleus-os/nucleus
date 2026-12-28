internal import DmaBufLayout
import Testing
import Vulkan
import VulkanC

@testable import RendererVulkan

@Suite("Vulkan requirements")
struct VulkanRequirementsTests {
    @Test func compositionUsesAnAdvertisedMode() {
        let inherit = VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR
        let opaque = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR
        let premultiplied = VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR
        let supported = VK.bits(opaque) | VK.bits(inherit) | VK.bits(premultiplied)
        #expect(SwapchainPresenter.compositeAlpha(VK.bits(inherit), hasAlpha: false) == inherit)
        #expect(SwapchainPresenter.compositeAlpha(supported, hasAlpha: false) == opaque)
        #expect(SwapchainPresenter.compositeAlpha(supported, hasAlpha: true) == premultiplied)
        #expect(SwapchainPresenter.compositeAlpha(0, hasAlpha: false) == nil)
    }

    @Test func calibrationRequiresBothClocksOnThePhysicalDevice() {
        let local = VK_TIME_DOMAIN_PRESENT_STAGE_LOCAL_EXT
        let swap = VK_TIME_DOMAIN_SWAPCHAIN_LOCAL_EXT
        let clock = VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR
        #expect(SwapchainPresenter.calibratedDomain(offered: [local], available: [clock]) == nil)
        #expect(SwapchainPresenter.calibratedDomain(offered: [local], available: [local]) == nil)
        #expect(
            SwapchainPresenter.calibratedDomain(offered: [local, swap], available: [clock, swap])
                == swap)
        #expect(
            SwapchainPresenter.calibratedDomain(
                offered: [swap, local], available: [clock, swap, local]) == local)
    }

    @Test func versionFloorExcludesOtherVariants() {
        let minimum = VkRequirements.minimumApiVersion.raw
        #expect(
            !VK.supportsVersion(VkVersion(major: 1, minor: 2, patch: 4095).raw, minimum: minimum))
        #expect(VK.supportsVersion(VkVersion(major: 1, minor: 3).raw, minimum: minimum))
        #expect(VK.supportsVersion(VkVersion(major: 1, minor: 4, patch: 1).raw, minimum: minimum))
        #expect(
            !VK.supportsVersion(VkVersion(variant: 1, major: 1, minor: 4).raw, minimum: minimum))
    }

    @Test(
        "A device is used through the newest version it shares with Nucleus",
        arguments: [
            (VkVersion(major: 1, minor: 3, patch: 280), VkVersion(major: 1, minor: 3)),
            (VkVersion(major: 1, minor: 4, patch: 321), VkVersion(major: 1, minor: 4)),
            (VkVersion(major: 1, minor: 5), VkVersion(major: 1, minor: 4)),
        ])
    func deviceVersion(reported: VkVersion, used: VkVersion) {
        for mode in VkRequirements.PresentationMode.allCases {
            let contract = VkRequirements.contract(for: mode)
            #expect(contract.apiVersion == contract.minimumApiVersion)
            #expect(contract.selectingVersion(of: reported).apiVersion == used)
        }
    }

    @Test func operationSpecificResults() {
        #expect(SwapchainAcquisition(VK_TIMEOUT) == .retry)
        #expect(SwapchainAcquisition(VK_NOT_READY) == .retry)
        #expect(SwapchainAcquisition(VK_SUBOPTIMAL_KHR) == .acquired)
        #expect(SwapchainAcquisition(VK_ERROR_OUT_OF_DATE_KHR) == .recreate)
        #expect(SwapchainPresentation(VK_SUBOPTIMAL_KHR) == .suboptimal)
        #expect(SwapchainPresentation(VK_ERROR_OUT_OF_DATE_KHR) == .outOfDate)
        let unknown = VkResult(rawValue: -12345678)
        #expect(SwapchainAcquisition(unknown) == .failed(-12345678))
        #expect(SwapchainPresentation(unknown) == .failed(-12345678))
    }

    @Test func pairedTimeDomains() throws {
        var attempts = 0
        let pairs = try unsafe presentTimeDomains { root in
            guard let domains = unsafe root.pointee.pTimeDomains,
                let ids = unsafe root.pointee.pTimeDomainIds
            else {
                attempts += 1
                unsafe root.pointee.timeDomainCount = UInt32(attempts)
                return VK_SUCCESS
            }
            unsafe domains[0] = VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR
            unsafe ids[0] = UInt64(attempts)
            unsafe root.pointee.timeDomainCount = 1
            return attempts == 1 ? VK_INCOMPLETE : VK_SUCCESS
        }
        #expect(attempts == 2)
        #expect(pairs.count == 1)
        #expect(pairs.first?.id == 2)
        #expect(pairs.first?.domain == VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR)
    }

    @Test("Optional timing needs every extension, feature and presentation route")
    func timingSelection() {
        let timing: Set<String> = [
            VK.Ext.extPresentTiming, VK.Ext.khrPresentId2, VK.Ext.khrCalibratedTimestamps,
        ]
        for mode in VkRequirements.PresentationMode.allCases {
            let contract = VkRequirements.contract(for: mode)
            for available in [timing] + timing.map({ timing.subtracting([$0]) }) {
                for supported in [true, false] {
                    var queried = false
                    let selected = contract.selectingTiming(available: available) {
                        queried = true
                        return supported
                    }
                    let eligible = mode == .swapchain && available == timing
                    let enabled = eligible && supported
                    #expect(queried == eligible)
                    #expect(selected.presentsAtAbsoluteTime == enabled)
                    #expect(
                        selected.deviceCommands.contains(.vkGetCalibratedTimestampsKHR) == enabled)
                    #expect(
                        selected.deviceCommands.contains(.vkGetSwapchainTimeDomainPropertiesEXT)
                            == enabled)
                    #expect(
                        Set(selected.deviceExtensions).intersection(timing)
                            == (enabled ? timing : []))
                }
            }
        }
    }

    @Test("Graphite WSI render targets carry its complete Vulkan usage contract")
    @MainActor
    func graphiteSwapchainImageUsage() {
        let usage = SwapchainPresenter.requiredImageUsage
        #expect(usage.contains(.colorAttachmentBit))
        #expect(usage.contains(.inputAttachmentBit))
        #expect(usage.contains(.transferDstBit))
    }

    #if os(Linux)
    @Test("Linux presentation shares DMA-BUFs both ways and uses no window-system surface")
    func linuxRequirements() {
        let contract = VkRequirements.contract(for: .dmaBuf)
        let device = contract.deviceExtensions

        #expect(contract.minimumApiVersion == VkVersion(major: 1, minor: 3))
        #expect(contract.requiresTimelineSemaphore)
        #expect(contract.requiresSynchronization2)
        #expect(contract.requiresSamplerYcbcrConversion)
        #expect(!contract.requiresSwapchainMaintenance1)
        #expect(!contract.instanceExtensions.contains("VK_KHR_surface"))
        #expect(!device.contains("VK_KHR_swapchain"))
        // Buffers import and export as DMA-BUFs in explicit modifiers,
        // ordered by sync_files.
        for required in [
            "VK_KHR_external_memory_fd", "VK_EXT_external_memory_dma_buf",
            "VK_EXT_image_drm_format_modifier", "VK_KHR_external_semaphore_fd",
        ] {
            #expect(device.contains(required))
        }
        for required: VK.DeviceDispatch.Command in [
            .vkGetMemoryFdKHR, .vkGetImageDrmFormatModifierPropertiesEXT,
            .vkGetImageSubresourceLayout, .vkGetSemaphoreFdKHR, .vkImportSemaphoreFdKHR,
        ] {
            #expect(contract.deviceCommands.contains(required))
        }
        #expect(!contract.instanceCommands.contains { $0.rawValue.contains("Surface") })
    }
    #endif

    @Test("Headless Graphite excludes every presentation and external-memory requirement")
    func headlessRequirements() {
        let contract = VkRequirements.contract(for: .headless)

        #expect(contract.presentation == .headless)
        #expect(contract.minimumApiVersion == VkVersion(major: 1, minor: 3))
        #expect(contract.requiresTimelineSemaphore)
        #expect(contract.requiresSynchronization2)
        #expect(contract.requiresSamplerYcbcrConversion)
        #expect(!contract.requiresSwapchainMaintenance1)
        #expect(contract.instanceExtensions == ["VK_KHR_get_physical_device_properties2"])
        #expect(!contract.deviceExtensions.contains("VK_KHR_swapchain"))
        #expect(!contract.deviceExtensions.contains("VK_KHR_external_memory_fd"))
        #expect(!contract.deviceExtensions.contains("VK_EXT_external_memory_dma_buf"))
        #expect(!contract.deviceExtensions.contains("VK_EXT_image_drm_format_modifier"))
        #expect(
            !contract.instanceCommands.contains {
                $0.rawValue.contains("Surface")
            })
        #expect(
            !contract.deviceCommands.contains {
                $0.rawValue.contains("Swapchain") || $0.rawValue.contains("MemoryFd")
                    || $0.rawValue.contains("SemaphoreFd")
            })
    }

    @Test(
        "Each integration selects only its requested features",
        arguments: VkRequirements.PresentationMode.allCases)
    func featureSelection(mode: VkRequirements.PresentationMode) {
        let contract = VkRequirements.contract(for: mode)
        let swapchain = mode == .swapchain
        #expect(contract.instanceExtensions.contains("VK_KHR_surface") == swapchain)
        #expect(
            VkRequirements.nativeSurface.allSatisfy(contract.instanceExtensions.contains)
                == (swapchain || VkRequirements.nativeSurface.isEmpty))
        #expect(contract.deviceExtensions.contains("VK_KHR_swapchain") == swapchain)
        #expect(contract.minimumApiVersion == VkVersion(major: 1, minor: 3))
        #expect(
            contract.deviceExtensions.contains("VK_EXT_external_memory_dma_buf")
                == (mode == .dmaBuf))
        var queries: [DmaBufImageUse] = []
        _ = mode.discoverFormats {
            queries.append($0)
            return []
        }
        #expect(queries == (mode == .dmaBuf ? DmaBufImageUse.allCases : []))

        for bits in 0..<32 {
            let missing = unsafe missingFeatures(contract: contract) { head in
                let v13 = unsafe head.pointee.pNext!.assumingMemoryBound(
                    to: VkPhysicalDeviceVulkan13Features.self)
                let v12 = unsafe v13.pointee.pNext!.assumingMemoryBound(
                    to: VkPhysicalDeviceVulkan12Features.self)
                let v11 = unsafe v12.pointee.pNext!.assumingMemoryBound(
                    to: VkPhysicalDeviceVulkan11Features.self)
                unsafe v13.pointee.synchronization2 = bits & 1 == 0 ? 0 : 1
                unsafe v13.pointee.dynamicRendering = bits & 16 == 0 ? 0 : 1
                unsafe v12.pointee.timelineSemaphore = bits & 2 == 0 ? 0 : 1
                unsafe v11.pointee.samplerYcbcrConversion = bits & 4 == 0 ? 0 : 1
                if let next = unsafe v11.pointee.pNext {
                    let maintenance = unsafe next.assumingMemoryBound(
                        to: VkPhysicalDeviceSwapchainMaintenance1FeaturesKHR.self)
                    unsafe maintenance.pointee.swapchainMaintenance1 = bits & 8 == 0 ? 0 : 1
                }
            }
            #expect(missing.contains(.synchronization2) == (bits & 1 == 0))
            #expect(missing.contains(.dynamicRendering) == (bits & 16 == 0))
            #expect(missing.contains(.timelineSemaphore) == (bits & 2 == 0))
            #expect(missing.contains(.samplerYcbcrConversion) == (bits & 4 == 0))
            #expect(missing.contains(.swapchainMaintenance1) == (swapchain && bits & 8 == 0))
        }
    }

    @Test(
        "The queried and enabled feature chains have identical structure",
        arguments: VkRequirements.PresentationMode.allCases)
    func featureContractChain(mode: VkRequirements.PresentationMode) {
        let contract = VkRequirements.contract(for: mode)
        let enabled: (Bool, Bool, Bool, Bool)? =
            unsafe withRequiredFeatureEnableChain(contract: contract) { head in
                guard let v13Raw = unsafe head.pointee.pNext else { return nil }
                let v13 = unsafe v13Raw.assumingMemoryBound(
                    to: VkPhysicalDeviceVulkan13Features.self)
                guard let v12Raw = unsafe v13.pointee.pNext else { return nil }
                let v12 = unsafe v12Raw.assumingMemoryBound(
                    to: VkPhysicalDeviceVulkan12Features.self)
                guard let v11Raw = unsafe v12.pointee.pNext else { return nil }
                let v11 = unsafe v11Raw.assumingMemoryBound(
                    to: VkPhysicalDeviceVulkan11Features.self)
                if let next = unsafe v11.pointee.pNext {
                    let maintenance = unsafe next.assumingMemoryBound(
                        to: VkPhysicalDeviceSwapchainMaintenance1FeaturesKHR.self)
                    let value = unsafe maintenance.pointee.swapchainMaintenance1
                    #expect(value == 1)
                    #expect(unsafe maintenance.pointee.pNext == nil)
                }
                return (
                    unsafe v13.pointee.synchronization2 != 0,
                    unsafe v12.pointee.timelineSemaphore != 0,
                    unsafe v11.pointee.samplerYcbcrConversion != 0,
                    unsafe v11.pointee.pNext == nil
                )
            }
        // Only a contract that presents through a swapchain chains the
        // swapchain-maintenance features after the core ones.
        let chainEndsAtCore = !contract.requiresSwapchainMaintenance1
        #expect(enabled?.0 == true)
        #expect(enabled?.1 == true)
        #expect(enabled?.2 == true)
        #expect(enabled?.3 == chainEndsAtCore)

        var queried: (Bool, Bool, Bool, Bool)?
        _ = unsafe missingFeatures(contract: contract) { head in
            guard let v13Raw = unsafe head.pointee.pNext else { return }
            let v13 = unsafe v13Raw.assumingMemoryBound(
                to: VkPhysicalDeviceVulkan13Features.self)
            guard let v12Raw = unsafe v13.pointee.pNext else { return }
            let v12 = unsafe v12Raw.assumingMemoryBound(
                to: VkPhysicalDeviceVulkan12Features.self)
            guard let v11Raw = unsafe v12.pointee.pNext else { return }
            let v11 = unsafe v11Raw.assumingMemoryBound(
                to: VkPhysicalDeviceVulkan11Features.self)
            if let next = unsafe v11.pointee.pNext {
                let maintenance = unsafe next.assumingMemoryBound(
                    to: VkPhysicalDeviceSwapchainMaintenance1FeaturesKHR.self)
                let value = unsafe maintenance.pointee.swapchainMaintenance1
                #expect(value == 0)
                #expect(unsafe maintenance.pointee.pNext == nil)
            }
            queried = (
                unsafe v13.pointee.synchronization2 == 0,
                unsafe v12.pointee.timelineSemaphore == 0,
                unsafe v11.pointee.samplerYcbcrConversion == 0,
                unsafe v11.pointee.pNext == nil
            )
        }
        #expect(queried?.0 == true)
        #expect(queried?.1 == true)
        #expect(queried?.2 == true)
        #expect(queried?.3 == chainEndsAtCore)
    }
}
