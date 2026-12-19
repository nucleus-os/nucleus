import Testing
import Vulkan
import VulkanC
import VulkanProbeC

@Test func cStringArrayBorrowsEveryStringForTheBody() {
    unsafe withCStringArray([]) { pointers, count in
        let pointersAreNil = unsafe pointers == nil
        #expect(pointersAreNil)
        #expect(count == 0)
    }

    unsafe withCStringArray(["VK_ONLY"]) { pointers, count in
        #expect(count == 1)
        let decoded = unsafe pointers.map {
            unsafe String(cString: $0[0]!)
        }
        #expect(decoded == "VK_ONLY")
    }

    let strings = ["VK_ONE", "VK_TWO", "Vulkan-λ"]
    unsafe withCStringArray(strings) { pointers, count in
        #expect(count == UInt32(strings.count))
        guard let pointers = unsafe pointers else {
            Issue.record("nonempty input must provide a pointer table")
            return
        }
        for index in strings.indices {
            let decoded = unsafe String(cString: pointers[index]!)
            #expect(decoded == strings[index])
        }
    }
}

@Test func importerAgreesWithCompiledC() {
    unsafe #expect(MemoryLayout<VkApplicationInfo>.size == vk_probe_size())
    unsafe #expect(MemoryLayout<VkApplicationInfo>.alignment == vk_probe_alignment())
    unsafe #expect(MemoryLayout<VkApplicationInfo>.offset(of: \.apiVersion) == vk_probe_offset())
    unsafe #expect(MemoryLayout<VkImage>.size == vk_probe_handle())
    #expect(VK.StructureType.applicationInfo.rawValue == vk_probe_tag())
    #expect(VK.PipelineStageFlags2.copyBit.rawValue == vk_probe_mask())
    let bits = vk_probe_color({ $0 ^ 0x8000_0000 }, 0x1234_5678)
    #expect(bits == 0x9234_5678)
}

@Test func aliasUsesItsOwnLoaderName() {
    let dispatch = unsafe VK.DeviceDispatch(nil, commands: [.vkBindBufferMemory2KHR]) { _, name in
        guard let name = unsafe name, unsafe String(cString: name) == "vkBindBufferMemory2KHR"
        else { return nil }
        return {}
    }
    let canonical = unsafe dispatch.vkBindBufferMemory2 != nil
    let alias = unsafe dispatch.vkBindBufferMemory2KHR != nil
    #expect(!canonical && alias)
}

@Test func resultClassification() {
    #expect(VK.Result.success.rawValue == 0)
    #expect(VK.Result.success.isSuccess)
    #expect(VK.Result.errorOutOfHostMemory.isError)
}

@Test func featureLevelsPresent() {
    #expect(VK.featureLevels.contains { $0.name == "VK_VERSION_1_0" })
}

@Test func extensionInventory() {
    #expect(VK.Ext.khrSwapchain == "VK_KHR_swapchain")
}

@Test func typedHandlesAndOptionSets() {
    let instance = unsafe VK.Instance(OpaquePointer(bitPattern: 1)!)
    let rawSize = unsafe MemoryLayout<VkInstance>.size
    #expect(MemoryLayout<VK.Instance>.size == rawSize)
    let duplicate = unsafe VK.Instance(instance.raw)
    #expect(instance == duplicate)
    // Dispatch tables are typed structs; just confirm the type composes.
    let empty: VK.QueryPoolCreateFlags = []
    #expect(empty.rawValue == 0)
}
