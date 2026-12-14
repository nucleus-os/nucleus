//
// The generic ergonomic helpers (VkOwned, VkOwnedImageBox, withCStringArray,
// device-child constructors) live in swift-vulkan (VulkanErgonomics.swift) and
// are available via the re-export in NucleusVulkanSupport.

#if os(Linux) || os(Android)
import NucleusDiagnostics
import NucleusRendererVulkanC
package import Vulkan
package import VulkanC

// MARK: - Structure chains

/// Build the mutable feature chain shared by query and enable operations.
/// Every pointer is aligned for its concrete Vulkan structure and remains valid
/// only for `body`; no `pNext` or head pointer may escape the closure.
@unsafe private func withRequiredMutableFeatureChain<R>(
    contract: VkRequirements.Contract,
    enableRequiredFeatures: Bool,
    _ body: (UnsafeMutablePointer<VkPhysicalDeviceFeatures2>) -> R
) -> R {
    var v13 = unsafe VkPhysicalDeviceVulkan13Features()
    unsafe v13.sType =
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES
    unsafe v13.synchronization2 =
        enableRequiredFeatures && contract.requiresSynchronization2
        ? 1 : 0
    var v12 = unsafe VkPhysicalDeviceVulkan12Features()
    unsafe v12.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES
    unsafe v12.timelineSemaphore =
        enableRequiredFeatures && contract.requiresTimelineSemaphore ? 1 : 0
    var feats = unsafe VkPhysicalDeviceFeatures2()
    unsafe feats.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2

    return withUnsafeMutablePointer(to: &v13) { p13 -> R in
        withUnsafeMutablePointer(to: &v12) { p12 -> R in
            func withYcbcrChain(
                _ tail: UnsafeMutableRawPointer?
            ) -> R {
                unsafe p12.pointee.pNext = unsafe tail
                unsafe p13.pointee.pNext =
                    UnsafeMutableRawPointer(p12)
                unsafe feats.pNext = UnsafeMutableRawPointer(p13)
                return withUnsafeMutablePointer(to: &feats) {
                    unsafe body($0)
                }
            }
            func withOptionalYcbcr(
                _ tail: UnsafeMutableRawPointer?
            ) -> R {
                guard contract.requiresSamplerYcbcrConversion
                else { return unsafe withYcbcrChain(tail) }
                var v11 =
                    unsafe VkPhysicalDeviceVulkan11Features()
                unsafe v11.sType =
                    VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES
                unsafe v11.samplerYcbcrConversion =
                    enableRequiredFeatures ? 1 : 0
                return withUnsafeMutablePointer(to: &v11) {
                    p11 -> R in
                    unsafe p11.pointee.pNext = unsafe tail
                    return unsafe withYcbcrChain(
                        UnsafeMutableRawPointer(p11))
                }
            }
            guard contract.requiresSwapchainMaintenance1
            else { return withOptionalYcbcr(nil) }
            var maintenance =
                unsafe VkPhysicalDeviceSwapchainMaintenance1FeaturesKHR()
            unsafe maintenance.sType =
                VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SWAPCHAIN_MAINTENANCE_1_FEATURES_KHR
            unsafe maintenance.swapchainMaintenance1 =
                enableRequiredFeatures ? 1 : 0
            return withUnsafeMutablePointer(to: &maintenance) {
                pointer in
                unsafe withOptionalYcbcr(
                    UnsafeMutableRawPointer(pointer))
            }
        }
    }
}

/// Supply a writable feature chain to `vkGetPhysicalDeviceFeatures2`.
/// Vulkan may mutate every structure in the chain; no pointer may escape.
@unsafe package func withRequiredFeatureQueryChain<R>(
    contract: VkRequirements.Contract,
    _ body: (UnsafeMutablePointer<VkPhysicalDeviceFeatures2>) -> R
) -> R {
    unsafe withRequiredMutableFeatureChain(
        contract: contract,
        enableRequiredFeatures: false,
        body)
}

