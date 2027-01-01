//
// The generic ergonomic helpers (VkOwned, VkOwnedImageBox, withCStringArray,
// device-child constructors) live in swift-vulkan (VulkanErgonomics.swift) and
// are available via the re-export in BitmeadowVulkanSupport.

#if os(Linux) || os(Android) || os(Windows)
import BitmeadowDiagnostics
#if os(Linux) || os(Android)
import RendererVulkanC
#endif
package import Vulkan
package import VulkanC

// MARK: - Structure chains

/// Query and creation use identical core nodes. Read results from typed
/// storage after the call, never by walking driver-written pointers.
@safe private struct RendererFeatures {
    var v13 = unsafe VkPhysicalDeviceVulkan13Features()
    var v12 = unsafe VkPhysicalDeviceVulkan12Features()
    var v11 = unsafe VkPhysicalDeviceVulkan11Features()
    var maintenance = unsafe VkPhysicalDeviceSwapchainMaintenance1FeaturesKHR()
    var timing = unsafe VkPhysicalDevicePresentTimingFeaturesEXT()
    var presentID = unsafe VkPhysicalDevicePresentId2FeaturesKHR()

    mutating func withChain<R>(
        _ contract: VkRequirements.Contract,
        _ body: (inout VulkanFeatureChain) -> R
    ) -> R {
        let timed = contract.presentsAtAbsoluteTime
        return VulkanFeatureChain.withRoot { root in
            unsafe root.withNode(&presentID, enabled: timed) { chain in
                unsafe chain.withNode(&timing, enabled: timed) { chain in
                    unsafe chain.withNode(
                        &maintenance, enabled: contract.requiresSwapchainMaintenance1
                    ) { chain in
                        unsafe chain.withNode(
                            &v11, enabled: contract.requiresSamplerYcbcrConversion
                        ) { chain in
                            unsafe chain.withNode(&v12) { chain in
                                unsafe chain.withNode(&v13, body)
                            }
                        }
                    }
                }
            }
        }
    }

    var supported: Set<VkRequirements.Feature> {
        var features: Set<VkRequirements.Feature> = []
        if unsafe v13.synchronization2 != 0 { features.insert(.synchronization2) }
        if unsafe v13.dynamicRendering != 0 { features.insert(.dynamicRendering) }
        if unsafe v12.timelineSemaphore != 0 { features.insert(.timelineSemaphore) }
        if unsafe v11.samplerYcbcrConversion != 0 { features.insert(.samplerYcbcrConversion) }
        if unsafe maintenance.swapchainMaintenance1 != 0 { features.insert(.swapchainMaintenance1) }
        return features
    }
}

@unsafe package func withRequiredFeatureEnableChain<R>(
    contract: VkRequirements.Contract,
    _ body: (UnsafePointer<VkPhysicalDeviceFeatures2>) -> R
) -> R {
    var features = RendererFeatures()
    unsafe features.v13.synchronization2 = contract.requiresSynchronization2 ? 1 : 0
    unsafe features.v13.dynamicRendering = contract.requiresDynamicRendering ? 1 : 0
    unsafe features.v12.timelineSemaphore = contract.requiresTimelineSemaphore ? 1 : 0
    unsafe features.v11.samplerYcbcrConversion = contract.requiresSamplerYcbcrConversion ? 1 : 0
    unsafe features.maintenance.swapchainMaintenance1 =
        contract.requiresSwapchainMaintenance1 ? 1 : 0
    if contract.presentsAtAbsoluteTime {
        unsafe features.timing.presentTiming = 1
        unsafe features.timing.presentAtAbsoluteTime = 1
        unsafe features.presentID.presentId2 = 1
    }
    return features.withChain(contract) { unsafe $0.enable(body) }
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
    let properties: [VkExtensionProperties]
    do {
        properties = try unsafe VkEnumerate.array(
            VK.BaseDispatch.Command.vkEnumerateInstanceExtensionProperties.rawValue, enumerate)
    } catch {
        BitmeadowLogger(subsystem: "vulkan-loader").error("\(error)")
        return false
    }
    let available = unsafe Set(properties.map(extensionName))
    return required.allSatisfy(available.contains)
}

