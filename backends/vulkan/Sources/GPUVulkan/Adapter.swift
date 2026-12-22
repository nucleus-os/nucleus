#if os(Linux) || os(Android)
internal import Vulkan
internal import VulkanC
internal import GPUCore

// Vulkan borrows nested structures for one call. Keep typed copies alive for
// exactly the scope of that call, including arrays and extension chains.
final class Parameters {
    private var cleanup: [() -> Void] = []
    deinit { for release in cleanup { release() } }

    @unsafe func copy<T: BitwiseCopyable>(_ value: T) -> UnsafeMutablePointer<T> {
        let p = UnsafeMutablePointer<T>.allocate(capacity: 1)
        unsafe p.initialize(to: value)
        cleanup.append { unsafe p.deallocate() }
        return unsafe p
    }

    @unsafe func array<T: BitwiseCopyable>(_ values: [T]) -> UnsafePointer<T> {
        precondition(!values.isEmpty)
        let p = UnsafeMutablePointer<T>.allocate(capacity: values.count)
        values.withUnsafeBufferPointer {
            unsafe p.initialize(from: $0.baseAddress!, count: $0.count)
        }
        cleanup.append { unsafe p.deallocate() }
        return unsafe UnsafePointer(p)
    }
}

func checked(_ result: VkResult, _ operation: String) throws(GPUError) {
    guard result == VK_SUCCESS else {
        throw .deviceUnavailable("\(operation) failed (VkResult \(result.rawValue))")
    }
}

/// Android's floor is its window renderer's.
#if os(Android)
private let minimumVersion: UInt32 = (1 << 22) | (3 << 12)
#else
private let minimumVersion: UInt32 = (1 << 22) | (4 << 12)
#endif

/// The process's one Vulkan instance, which every device opens on and which
/// lives as long as the process. Destroying a process's last instance unloads
/// its drivers, and glibc never returns the static TLS a driver such as
/// NVIDIA's takes each time it loads again: a process that opened and dropped
/// about ten devices, each on an instance of its own, could load no driver.
private let processInstance = Result { () throws(GPUError) in try makeInstance() }

private func physicalDevices(_ instance: VulkanInstanceLifetime) throws(GPUError)
    -> [VkPhysicalDevice]
{
    guard let enumerate = unsafe instance.dispatch.vkEnumeratePhysicalDevices else {
        throw .deviceUnavailable("Incomplete Vulkan dispatch")
    }
    do {
        return unsafe try VkEnumerate.array(
            VK.InstanceDispatch.Command.vkEnumeratePhysicalDevices.rawValue
        ) { count, out in
            unsafe enumerate(instance.handle, count, out)
        }.compactMap { unsafe $0 }
    } catch {
        throw .deviceUnavailable("\(error)")
    }
}