/// Supply an immutable, fully enabled feature chain to `vkCreateDevice`.
/// The borrowed pointer and every `pNext` node remain valid only for `body`.
@unsafe package func withRequiredFeatureEnableChain<R>(
    contract: VkRequirements.Contract,
    _ body: (UnsafePointer<VkPhysicalDeviceFeatures2>) -> R
) -> R {
    unsafe withRequiredMutableFeatureChain(
        contract: contract,
        enableRequiredFeatures: true
    ) { mutableHead in
        unsafe body(UnsafePointer(mutableHead))
    }
}

@unsafe private func extensionName(_ property: VkExtensionProperties) -> String {
    var name = property.extensionName
    return withUnsafeBytes(of: &name) { bytes in
        let end = unsafe bytes.firstIndex(of: 0) ?? bytes.endIndex
        return unsafe String(decoding: bytes[..<end], as: UTF8.self)
    }
}

@unsafe private func supportsExtensions(
    _ required: [String],
    enumerate: (
        _ count: UnsafeMutablePointer<UInt32>, _ out: UnsafeMutablePointer<VkExtensionProperties>?
    ) -> VkResult
) -> Bool {
    guard let properties = unsafe VkEnumerate.array(enumerate) else { return false }
    let available = unsafe Set(properties.map(extensionName))
    return required.allSatisfy(available.contains)
}

/// The extensions `VK_EXT_present_timing` needs on `physicalDevice`, when it
/// offers them and the features to present at an absolute time; empty
/// otherwise. Present timing is a capability, not a requirement: a device
/// without it presents each frame as soon as it is ready.
@unsafe private func presentTimingExtensions(
    physicalDevice: VkPhysicalDevice,
    dispatch: VK.InstanceDispatch,
    enumerate: (
        _ count: UnsafeMutablePointer<UInt32>, _ out: UnsafeMutablePointer<VkExtensionProperties>?
    ) -> VkResult
) -> [String] {
    guard let properties = unsafe VkEnumerate.array(enumerate),
        let getFeatures = unsafe dispatch.vkGetPhysicalDeviceFeatures2
    else { return [] }
    let available = unsafe Set(properties.map(extensionName))
    guard available.contains(VK.Ext.extPresentTiming), available.contains(VK.Ext.khrPresentId2)
    else { return [] }
    // Calibration maps a swapchain's own time domain to the monotonic clock
    // frame targets are on.
    guard available.contains(VK.Ext.khrCalibratedTimestamps) else { return [] }
    var presentId2 = unsafe VkPhysicalDevicePresentId2FeaturesKHR()
    unsafe presentId2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_ID_2_FEATURES_KHR
    var timing = unsafe VkPhysicalDevicePresentTimingFeaturesEXT()
    unsafe timing.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_TIMING_FEATURES_EXT
    var features = unsafe VkPhysicalDeviceFeatures2()
    unsafe features.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2
    let supported = withUnsafeMutablePointer(to: &presentId2) { id2 in
        withUnsafeMutablePointer(to: &timing) { timingPointer in
            unsafe timingPointer.pointee.pNext = UnsafeMutableRawPointer(id2)
            unsafe features.pNext = UnsafeMutableRawPointer(timingPointer)
            unsafe getFeatures(physicalDevice, &features)
            return unsafe timingPointer.pointee.presentTiming != 0
                && timingPointer.pointee.presentAtAbsoluteTime != 0
                && id2.pointee.presentId2 != 0
        }
    }
    return supported
        ? [VK.Ext.extPresentTiming, VK.Ext.khrPresentId2, VK.Ext.khrCalibratedTimestamps] : []
}

