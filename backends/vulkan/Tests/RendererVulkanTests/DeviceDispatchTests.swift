import Testing
import Vulkan
import VulkanC

@testable import RendererVulkan

// The loader and returned commands see only the state borrowed by this one
// creation. Never dereference a real handle through these callbacks.
private struct Recording {
    var extensions: [String] = []
    var lookups: [String] = []
    var tags: [VkStructureType] = []
    var missing: String?
    var queues = 0
    var destroys = 0
}

@unsafe private func lookup(
    _ device: VkDevice?, _ name: UnsafePointer<CChar>?
) -> PFN_vkVoidFunction? {
    guard let device = unsafe device, let name = unsafe name else { return nil }
    let record = unsafe UnsafeMutableRawPointer(device).assumingMemoryBound(to: Recording.self)
    let command = unsafe String(cString: name)
    unsafe record.pointee.lookups.append(command)
    if unsafe record.pointee.missing == command { return nil }
    switch command {
    case "vkGetDeviceQueue":
        let get: PFN_vkGetDeviceQueue = { device, _, _, output in
            unsafe UnsafeMutableRawPointer(device!).assumingMemoryBound(to: Recording.self).pointee
                .queues += 1
            unsafe output?.pointee = device
        }
        return unsafe unsafeBitCast(get, to: PFN_vkVoidFunction.self)
    case "vkDeviceWaitIdle":
        let wait: PFN_vkDeviceWaitIdle = { _ in VK_SUCCESS }
        return unsafe unsafeBitCast(wait, to: PFN_vkVoidFunction.self)
    case "vkDestroyDevice":
        let destroy: PFN_vkDestroyDevice = { device, _ in
            unsafe UnsafeMutableRawPointer(device!).assumingMemoryBound(to: Recording.self).pointee
                .destroys += 1
        }
        return unsafe unsafeBitCast(destroy, to: PFN_vkVoidFunction.self)
    default:
        // These addresses are resolved but never called.
        return {}
    }
}

@unsafe private func instanceLookup(
    _ instance: VkInstance?, _ name: UnsafePointer<CChar>?
) -> PFN_vkVoidFunction? {
    guard let name = unsafe name else { return nil }
    switch unsafe String(cString: name) {
    case "vkGetDeviceProcAddr":
        let loader: PFN_vkGetDeviceProcAddr = unsafe lookup
        return unsafe unsafeBitCast(loader, to: PFN_vkVoidFunction.self)
    case "vkCreateDevice":
        let create: PFN_vkCreateDevice = { device, info, _, output in
            let state = unsafe UnsafeMutableRawPointer(device!).assumingMemoryBound(
                to: Recording.self)
            let info = unsafe info!.pointee
            for i in 0..<Int(unsafe info.enabledExtensionCount) {
                unsafe state.pointee.extensions.append(
                    String(cString: info.ppEnabledExtensionNames[i]!))
            }
            var node = unsafe info.pNext?.assumingMemoryBound(to: VkBaseInStructure.self)
            while let head = unsafe node {
                unsafe state.pointee.tags.append(head.pointee.sType)
                unsafe node = head.pointee.pNext
            }
            unsafe output?.pointee = device
            return VK_SUCCESS
        }
        return unsafe unsafeBitCast(create, to: PFN_vkVoidFunction.self)
    default: return nil
    }
}

@Test(arguments: VkRequirements.PresentationMode.allCases)
func deviceCreationThroughGeneratedDispatch(mode: VkRequirements.PresentationMode) {
    let timing: Set<String> = [
        VK.Ext.extPresentTiming, VK.Ext.khrPresentId2, VK.Ext.khrCalibratedTimestamps,
    ]
    for requested in [false, true] {
        let contract = VkRequirements.contract(for: mode).selectingTiming(available: timing) {
            requested
        }
        let timed = requested && mode == .androidSwapchain
        for missing in [nil, timed ? "vkGetCalibratedTimestampsKHR" : "vkQueueSubmit"] {
            var record = Recording(missing: missing)
            withUnsafeMutablePointer(to: &record) { pointer in
                let handle = OpaquePointer(pointer)
                let dispatch = unsafe VK.InstanceDispatch(
                    handle, commands: [.vkCreateDevice, .vkGetDeviceProcAddr],
                    loader: instanceLookup)
                let instance = unsafe VulkanInstanceLifetime(
                    adopting: handle, dispatch: dispatch, destroy: { _, _ in })
                let identity = unsafe VulkanDeviceIdentity(
                    properties: VkPhysicalDeviceProperties(),
                    driver: VkPhysicalDeviceDriverProperties())
                let selection = unsafe VulkanDeviceLifetime.PhysicalSelection(
                    instance: instance, contract: contract, physicalDevice: handle,
                    graphicsQueueFamily: 0, identity: identity)
                let device = unsafe VulkanDeviceLifetime.create(selection: selection)
                #expect((device != nil) == (missing == nil))
                if let device {
                    #expect(
                        (SwapchainCommands(device.dispatch) != nil) == (mode == .androidSwapchain))
                    #expect((PresentTimingCommands(device.dispatch) != nil) == timed)
                }
            }
            #expect(record.extensions == contract.deviceExtensions)
            #expect(record.lookups == contract.deviceCommands.map(\.rawValue))
            #expect(record.queues == (missing == nil ? 1 : 0))
            #expect(record.destroys == 1)
            #expect(
                record.tags.contains(
                    VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SWAPCHAIN_MAINTENANCE_1_FEATURES_KHR)
                    == (mode == .androidSwapchain))
            #expect(
                record.tags.contains(VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_TIMING_FEATURES_EXT)
                    == timed)
            #expect(
                record.tags.contains(VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_ID_2_FEATURES_KHR)
                    == timed)
        }
    }
}
