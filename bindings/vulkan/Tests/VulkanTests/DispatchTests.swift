import Testing
import Vulkan
import VulkanC
import VulkanProbeC

@Test func enumerationRetriesAndKeepsOnlyWrittenValues() throws {
    var calls = 0
    let values: [UInt32] = try unsafe VkEnumerate.array("probe") { count, out in
        calls += 1
        switch calls {
        case 1: return VK_INCOMPLETE
        case 2, 4:
            unsafe count.pointee = calls == 2 ? 1 : 3
            return VK_SUCCESS
        case 3:
            unsafe out!.initialize(to: 1)
            return VK_INCOMPLETE
        default:
            unsafe out!.initialize(to: 42)
            unsafe count.pointee = 1
            return VK_SUCCESS
        }
    }
    #expect(calls == 5)
    #expect(values == [42])
    let empty: [UInt32] = try unsafe VkEnumerate.array("empty") { _, _ in VK_SUCCESS }
    #expect(empty.isEmpty)
}

@Test func enumerationRejectsOverclaimAndPreservesFailure() {
    for fail in [false, true] {
        do {
            let _: [UInt32] = try unsafe VkEnumerate.array("probe") { count, out in
                if unsafe out == nil {
                    unsafe count.pointee = 1
                    return VK_SUCCESS
                }
                unsafe count.pointee = 2
                return fail ? VkResult(rawValue: -12345678) : VK_SUCCESS
            }
            Issue.record("invalid enumeration succeeded")
        } catch {
            let expected: VkEnumerationError =
                fail
                ? .driver(command: "probe", result: -12345678)
                : .invalidCount(command: "probe", capacity: 1, returned: 2)
            #expect(error == expected)
        }
    }
}

@Test func writableFeatureBorrowEndsOnThrow() {
    enum Stop: Error { case done }
    var core12 = unsafe VkPhysicalDeviceVulkan12Features()
    var core13 = unsafe VkPhysicalDeviceVulkan13Features()
    var optional = unsafe VkPhysicalDevicePresentId2FeaturesKHR()
    do {
        try VulkanFeatureChain.withRoot { root in
            try unsafe root.withNode(&optional, enabled: false) { root in
                try unsafe root.withNode(&core12) { chain in
                    try unsafe chain.withNode(&core13) { chain in
                        let status = unsafe chain.query { unsafe vk_probe_features($0) }
                        #expect(status == 0)
                        throw Stop.done
                    }
                }
            }
        }
    } catch Stop.done {
        #expect(unsafe core12.timelineSemaphore == 1)
        #expect(unsafe core12.pNext == nil)
        #expect(unsafe core13.pNext == nil)
        #expect(unsafe optional.pNext == nil)
    } catch { Issue.record(error) }
}

// A fake handle borrows a stack counter for this test. The loader returns
// C functions with the exact signature of each selected command.
private struct Calls {
    var alternate = false
    var lookups = 0
    var destroyed = 0
}

@unsafe private func loadDevice(
    _ device: VkDevice?, _ name: UnsafePointer<CChar>?
) -> PFN_vkVoidFunction? {
    guard let device = unsafe device, let name = unsafe name else { return nil }
    let state = unsafe UnsafeMutableRawPointer(device).assumingMemoryBound(to: Calls.self)
    unsafe state.pointee.lookups += 1
    switch unsafe String(cString: name) {
    case "vkDeviceWaitIdle":
        let first: PFN_vkDeviceWaitIdle = { _ in VK_SUCCESS }
        let second: PFN_vkDeviceWaitIdle = { _ in VK_ERROR_DEVICE_LOST }
        return unsafe unsafeBitCast(
            state.pointee.alternate ? second : first, to: PFN_vkVoidFunction.self)
    case "vkDestroyDevice":
        let destroy: PFN_vkDestroyDevice = { handle, _ in
            unsafe UnsafeMutableRawPointer(handle!).assumingMemoryBound(to: Calls.self).pointee
                .destroyed += 1
        }
        return unsafe unsafeBitCast(destroy, to: PFN_vkVoidFunction.self)
    default: return nil
    }
}

@Test func resolveOnlySelectedCommandsOncePerOwner() {
    for alternate in [false, true] {
        var counts = Calls(alternate: alternate)
        withUnsafeMutablePointer(to: &counts) { state in
            let handle = OpaquePointer(state)
            let table = unsafe VK.DeviceDispatch(
                handle, commands: [.vkDeviceWaitIdle, .vkDeviceWaitIdle], loader: loadDevice)
            #expect(table.firstMissing == nil)
            let excluded = unsafe table.vkDestroyDevice == nil
            #expect(excluded)
            for _ in 0..<5 {
                let result = unsafe table.vkDeviceWaitIdle!(handle)
                #expect(result == (alternate ? VK_ERROR_DEVICE_LOST : VK_SUCCESS))
            }
        }
        #expect(counts.lookups == 1)
    }
}

@Test func partialResolutionKeepsCleanupAvailable() {
    var counts = Calls()
    withUnsafeMutablePointer(to: &counts) { state in
        let handle = OpaquePointer(state)
        let table = unsafe VK.DeviceDispatch(
            handle,
            commands: [.vkGetDeviceQueue, .vkQueueSubmit, .vkDestroyDevice], loader: loadDevice)
        #expect(table.firstMissing == .vkGetDeviceQueue)
        unsafe table.vkDestroyDevice?(handle, nil)
    }
    #expect(counts.lookups == 3)
    #expect(counts.destroyed == 1)
}

@Test func instanceResolutionUsesParentAndAliasSpelling() {
    var count = 0
    withUnsafeMutablePointer(to: &count) { counter in
        let instance = OpaquePointer(counter)
        let dispatch = unsafe VK.InstanceDispatch(
            instance,
            commands: [.vkGetPhysicalDeviceFeatures2KHR, .vkGetPhysicalDeviceFeatures2KHR]
        ) { parent, name in
            guard let parent = unsafe parent, let name = unsafe name,
                unsafe String(cString: name) == "vkGetPhysicalDeviceFeatures2KHR"
            else { return nil }
            unsafe UnsafeMutableRawPointer(parent).assumingMemoryBound(to: Int.self).pointee += 1
            return {}
        }
        #expect(dispatch.firstMissing == nil)
        let core = unsafe dispatch.vkGetPhysicalDeviceFeatures2 != nil
        let alias = unsafe dispatch.vkGetPhysicalDeviceFeatures2KHR != nil
        #expect(alias && !core)
    }
    #expect(count == 1)
}