/// The driver fills only the borrowed query chain during the call.
@unsafe func missingFeatures(
    contract: VkRequirements.Contract,
    query: (UnsafeMutablePointer<VkPhysicalDeviceFeatures2>) -> Void
) -> [VkRequirements.Feature] {
    var supported: Set<VkRequirements.Feature> = []
    unsafe withRequiredFeatureQueryChain(contract: contract) { pointer in
        unsafe query(pointer)
        var feature = unsafe pointer.pointee.pNext
        while let raw = unsafe feature {
            let header = unsafe raw.assumingMemoryBound(to: VkBaseOutStructure.self)
            switch unsafe header.pointee.sType {
            case VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES:
                if unsafe raw.assumingMemoryBound(
                    to: VkPhysicalDeviceVulkan13Features.self
                ).pointee.synchronization2 != 0 {
                    supported.insert(.synchronization2)
                }
            case VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES:
                if unsafe raw.assumingMemoryBound(
                    to: VkPhysicalDeviceVulkan12Features.self
                ).pointee.timelineSemaphore != 0 {
                    supported.insert(.timelineSemaphore)
                }
            case VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES:
                if unsafe raw.assumingMemoryBound(
                    to: VkPhysicalDeviceVulkan11Features.self
                ).pointee.samplerYcbcrConversion != 0 {
                    supported.insert(.samplerYcbcrConversion)
                }
            case VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SWAPCHAIN_MAINTENANCE_1_FEATURES_KHR:
                if unsafe raw.assumingMemoryBound(
                    to: VkPhysicalDeviceSwapchainMaintenance1FeaturesKHR.self
                ).pointee.swapchainMaintenance1 != 0 {
                    supported.insert(.swapchainMaintenance1)
                }
            default: break
            }
            unsafe feature = unsafe UnsafeMutableRawPointer(header.pointee.pNext)
        }
    }
    return VkRequirements.Feature.allCases.filter {
        contract.requested.contains($0) && !supported.contains($0)
    }
}

// MARK: - Instance

extension VulkanInstanceLifetime {
    /// Create the Nucleus instance with the contract's extensions. With
    /// `enableValidation` it also enables the Khronos validation layer and
    /// counts what the layer reports in `validation`, logging each message.
    /// Returns nil on any failure.
    @unsafe package static func create(
        base: VK.BaseDispatch,
        applicationName: String,
        contract: VkRequirements.Contract,
        enableValidation: Bool
    ) -> VulkanInstanceLifetime? {
        guard let createFn = unsafe base.vkCreateInstance,
            let enumerateVersion = unsafe base.vkEnumerateInstanceVersion,
            let enumerateExtensions = unsafe base.vkEnumerateInstanceExtensionProperties
        else { return nil }
        var loaderVersion: UInt32 = 0
        guard unsafe enumerateVersion(&loaderVersion) == VK_SUCCESS,
            VkVersion(raw: loaderVersion) >= contract.minimumApiVersion,
            unsafe supportsExtensions(
                contract.instanceExtensions,
                enumerate: { count, out in
                    unsafe enumerateExtensions(nil, count, out)
                })
        else { return nil }
        let layers = enableValidation ? ["VK_LAYER_KHRONOS_validation"] : []
        let extensions =
            contract.instanceExtensions + (enableValidation ? [VK.Ext.extDebugUtils] : [])
        let validation =
            enableValidation
            ? VulkanValidationReport { severity, message in
                let log = NucleusLogger(subsystem: "vulkan-validation")
                switch severity {
                case .error: log.error(message)
                case .warning: log.warning(message)
                }
            } : nil
        var messengerInfo = unsafe validation?.messengerCreateInfo

        // Create inside the borrowed-CString scopes, but capture only the
        // (copyable) handle out — a noncopyable owner cannot be returned through
        // the Copyable-constrained `withCString` generics.
        var created: VkInstance? = nil
        applicationName.withCString { appName in
            var app = unsafe VkApplicationInfo()
            unsafe app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO
            unsafe app.pApplicationName = unsafe appName
            unsafe app.apiVersion = contract.minimumApiVersion.raw

            unsafe withCStringArray(extensions) { extPtr, extCount in
                unsafe withCStringArray(layers) { layerPtr, layerCount in
                    withUnsafePointer(to: &app) { appPtr in
                        var ci = unsafe VkInstanceCreateInfo()
                        unsafe ci.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO
                        unsafe ci.pApplicationInfo = unsafe appPtr
                        unsafe ci.enabledExtensionCount = extCount
                        unsafe ci.ppEnabledExtensionNames = unsafe extPtr
                        unsafe ci.enabledLayerCount = layerCount
                        unsafe ci.ppEnabledLayerNames = unsafe layerPtr

                        func create() {
                            var inst: VkInstance? = nil
                            if unsafe createFn(&ci, nil, &inst) == VK_SUCCESS {
                                unsafe created = unsafe inst
                            }
                        }
                        // A messenger chained here reports while the instance
                        // itself is created and destroyed.
                        guard unsafe messengerInfo != nil else { return create() }
                        unsafe withUnsafePointer(to: &messengerInfo!) { messenger in
                            unsafe ci.pNext = UnsafeRawPointer(messenger)
                            create()
                        }
                    }
                }
            }
        }
        guard let inst = unsafe created else { return nil }
        // The drivers and layers this instance loaded stay loaded, so a later
        // instance reuses them rather than loading them again.
        nucleus_vulkan_keep_loaded_drivers()
        let hasEntryPoints = contract.requiredInstanceEntryPoints.allSatisfy { name in
            name.withCString { unsafe base.vkGetInstanceProcAddr(inst, $0) != nil }
        }
        guard hasEntryPoints else {
            let dispatch = unsafe VK.InstanceDispatch(inst, loader: base.vkGetInstanceProcAddr)
            unsafe dispatch.vkDestroyInstance?(inst, nil)
            return nil
        }
        let dispatch = unsafe VK.InstanceDispatch(inst, loader: base.vkGetInstanceProcAddr)
        guard var messengerInfo = unsafe messengerInfo else {
            return unsafe VulkanInstanceLifetime(adopting: inst, dispatch: dispatch)
        }
        var messenger: VkDebugUtilsMessengerEXT? = nil
        guard
            let createMessenger = unsafe dispatch.vkCreateDebugUtilsMessengerEXT,
            unsafe createMessenger(inst, &messengerInfo, nil, &messenger) == VK_SUCCESS,
            let messenger = unsafe messenger
        else {
            unsafe dispatch.vkDestroyInstance?(inst, nil)
            return nil
        }
        return unsafe VulkanInstanceLifetime(
            adopting: inst, dispatch: dispatch, validation: validation, messenger: messenger)
    }
}