/// Calibration maps a swapchain time domain to the monotonic frame clock.
@unsafe private func supportsAbsoluteTiming(
    physicalDevice: VkPhysicalDevice,
    getFeatures: PFN_vkGetPhysicalDeviceFeatures2
) -> Bool {
    var presentId2 = unsafe VkPhysicalDevicePresentId2FeaturesKHR()
    var timing = unsafe VkPhysicalDevicePresentTimingFeaturesEXT()
    VulkanFeatureChain.withRoot { root in
        unsafe root.withNode(&presentId2) { chain in
            unsafe chain.withNode(&timing) { chain in
                unsafe chain.query { unsafe getFeatures(physicalDevice, $0) }
            }
        }
    }
    return unsafe timing.presentTiming != 0 && timing.presentAtAbsoluteTime != 0
        && presentId2.presentId2 != 0
}

/// The driver fills only the borrowed query chain during the call.
@unsafe func missingFeatures(
    contract: VkRequirements.Contract,
    query: (UnsafeMutablePointer<VkPhysicalDeviceFeatures2>) -> Void
) -> [VkRequirements.Feature] {
    var features = RendererFeatures()
    features.withChain(contract) { unsafe $0.query(query) }
    let supported = features.supported
    return VkRequirements.Feature.allCases.filter {
        contract.requested.contains($0) && !supported.contains($0)
    }
}

// MARK: - Instance

