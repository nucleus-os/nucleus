#if os(Linux)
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

private let minimumVersion: UInt32 = (1 << 22) | (4 << 12)

func openAdapter(renderDevice: UInt64) throws(GPUError) -> VulkanDeviceLifetime {
    let base = VK.loadBaseDispatch()
    var app = unsafe VkApplicationInfo()
    unsafe app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO
    unsafe app.apiVersion = minimumVersion
    var info = unsafe VkInstanceCreateInfo()
    unsafe info.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO
    var handle: VkInstance?
    let created = withUnsafePointer(to: &app) { pointer in
        unsafe info.pApplicationInfo = pointer
        return unsafe base.vkCreateInstance!(&info, nil, &handle)
    }
    try checked(created, "Vulkan 1.4 instance")
    let api = unsafe VK.InstanceDispatch(handle!, loader: base.vkGetInstanceProcAddr)
    let instance = unsafe VulkanInstanceLifetime(adopting: handle!, dispatch: api)
    let devices: [VkPhysicalDevice?]? = unsafe VkEnumerate.array { count, out in
        unsafe api.vkEnumeratePhysicalDevices!(instance.handle, count, out)
    }
    for i in 0..<(unsafe devices?.count ?? 0) {
        guard let physical = unsafe devices?[i] else { continue }
        var drm = unsafe VkPhysicalDeviceDrmPropertiesEXT()
        unsafe drm.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRM_PROPERTIES_EXT
        var props = unsafe VkPhysicalDeviceProperties2()
        unsafe props.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2
        withUnsafeMutablePointer(to: &drm) {
            unsafe props.pNext = UnsafeMutableRawPointer($0)
            unsafe api.vkGetPhysicalDeviceProperties2!(physical, &props)
        }
        guard unsafe drm.hasRender != 0 else { continue }
        let major = unsafe UInt64(drm.renderMajor)
        let minor = unsafe UInt64(drm.renderMinor)
        let number = (major << 8) | (minor & 255) | ((minor & ~255) << 12)
        let primary =
            unsafe drm.hasPrimary != 0
            && UInt64(drm.primaryMajor) << 8 | UInt64(drm.primaryMinor) == renderDevice
        guard primary || number == renderDevice else { continue }
        guard unsafe props.properties.apiVersion >= minimumVersion else {
            throw .deviceUnavailable("The selected DRM node requires Vulkan 1.4")
        }
        return try unsafe createDevice(instance, physical)
    }
    throw .deviceUnavailable("No Vulkan adapter for DRM render device \(renderDevice)")
}