// MARK: - Device

extension VulkanDeviceLifetime {
    /// A physical device plus the graphics queue family chosen for it.
    /// Borrows a physical-device handle from the instance supplied to
    /// `selectPhysicalDevice`; that instance must outlive every use.
    @safe package struct PhysicalSelection {
        package let instance: VulkanInstanceLifetime
        package let contract: VkRequirements.Contract
        package let physicalDevice: VkPhysicalDevice
        package let graphicsQueueFamily: UInt32
        package let identity: VulkanDeviceIdentity
        /// The extensions present timing needs, when the device presents at
        /// an absolute time; empty otherwise. Device creation enables them
        /// with their features.
        package let presentTimingExtensions: [String]
    }

    /// Pick the first physical device satisfying the complete Nucleus contract.
    /// Incompatible devices are never returned and are not retried through a
    /// reduced extension/feature set.
    @unsafe package static func selectPhysicalDevice(
        instance: VulkanInstanceLifetime,
        contract: VkRequirements.Contract,
        requiredPresentationSurface: VkSurfaceKHR? = nil,
        queueFamilyPresentationSupport: ((VkInstance, VkPhysicalDevice, UInt32) -> Bool)? = nil
    ) -> PhysicalSelection? {
        guard
            (unsafe requiredPresentationSurface != nil)
                == (contract.presentation == .androidSwapchain)
        else { return nil }
        let owner = instance
        let dispatch = instance.dispatch
        let instance = unsafe instance.handle
        guard let enumerate = unsafe dispatch.vkEnumeratePhysicalDevices,
            let queueProps = unsafe dispatch.vkGetPhysicalDeviceQueueFamilyProperties,
            let getProperties = unsafe dispatch.vkGetPhysicalDeviceProperties,
            let enumerateExtensions = unsafe dispatch.vkEnumerateDeviceExtensionProperties
        else { return nil }

        let log = NucleusLogger(subsystem: "vulkan-device")
        guard
            let devices = unsafe VkEnumerate.array({ count, out in
                unsafe enumerate(instance, count, out)
            })
        else {
            log.error("enumerating physical devices failed")
            return nil
        }
        if unsafe devices.isEmpty { log.error("the Vulkan instance has no physical devices") }

        for index in unsafe devices.indices {
            guard let device = unsafe devices[index] else { continue }
            var properties = VkPhysicalDeviceProperties()
            unsafe getProperties(device, &properties)
            let name = withUnsafeBytes(of: &properties.deviceName) { bytes in
                let end = unsafe bytes.firstIndex(of: 0) ?? bytes.endIndex
                return unsafe String(decoding: bytes[..<end], as: UTF8.self)
            }
            guard VkVersion(raw: properties.apiVersion) >= contract.minimumApiVersion else {
                log.info("\(name) is below the required Vulkan version")
                continue
            }
            guard
                let available = unsafe VkEnumerate.array({ count, out in
                    unsafe enumerateExtensions(device, nil, count, out)
                })
            else {
                log.info("\(name) did not list its extensions")
                continue
            }
            let offered = contract.deviceExtensions.filter(
                unsafe Set(available.map(extensionName)).contains)
            let absent = contract.deviceExtensions.filter { !offered.contains($0) }
            guard absent.isEmpty else {
                log.info("\(name) lacks \(absent.joined(separator: ", "))")
                continue
            }
            guard let getFeatures = unsafe dispatch.vkGetPhysicalDeviceFeatures2 else { return nil }
            let missing = unsafe missingFeatures(contract: contract) { pointer in
                unsafe getFeatures(device, pointer)
            }
            guard missing.isEmpty else {
                log.info("\(name) lacks \(missing.map(\.rawValue).joined(separator: ", "))")
                continue
            }
            var count: UInt32 = 0
            unsafe queueProps(device, &count, nil)
            if count == 0 { continue }
            var families = [VkQueueFamilyProperties](
                repeating: VkQueueFamilyProperties(), count: Int(count))
            unsafe queueProps(device, &count, &families)
            for (index, family) in families.enumerated() {
                guard family.queueCount > 0,
                    family.queueFlags & VK.QueueFlags.graphicsBit.rawValue != 0
                else { continue }
                let familyIndex = UInt32(index)
                if let requiredPresentationSurface = unsafe requiredPresentationSurface {
                    guard
                        let getSurfaceSupport = unsafe dispatch.vkGetPhysicalDeviceSurfaceSupportKHR
                    else {
                        continue
                    }
                    var supported: VkBool32 = 0
                    guard
                        unsafe getSurfaceSupport(
                            device, familyIndex, requiredPresentationSurface, &supported)
                            == VK_SUCCESS,
                        supported != 0
                    else { continue }
                }
                if let queueFamilyPresentationSupport = unsafe queueFamilyPresentationSupport,
                    unsafe !queueFamilyPresentationSupport(instance, device, familyIndex)
                {
                    continue
                }
                // Driver properties are core in Vulkan 1.2, below the
                // required floor, so a device that cannot report them fails
                // the contract like any other missing requirement.
                guard
                    let identity = unsafe VulkanDeviceIdentity.query(
                        physicalDevice: device, dispatch: dispatch)
                else { break }
                let presentTiming =
                    contract.requiresSwapchainMaintenance1
                    ? unsafe presentTimingExtensions(
                        physicalDevice: device, dispatch: dispatch,
                        enumerate: { count, out in
                            unsafe enumerateExtensions(device, nil, count, out)
                        }) : []
                return unsafe PhysicalSelection(
                    instance: owner, contract: contract.enabling(presentTiming),
                    physicalDevice: device, graphicsQueueFamily: familyIndex,
                    identity: identity, presentTimingExtensions: presentTiming)
            }
        }
        return nil
    }