extension VulkanInstanceLifetime {
    /// Create the Bitmeadow instance with the contract's extensions. With
    /// `enableValidation` it also enables the Khronos validation layer and
    /// counts what the layer reports in `validation`, logging each message.
    /// Returns nil on any failure.
    @unsafe package static func create(
        base: VK.BaseDispatch,
        applicationName: String,
        contract: VkRequirements.Contract,
        enableValidation: Bool
    ) -> VulkanInstanceLifetime? {
        if let missing = base.firstMissing {
            BitmeadowLogger(subsystem: "vulkan-loader").error("Missing \(missing.rawValue)")
            return nil
        }
        guard let createFn = unsafe base.vkCreateInstance,
            let enumerateVersion = unsafe base.vkEnumerateInstanceVersion,
            let enumerateExtensions = unsafe base.vkEnumerateInstanceExtensionProperties
        else { return nil }
        var loaderVersion: UInt32 = 0
        let result = unsafe enumerateVersion(&loaderVersion)
        guard result == VK_SUCCESS else {
            BitmeadowLogger(subsystem: "vulkan-loader").error(
                "vkEnumerateInstanceVersion failed: \(result.rawValue)")
            return nil
        }
        guard VK.supportsVersion(loaderVersion, minimum: contract.minimumApiVersion.raw),
            unsafe supportsExtensions(
                contract.instanceExtensions,
                enumerate: { count, out in
                    unsafe enumerateExtensions(nil, count, out)
                })
        else { return nil }
        let layers = enableValidation ? ["VK_LAYER_KHRONOS_validation"] : []
        var extensions = contract.instanceExtensions
        if enableValidation {
            extensions.append(VK.Ext.extDebugUtils)
            #if os(Android)
            extensions.append(VK.Ext.extValidationFeatures)
            #endif
        }
        let validation =
            enableValidation
            ? VulkanValidationReport { severity, message in
                let log = BitmeadowLogger(subsystem: "vulkan-validation")
                switch severity {
                case .error: log.error(message)
                case .warning: log.warning(message)
                }
            } : nil
        // The loader may report through pUserData even on failed creation.
        // A successful lifetime retains the report through instance destruction.
        defer { withExtendedLifetime(validation) {} }
        let messengerInfo = unsafe validation?.messengerCreateInfo

        // Create inside the borrowed-CString scopes, but capture only the
        // (copyable) handle out — a noncopyable owner cannot be returned through
        // the Copyable-constrained `withCString` generics.
        var created: VkInstance? = nil
        applicationName.withCString { appName in
            var app = unsafe VkApplicationInfo()
            unsafe app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO
            unsafe app.pApplicationName = unsafe appName
            // The newest version used, which a loader or device may be below.
            unsafe app.apiVersion = VkRequirements.newestApiVersion.raw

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

                        let result: VkResult
                        if var messenger = unsafe messengerInfo {
                            #if os(Android)
                            var feature =
                                VK_VALIDATION_FEATURE_ENABLE_SYNCHRONIZATION_VALIDATION_EXT
                            result = withUnsafePointer(to: &feature) { pointer in
                                var options = unsafe VkValidationFeaturesEXT()
                                unsafe options.enabledValidationFeatureCount = 1
                                unsafe options.pEnabledValidationFeatures = pointer
                                return unsafe VK.withInput(&ci, &messenger, &options) {
                                    unsafe createFn($0.pointer, nil, &created)
                                }
                            }
                            #else
                            result = unsafe VK.withInput(&ci, &messenger) {
                                unsafe createFn($0.pointer, nil, &created)
                            }
                            #endif
                        } else {
                            result = unsafe createFn(&ci, nil, &created)
                        }
                        if result != VK_SUCCESS {
                            unsafe created = nil
                            BitmeadowLogger(subsystem: "vulkan-instance").error(
                                "vkCreateInstance failed: \(result.rawValue)")
                        }
                    }
                }
            }
        }
        guard let inst = unsafe created else { return nil }
        #if os(Linux) || os(Android)
        // The drivers and layers this instance loaded stay loaded, so a later
        // instance reuses them rather than loading them again.
        bitmeadow_vulkan_keep_loaded_drivers()
        #endif
        var commands = contract.instanceCommands
        if enableValidation {
            commands += [.vkCreateDebugUtilsMessengerEXT, .vkDestroyDebugUtilsMessengerEXT]
        }
        let dispatch = unsafe VK.InstanceDispatch(
            inst, commands: commands, loader: base.vkGetInstanceProcAddr)
        if let missing = dispatch.firstMissing {
            BitmeadowLogger(subsystem: "vulkan-instance").error("Missing \(missing.rawValue)")
            unsafe (dispatch.vkDestroyInstance ?? vkDestroyInstance)(inst, nil)
            return nil
        }
        guard let destroy = unsafe dispatch.vkDestroyInstance else {
            unsafe vkDestroyInstance(inst, nil)
            return nil
        }
        guard var messengerInfo = unsafe messengerInfo else {
            return unsafe VulkanInstanceLifetime(
                adopting: inst, dispatch: dispatch, destroy: destroy)
        }
        var messenger: VkDebugUtilsMessengerEXT? = nil
        guard
            let destroyMessenger = unsafe dispatch.vkDestroyDebugUtilsMessengerEXT,
            let createMessenger = unsafe dispatch.vkCreateDebugUtilsMessengerEXT,
            unsafe createMessenger(inst, &messengerInfo, nil, &messenger) == VK_SUCCESS,
            let messenger = unsafe messenger
        else {
            unsafe destroy(inst, nil)
            return nil
        }
        return unsafe VulkanInstanceLifetime(
            adopting: inst, dispatch: dispatch, destroy: destroy, validation: validation,
            messenger: (messenger, destroyMessenger))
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
    }

    /// Pick the first physical device satisfying the complete Bitmeadow contract.
    /// Incompatible devices are never returned and are not retried through a
    /// reduced extension/feature set.
    @unsafe package static func selectPhysicalDevice(
        instance: VulkanInstanceLifetime,
        contract: VkRequirements.Contract,
        requiredPresentationSurface: VkSurfaceKHR? = nil,
        queueFamilyPresentationSupport: VulkanQueuePresentationProbe? = nil
    ) -> PhysicalSelection? {
        // A swapchain device must present: to the surface Android makes
        // first, or per the probe Windows answers before any window exists.
        // Only a swapchain device presents to a surface.
        let presents =
            unsafe requiredPresentationSurface != nil || queueFamilyPresentationSupport != nil
        guard
            contract.presentation == .swapchain
                ? presents : unsafe requiredPresentationSurface == nil
        else {
            BitmeadowLogger(subsystem: "vulkan-device").error(
                "device selection lacks the presentation evidence its contract requires")
            return nil
        }
        let owner = instance
        let dispatch = instance.dispatch
        let instance = unsafe instance.handle
        guard let enumerate = unsafe dispatch.vkEnumeratePhysicalDevices,
            let queueProps = unsafe dispatch.vkGetPhysicalDeviceQueueFamilyProperties,
            let getProperties = unsafe dispatch.vkGetPhysicalDeviceProperties,
            let getProperties2 = unsafe dispatch.vkGetPhysicalDeviceProperties2,
            let enumerateExtensions = unsafe dispatch.vkEnumerateDeviceExtensionProperties
        else {
            BitmeadowLogger(subsystem: "vulkan-device").error(
                "the Vulkan instance lacks a physical-device query")
            return nil
        }

        let log = BitmeadowLogger(subsystem: "vulkan-device")
        let devices: [VkPhysicalDevice?]
        do {
            unsafe devices = try VkEnumerate.array(
                VK.InstanceDispatch.Command.vkEnumeratePhysicalDevices.rawValue
            ) { count, out in
                unsafe enumerate(instance, count, out)
            }
        } catch {
            log.error("\(error)")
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
            guard VK.supportsVersion(properties.apiVersion, minimum: contract.minimumApiVersion.raw)
            else {
                log.info("\(name) does not support the required Vulkan version")
                continue
            }
            let available: [VkExtensionProperties]
            do {
                available = try unsafe VkEnumerate.array(
                    VK.InstanceDispatch.Command.vkEnumerateDeviceExtensionProperties.rawValue
                ) { count, out in
                    unsafe enumerateExtensions(device, nil, count, out)
                }
            } catch {
                log.info("\(name): \(error)")
                continue
            }
            let offered = unsafe Set(available.map(extensionName))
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
                    unsafe !queueFamilyPresentationSupport(getProperties2, device, familyIndex)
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
                let selected = contract.selectingTiming(available: offered) {
                    unsafe supportsAbsoluteTiming(physicalDevice: device, getFeatures: getFeatures)
                }.selectingLentImages(available: offered)
                    .selectingVersion(of: VkVersion(raw: properties.apiVersion))
                return unsafe PhysicalSelection(
                    instance: owner, contract: selected,
                    physicalDevice: device, graphicsQueueFamily: familyIndex,
                    identity: identity)
            }
            log.info("\(name) has no graphics queue family that presents")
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

                        var device: VkDevice?
                        let result = unsafe createFn(selection.physicalDevice, &ci, nil, &device)
                        guard result == VK_SUCCESS else {
                            BitmeadowLogger(subsystem: "vulkan-device").error(
                                "vkCreateDevice failed: \(result.rawValue)")
                            return
                        }
                        unsafe created = device
                    }
                }
            }
        }
        guard let device = unsafe created else { return nil }
        let dispatch = unsafe VK.DeviceDispatch(
            device, commands: contract.deviceCommands, loader: deviceLoader)
        if let missing = dispatch.firstMissing {
            BitmeadowLogger(subsystem: "vulkan-device").error("Missing \(missing.rawValue)")
            unsafe (dispatch.vkDestroyDevice ?? vkDestroyDevice)(device, nil)
            return nil
        }
        var queue: VkQueue? = nil
        guard let getQueue = unsafe dispatch.vkGetDeviceQueue,
            let destroy = unsafe dispatch.vkDestroyDevice
        else {
            unsafe (dispatch.vkDestroyDevice ?? vkDestroyDevice)(device, nil)
            return nil
        }
        unsafe getQueue(device, selection.graphicsQueueFamily, 0, &queue)
        guard let queue = unsafe queue else {
            unsafe destroy(device, nil)
            return nil
        }
        return unsafe VulkanDeviceLifetime(
            adopting: device, dispatch: dispatch, destroy: destroy,
            instance: instance,
            physicalDevice: selection.physicalDevice,
            graphicsQueue: queue, graphicsQueueFamily: selection.graphicsQueueFamily)
    }
}
#endif