@unsafe private func createDevice(_ instance: VulkanInstanceLifetime, _ gpu: VkPhysicalDevice)
    throws(GPUError) -> VulkanDeviceLifetime
{
    let api = instance.dispatch
    var count: UInt32 = 0
    unsafe api.vkGetPhysicalDeviceQueueFamilyProperties!(gpu, &count, nil)
    var queues = [VkQueueFamilyProperties](repeating: VkQueueFamilyProperties(), count: Int(count))
    unsafe api.vkGetPhysicalDeviceQueueFamilyProperties!(gpu, &count, &queues)
    guard
        let family = queues.firstIndex(where: {
            $0.queueFlags & VK_QUEUE_GRAPHICS_BIT.rawValue != 0
        })
    else {
        throw .deviceUnavailable("No graphics queue")
    }
    let names = [
        "VK_EXT_external_memory_dma_buf", "VK_EXT_image_drm_format_modifier",
        "VK_KHR_external_memory_fd", "VK_KHR_external_semaphore_fd",
        "VK_EXT_queue_family_foreign", "VK_EXT_physical_device_drm",
    ]
    let params = Parameters()
    defer { withExtendedLifetime(params) {} }
    let v14 = unsafe params.copy(VkPhysicalDeviceVulkan14Features())
    unsafe v14.pointee.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_4_FEATURES
    let v13 = unsafe params.copy(VkPhysicalDeviceVulkan13Features())
    unsafe v13.pointee.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES
    unsafe v13.pointee.pNext = UnsafeMutableRawPointer(v14)
    let v12 = unsafe params.copy(VkPhysicalDeviceVulkan12Features())
    unsafe v12.pointee.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES
    unsafe v12.pointee.pNext = UnsafeMutableRawPointer(v13)
    let v11 = unsafe params.copy(VkPhysicalDeviceVulkan11Features())
    unsafe v11.pointee.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES
    unsafe v11.pointee.pNext = UnsafeMutableRawPointer(v12)
    var features = unsafe VkPhysicalDeviceFeatures2()
    unsafe features.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2
    unsafe features.pNext = UnsafeMutableRawPointer(v11)
    unsafe api.vkGetPhysicalDeviceFeatures2!(gpu, &features)
    let required = unsafe [
        ("shaderDrawParameters", v11.pointee.shaderDrawParameters),
        ("timelineSemaphore", v12.pointee.timelineSemaphore),
        ("bufferDeviceAddress", v12.pointee.bufferDeviceAddress),
        ("descriptorIndexing", v12.pointee.descriptorIndexing),
        ("dynamicRendering", v13.pointee.dynamicRendering),
        ("synchronization2", v13.pointee.synchronization2),
        ("pushDescriptor", v14.pointee.pushDescriptor),
    ]
    for (name, value) in required where value == 0 { throw .deviceUnavailable("Missing \(name)") }
    // Enable only the features the backend requires.
    unsafe v11.pointee = VkPhysicalDeviceVulkan11Features()
    unsafe v11.pointee.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES
    unsafe v11.pointee.pNext = UnsafeMutableRawPointer(v12)
    unsafe v11.pointee.shaderDrawParameters = 1
    unsafe v12.pointee = VkPhysicalDeviceVulkan12Features()
    unsafe v12.pointee.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES
    unsafe v12.pointee.pNext = UnsafeMutableRawPointer(v13)
    unsafe v12.pointee.timelineSemaphore = 1
    unsafe v12.pointee.bufferDeviceAddress = 1
    unsafe v12.pointee.descriptorIndexing = 1
    unsafe v13.pointee = VkPhysicalDeviceVulkan13Features()
    unsafe v13.pointee.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES
    unsafe v13.pointee.pNext = UnsafeMutableRawPointer(v14)
    unsafe v13.pointee.dynamicRendering = 1
    unsafe v13.pointee.synchronization2 = 1
    unsafe v14.pointee = VkPhysicalDeviceVulkan14Features()
    unsafe v14.pointee.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_4_FEATURES
    unsafe v14.pointee.pushDescriptor = 1
    var queue = unsafe VkDeviceQueueCreateInfo()
    unsafe queue.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO
    unsafe queue.queueFamilyIndex = UInt32(family)
    unsafe queue.queueCount = 1
    unsafe queue.pQueuePriorities = UnsafePointer(params.copy(Float(1)))
    var info = unsafe VkDeviceCreateInfo()
    unsafe info.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO
    unsafe info.pNext = UnsafeRawPointer(v11)
    unsafe info.queueCreateInfoCount = 1
    unsafe info.pQueueCreateInfos = UnsafePointer(params.copy(queue))
    var device: VkDevice?
    let result = unsafe withCStringArray(names) { pointers, count in
        unsafe info.ppEnabledExtensionNames = pointers
        unsafe info.enabledExtensionCount = count
        return unsafe api.vkCreateDevice!(gpu, &info, nil, &device)
    }
    try checked(result, "Device with \(names.joined(separator: ", "))")
    let dispatch = unsafe VK.DeviceDispatch(device!, loader: api.vkGetDeviceProcAddr!)
    var graphics: VkQueue?
    unsafe dispatch.vkGetDeviceQueue!(device!, UInt32(family), 0, &graphics)
    return unsafe VulkanDeviceLifetime(
        adopting: device!, dispatch: dispatch, instance: instance,
        physicalDevice: gpu, graphicsQueue: graphics!, graphicsQueueFamily: UInt32(family))
}
#endif