    /// Create the device `selection` names with the contract's extensions and
    /// features, and present timing's when it offers them. Returns nil on any
    /// failure.
    @unsafe package static func create(
        selection: PhysicalSelection
    ) -> VulkanDeviceLifetime? {
        let instance = selection.instance
        let contract = selection.contract
        guard let createFn = unsafe instance.dispatch.vkCreateDevice,
            let deviceLoader = unsafe instance.dispatch.vkGetDeviceProcAddr
        else { return nil }

        var created: VkDevice? = nil
        var priority: Float = 1.0
        withUnsafePointer(to: &priority) { priorityPtr in
            var queueInfo = unsafe VkDeviceQueueCreateInfo()
            unsafe queueInfo.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO
            unsafe queueInfo.queueFamilyIndex = selection.graphicsQueueFamily
            unsafe queueInfo.queueCount = 1
            unsafe queueInfo.pQueuePriorities = unsafe priorityPtr

            let presentTiming = !selection.presentTimingExtensions.isEmpty
            var presentId2 = unsafe VkPhysicalDevicePresentId2FeaturesKHR()
            unsafe presentId2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_ID_2_FEATURES_KHR
            unsafe presentId2.presentId2 = 1
            var timing = unsafe VkPhysicalDevicePresentTimingFeaturesEXT()
            unsafe timing.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_TIMING_FEATURES_EXT
            unsafe timing.presentTiming = 1
            unsafe timing.presentAtAbsoluteTime = 1
            withUnsafePointer(to: &queueInfo) { queuePtr in
                unsafe withRequiredFeatureEnableChain(
                    contract: contract
                ) { featuresPtr in
                    let extensions = contract.deviceExtensions
                    unsafe withCStringArray(extensions) { extPtr, extCount in
                        var ci = unsafe VkDeviceCreateInfo()
                        unsafe ci.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO
                        unsafe ci.pNext = unsafe UnsafeRawPointer(featuresPtr)
                        unsafe ci.queueCreateInfoCount = 1
                        unsafe ci.pQueueCreateInfos = unsafe queuePtr
                        unsafe ci.enabledExtensionCount = extCount
                        unsafe ci.ppEnabledExtensionNames = unsafe extPtr

                        // Present timing's features chain ahead of the
                        // required ones when the device has them.
                        func create() {
                            var device: VkDevice? = nil
                            if unsafe createFn(selection.physicalDevice, &ci, nil, &device)
                                == VK_SUCCESS
                            {
                                unsafe created = unsafe device
                            }
                        }
                        guard presentTiming else { return create() }
                        withUnsafeMutablePointer(to: &presentId2) { id2 in
                            unsafe id2.pointee.pNext = UnsafeMutableRawPointer(
                                mutating: UnsafeRawPointer(featuresPtr))
                            withUnsafeMutablePointer(to: &timing) { timingPointer in
                                unsafe timingPointer.pointee.pNext = UnsafeMutableRawPointer(id2)
                                unsafe ci.pNext = UnsafeRawPointer(timingPointer)
                                create()
                            }
                        }
                    }
                }
            }
        }
        guard let device = unsafe created else { return nil }
        let dispatch = unsafe VK.DeviceDispatch(device, loader: deviceLoader)
        let hasEntryPoints = contract.requiredDeviceEntryPoints.allSatisfy { name in
            name.withCString { unsafe deviceLoader(device, $0) != nil }
        }
        guard hasEntryPoints else {
            unsafe dispatch.vkDestroyDevice?(device, nil)
            return nil
        }
        var queue: VkQueue? = nil
        unsafe dispatch.vkGetDeviceQueue?(device, selection.graphicsQueueFamily, 0, &queue)
        guard let queue = unsafe queue else {
            unsafe dispatch.vkDestroyDevice?(device, nil)
            return nil
        }
        return unsafe VulkanDeviceLifetime(
            adopting: device, dispatch: dispatch, instance: instance,
            physicalDevice: selection.physicalDevice,
            graphicsQueue: queue, graphicsQueueFamily: selection.graphicsQueueFamily)
    }
}
#endif