#if os(Android)
/// Open the GPU the window draws on, by the identifier its driver gives it.
func openAdapter(deviceUUID: [UInt8]) throws(GPUError) -> (
    VulkanDeviceLifetime, VkPhysicalDeviceProperties
) {
    let instance = try processInstance.get()
    guard
        let vkGetPhysicalDeviceProperties2 = unsafe instance.dispatch.vkGetPhysicalDeviceProperties2
    else { throw .deviceUnavailable("Incomplete Vulkan dispatch") }
    for unsafe physical in unsafe try physicalDevices(instance) {
        var identity = unsafe VkPhysicalDeviceIDProperties()
        var props = unsafe VkPhysicalDeviceProperties2()
        unsafe VK.withOutput(&props, &identity) {
            unsafe vkGetPhysicalDeviceProperties2(physical, $0.pointer)
        }
        guard withUnsafeBytes(of: unsafe identity.deviceUUID, { unsafe Array($0) }) == deviceUUID
        else { continue }
        guard unsafe VK.supportsVersion(props.properties.apiVersion, minimum: minimumVersion) else {
            throw .deviceUnavailable("The window's GPU requires Vulkan 1.3")
        }
        return (try unsafe createDevice(instance, physical), unsafe props.properties)
    }
    throw .deviceUnavailable("No Vulkan adapter matches the window's")
}
#else
func openAdapter(renderDevice: UInt64) throws(GPUError) -> (
    VulkanDeviceLifetime, VkPhysicalDeviceProperties
) {
    let instance = try processInstance.get()
    guard
        let vkGetPhysicalDeviceProperties2 = unsafe instance.dispatch.vkGetPhysicalDeviceProperties2
    else { throw .deviceUnavailable("Incomplete Vulkan dispatch") }
    let devices = unsafe try physicalDevices(instance)
    var seen: [String] = []
    for unsafe physical in unsafe devices {
        var drm = unsafe VkPhysicalDeviceDrmPropertiesEXT()
        var props = unsafe VkPhysicalDeviceProperties2()
        unsafe VK.withOutput(&props, &drm) {
            unsafe vkGetPhysicalDeviceProperties2(physical, $0.pointer)
        }
        seen.append(unsafe describe(props.properties, drm))
        guard unsafe drm.hasRender != 0 else { continue }
        let major = unsafe UInt64(drm.renderMajor)
        let minor = unsafe UInt64(drm.renderMinor)
        let number = (major << 8) | (minor & 255) | ((minor & ~255) << 12)
        let primary =
            unsafe drm.hasPrimary != 0
            && UInt64(drm.primaryMajor) << 8 | UInt64(drm.primaryMinor) == renderDevice
        guard primary || number == renderDevice else { continue }
        guard unsafe VK.supportsVersion(props.properties.apiVersion, minimum: minimumVersion) else {
            throw .deviceUnavailable("The selected DRM node requires Vulkan 1.4")
        }
        return (try unsafe createDevice(instance, physical), unsafe props.properties)
    }
    throw .deviceUnavailable(
        """
        No Vulkan adapter for DRM render device \(renderDevice >> 8 & 0xfff):\
        \(renderDevice & 0xff | renderDevice >> 12 & ~0xff) among \(seen.count) devices\
        \(seen.isEmpty ? "" : ": " + seen.joined(separator: "; "))
        """)
}

