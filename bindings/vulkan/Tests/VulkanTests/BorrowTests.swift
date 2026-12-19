import Testing
import Vulkan
import VulkanC
import VulkanProbeC

@Suite struct VulkanBorrowTests {
    @Test func nestedPresentChainsDetachOnThrow() {
        enum Stop: Error { case done }
        var root = unsafe VkPresentInfoKHR()
        var times = unsafe VkPresentTimingsInfoEXT()
        var ids = unsafe VkPresentId2KHR()
        var fences = unsafe VkSwapchainPresentFenceInfoKHR()
        unsafe root.swapchainCount = 1
        unsafe times.swapchainCount = 1
        unsafe ids.swapchainCount = 1
        unsafe fences.swapchainCount = 1
        var surface = unsafe VkSurfaceCapabilities2KHR()
        var capability = unsafe VkPresentTimingSurfaceCapabilitiesEXT()
        var idSupport = unsafe VkSurfaceCapabilitiesPresentId2KHR()
        do {
            try withUnsafePointer(to: UInt64(73)) { id in
                unsafe ids.pPresentIds = id
                defer { unsafe ids.pPresentIds = nil }
                try unsafe VK.withInput(&root, &times, &ids, &fences) { input in
                    try unsafe VK.withOutput(&surface, &capability, &idSupport) { output in
                        let read = unsafe vk_probe_present(input.pointer)
                        let write = unsafe vk_probe_surface(output.pointer)
                        #expect(read == 0)
                        #expect(write == 0)
                        throw Stop.done
                    }
                }
            }
            Issue.record("expected throw")
        } catch Stop.done {
            let detached =
                unsafe root.pNext == nil && times.pNext == nil && ids.pNext == nil
                && surface.pNext == nil && capability.pNext == nil
            let written =
                unsafe capability.presentTimingSupported == 1 && idSupport.presentId2Supported == 1
            #expect(detached && written)
        } catch { Issue.record("unexpected error") }
    }

    @Test func arrayUnitsAndCounts() {
        #expect(vulkanCount(-1) == nil)
        #expect(vulkanCount(Int(UInt32.max)) == UInt32.max)
        #expect(vulkanCount(Int(UInt32.max) + 1) == nil)
        #expect(vulkanCount(2, matching: 1) == nil)
        let values: [UInt64] = [11, 13]
        let last = unsafe withVulkanArray(values.span) { count, pointer in
            #expect(count == 2)
            return unsafe pointer?[1]
        }
        #expect(last == 13)
        let empty: [UInt64] = []
        let cleared = unsafe withVulkanArray(empty.span) { count, pointer in
            unsafe count == 0 && pointer == nil
        }
        #expect(cleared == true)
    }

    @Test func modifierListReturnsOnlyWrittenValues() {
        let modifiers = unsafe drmModifiers { root in
            let list = unsafe root.pointee.pNext!.assumingMemoryBound(
                to: VkDrmFormatModifierPropertiesList2EXT.self)
            guard let entries = unsafe list.pointee.pDrmFormatModifierProperties else {
                unsafe list.pointee.drmFormatModifierCount = 3
                return
            }
            var entry = VkDrmFormatModifierProperties2EXT()
            entry.drmFormatModifier = 17
            unsafe entries.initialize(to: entry)
            unsafe list.pointee.drmFormatModifierCount = 1
        }
        #expect(modifiers.map(\.drmFormatModifier) == [17])
    }

    @Test func planeBindingsRequireEqualLengths() {
        var bindings = unsafe [VkBindImageMemoryInfo(), VkBindImageMemoryInfo()]
        var planes = unsafe [VkBindImagePlaneMemoryInfo()]
        let rejected = unsafe VK.withPlaneBindings(&bindings, planes: &planes) { _, _ in true }
        #expect(rejected == nil)
        unsafe planes.append(VkBindImagePlaneMemoryInfo())
        let linked = unsafe VK.withPlaneBindings(&bindings, planes: &planes) { count, head in
            unsafe count == 2 && head.pointer[0].sType == VK_STRUCTURE_TYPE_BIND_IMAGE_MEMORY_INFO
                && head.pointer[0].pNext != nil && head.pointer[0].pNext != head.pointer[1].pNext
        }
        let detached = unsafe bindings.allSatisfy { unsafe $0.pNext == nil }
        let tagged = unsafe planes.allSatisfy {
            unsafe $0.sType == VK_STRUCTURE_TYPE_BIND_IMAGE_PLANE_MEMORY_INFO && $0.pNext == nil
        }
        #expect(linked == true && detached && tagged)
    }
}