/// A device's name and its DRM nodes as major:minor, for an error that names
/// the devices Vulkan listed.
private func describe(
    _ properties: VkPhysicalDeviceProperties, _ drm: VkPhysicalDeviceDrmPropertiesEXT
) -> String {
    let name = withUnsafeBytes(of: properties.deviceName) { bytes in
        unsafe String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
    var nodes = ""
    if unsafe drm.hasPrimary != 0 {
        unsafe nodes += " primary \(drm.primaryMajor):\(drm.primaryMinor)"
    }
    if unsafe drm.hasRender != 0 {
        unsafe nodes += " render \(drm.renderMajor):\(drm.renderMinor)"
    }
    return name + nodes
}
#endif

/// Create an instance with the entry points devices need.
private func makeInstance() throws(GPUError) -> VulkanInstanceLifetime {
    let base = VK.loadBaseDispatch()
    if let missing = base.firstMissing {
        throw .deviceUnavailable("Missing \(missing.rawValue)")
    }
    guard let vkEnumerateInstanceVersion = unsafe base.vkEnumerateInstanceVersion,
        let vkCreateInstance = unsafe base.vkCreateInstance
    else { throw .deviceUnavailable("Incomplete Vulkan dispatch") }
    var version: UInt32 = 0
    try checked(unsafe vkEnumerateInstanceVersion(&version), "vkEnumerateInstanceVersion")
    guard VK.supportsVersion(version, minimum: minimumVersion) else {
        throw .deviceUnavailable("The Vulkan loader is older than the required version")
    }
    var app = unsafe VkApplicationInfo()
    unsafe app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO
    unsafe app.apiVersion = minimumVersion
    var info = unsafe VkInstanceCreateInfo()
    unsafe info.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO
    var handle: VkInstance?
    let created = withUnsafePointer(to: &app) { pointer in
        unsafe info.pApplicationInfo = pointer
        return unsafe vkCreateInstance(&info, nil, &handle)
    }
    try checked(created, "vkCreateInstance")
    guard let handle = unsafe handle else {
        throw .deviceUnavailable("vkCreateInstance returned no instance")
    }
    let api = unsafe VK.InstanceDispatch(
        handle,
        commands: [
            .vkDestroyInstance, .vkCreateDevice, .vkGetDeviceProcAddr, .vkEnumeratePhysicalDevices,
            .vkEnumerateDeviceExtensionProperties,
            .vkGetPhysicalDeviceProperties2,
            .vkGetPhysicalDeviceQueueFamilyProperties, .vkGetPhysicalDeviceMemoryProperties,
            .vkGetPhysicalDeviceFeatures2, .vkGetPhysicalDeviceFormatProperties2,
            .vkGetPhysicalDeviceImageFormatProperties2,
        ], loader: base.vkGetInstanceProcAddr)
    if let missing = api.firstMissing {
        unsafe (api.vkDestroyInstance ?? vkDestroyInstance)(handle, nil)
        throw .deviceUnavailable("Missing \(missing.rawValue)")
    }
    guard let destroyInstance = unsafe api.vkDestroyInstance else {
        unsafe vkDestroyInstance(handle, nil)
        throw .deviceUnavailable("Missing vkDestroyInstance")
    }
    return unsafe VulkanInstanceLifetime(adopting: handle, dispatch: api, destroy: destroyInstance)
}

/// Keep requested bits separate from the device's writable query results.
@safe private struct AdapterFeatures {
    var v11 = unsafe VkPhysicalDeviceVulkan11Features()
    var v12 = unsafe VkPhysicalDeviceVulkan12Features()
    var v13 = unsafe VkPhysicalDeviceVulkan13Features()
    var v14 = unsafe VkPhysicalDeviceVulkan14Features()

    mutating func withChain<R>(_ body: (inout VulkanFeatureChain) -> R) -> R {
        VulkanFeatureChain.withRoot { root in
            #if os(Android)
            unsafe Self.withCore(&root, &v11, &v12, &v13, body)
            #else
            unsafe root.withNode(&v14) { chain in
                unsafe Self.withCore(&chain, &v11, &v12, &v13, body)
            }
            #endif
        }
    }

    private static func withCore<R>(
        _ chain: inout VulkanFeatureChain, _ v11: inout VkPhysicalDeviceVulkan11Features,
        _ v12: inout VkPhysicalDeviceVulkan12Features,
        _ v13: inout VkPhysicalDeviceVulkan13Features, _ body: (inout VulkanFeatureChain) -> R
    ) -> R {
        unsafe chain.withNode(&v13) { chain in
            unsafe chain.withNode(&v12) { chain in
                unsafe chain.withNode(&v11, body)
            }
        }
    }
}

@unsafe private func extensions(_ instance: VulkanInstanceLifetime, _ gpu: VkPhysicalDevice)
    throws(GPUError) -> Set<String>
{
    guard let enumerate = unsafe instance.dispatch.vkEnumerateDeviceExtensionProperties else {
        throw .deviceUnavailable("Incomplete Vulkan dispatch")
    }
    do {
        let properties = unsafe try VkEnumerate.array(
            VK.InstanceDispatch.Command.vkEnumerateDeviceExtensionProperties.rawValue
        ) { count, out in
            unsafe enumerate(gpu, nil, count, out)
        }
        return Set(
            properties.map { property in
                withUnsafeBytes(of: property.extensionName) { bytes in
                    unsafe String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                }
            })
    } catch {
        throw .deviceUnavailable("\(error)")
    }
}

@unsafe private func createDevice(_ instance: VulkanInstanceLifetime, _ gpu: VkPhysicalDevice)
    throws(GPUError) -> VulkanDeviceLifetime
{
    let api = instance.dispatch
    guard
        let vkGetPhysicalDeviceQueueFamilyProperties =
            unsafe api.vkGetPhysicalDeviceQueueFamilyProperties,
        let vkGetPhysicalDeviceFeatures2 = unsafe api.vkGetPhysicalDeviceFeatures2,
        let vkCreateDevice = unsafe api.vkCreateDevice,
        let vkGetDeviceProcAddr = unsafe api.vkGetDeviceProcAddr
    else { throw .deviceUnavailable("Incomplete Vulkan dispatch") }
    var count: UInt32 = 0
    unsafe vkGetPhysicalDeviceQueueFamilyProperties(gpu, &count, nil)
    var queues = [VkQueueFamilyProperties](repeating: VkQueueFamilyProperties(), count: Int(count))
    unsafe vkGetPhysicalDeviceQueueFamilyProperties(gpu, &count, &queues)
    guard
        let family = queues.firstIndex(where: {
            $0.queueFlags & VK_QUEUE_GRAPHICS_BIT.rawValue != 0
        })
    else {
        throw .deviceUnavailable("No graphics queue")
    }
    #if os(Android)
    let names = [
        "VK_ANDROID_external_memory_android_hardware_buffer", "VK_EXT_queue_family_foreign",
        "VK_KHR_external_semaphore_fd",
    ]
    #else
    let names = [
        "VK_EXT_external_memory_dma_buf", "VK_EXT_image_drm_format_modifier",
        "VK_KHR_external_memory_fd", "VK_KHR_external_semaphore_fd",
        "VK_EXT_queue_family_foreign", "VK_EXT_physical_device_drm",
    ]
    #endif
    let offered = unsafe try extensions(instance, gpu)
    let absent = names.filter { !offered.contains($0) }
    guard absent.isEmpty else {
        throw .deviceUnavailable("Missing \(absent.joined(separator: ", "))")
    }
    var supported = AdapterFeatures()
    supported.withChain { chain in
        unsafe chain.query { unsafe vkGetPhysicalDeviceFeatures2(gpu, $0) }
    }
    var required = unsafe [
        ("shaderDrawParameters", supported.v11.shaderDrawParameters),
        ("timelineSemaphore", supported.v12.timelineSemaphore),
        ("bufferDeviceAddress", supported.v12.bufferDeviceAddress),
        ("dynamicRendering", supported.v13.dynamicRendering),
        ("synchronization2", supported.v13.synchronization2),
    ]
    #if !os(Android)
    unsafe required += [
        ("descriptorIndexing", supported.v12.descriptorIndexing)
    ]
    #endif
    for (name, value) in required where value == 0 { throw .deviceUnavailable("Missing \(name)") }
    var enabled = AdapterFeatures()
    unsafe enabled.v11.shaderDrawParameters = 1
    unsafe enabled.v12.timelineSemaphore = 1
    unsafe enabled.v12.bufferDeviceAddress = 1
    unsafe enabled.v13.dynamicRendering = 1
    unsafe enabled.v13.synchronization2 = 1
    #if !os(Android)
    unsafe enabled.v12.descriptorIndexing = 1
    #endif
    var device: VkDevice?
    let priority: Float = 1
    let result = enabled.withChain { chain in
        unsafe chain.enable { features in
            withUnsafePointer(to: priority) { priority in
                var queue = unsafe VkDeviceQueueCreateInfo()
                unsafe queue.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO
                unsafe queue.queueFamilyIndex = UInt32(family)
                unsafe queue.queueCount = 1
                unsafe queue.pQueuePriorities = priority
                return withUnsafePointer(to: &queue) { queue in
                    unsafe withCStringArray(names) { pointers, count in
                        var info = unsafe VkDeviceCreateInfo()
                        unsafe info.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO
                        unsafe info.pNext = UnsafeRawPointer(features)
                        unsafe info.queueCreateInfoCount = 1
                        unsafe info.pQueueCreateInfos = queue
                        unsafe info.ppEnabledExtensionNames = pointers
                        unsafe info.enabledExtensionCount = count
                        return unsafe vkCreateDevice(gpu, &info, nil, &device)
                    }
                }
            }
        }
    }
    try checked(result, "vkCreateDevice")
    guard let device = unsafe device else {
        throw .deviceUnavailable("vkCreateDevice returned no device")
    }
    #if os(Android)
    let sharing: [VK.DeviceDispatch.Command] = [
        .vkGetAndroidHardwareBufferPropertiesANDROID
    ]
    #else
    let sharing: [VK.DeviceDispatch.Command] = [
        .vkGetImageDrmFormatModifierPropertiesEXT, .vkGetImageSubresourceLayout,
        .vkGetMemoryFdKHR,
    ]
    #endif
    let dispatch = unsafe VK.DeviceDispatch(
        device,
        commands: sharing + [
            .vkDestroyDevice, .vkDeviceWaitIdle, .vkGetDeviceQueue, .vkQueueSubmit2,
            .vkAllocateMemory, .vkFreeMemory, .vkMapMemory, .vkUnmapMemory,
            .vkCreateBuffer, .vkDestroyBuffer, .vkGetBufferMemoryRequirements, .vkBindBufferMemory,
            .vkCreateImage, .vkDestroyImage, .vkGetImageMemoryRequirements, .vkBindImageMemory,
            .vkCreateImageView, .vkDestroyImageView, .vkGetSemaphoreFdKHR,
            .vkCreateSemaphore, .vkDestroySemaphore, .vkGetSemaphoreCounterValue, .vkWaitSemaphores,
            .vkCreateCommandPool, .vkDestroyCommandPool, .vkAllocateCommandBuffers,
            .vkBeginCommandBuffer, .vkEndCommandBuffer, .vkCmdBeginRendering, .vkCmdEndRendering,
            .vkCmdPipelineBarrier2, .vkCmdBindPipeline,
            .vkCmdSetFrontFace, .vkCmdSetPrimitiveTopology, .vkCmdSetScissor, .vkCmdSetViewport,
            .vkCmdBindIndexBuffer, .vkCmdDraw, .vkCmdDrawIndexed, .vkCreateGraphicsPipelines,
            .vkDestroyPipeline, .vkCreatePipelineLayout, .vkDestroyPipelineLayout,
            .vkCreateDescriptorSetLayout, .vkDestroyDescriptorSetLayout,
            .vkCreateDescriptorPool, .vkDestroyDescriptorPool, .vkResetDescriptorPool,
            .vkAllocateDescriptorSets, .vkUpdateDescriptorSets, .vkCmdBindDescriptorSets,
            .vkCreateShaderModule, .vkDestroyShaderModule,
        ], loader: vkGetDeviceProcAddr)
    if let missing = dispatch.firstMissing {
        unsafe (dispatch.vkDestroyDevice ?? vkDestroyDevice)(device, nil)
        throw .deviceUnavailable("Missing \(missing.rawValue)")
    }
    var graphics: VkQueue?
    if let getQueue = unsafe dispatch.vkGetDeviceQueue {
        unsafe getQueue(device, UInt32(family), 0, &graphics)
    }
    guard let graphics = unsafe graphics,
        let destroy = unsafe dispatch.vkDestroyDevice
    else {
        unsafe (dispatch.vkDestroyDevice ?? vkDestroyDevice)(device, nil)
        throw .deviceUnavailable("vkGetDeviceQueue returned no queue")
    }
    return unsafe VulkanDeviceLifetime(
        adopting: device, dispatch: dispatch, destroy: destroy, instance: instance,
        physicalDevice: gpu, graphicsQueue: graphics, graphicsQueueFamily: UInt32(family))
}
#endif
