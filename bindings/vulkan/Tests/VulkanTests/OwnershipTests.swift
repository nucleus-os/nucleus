import Synchronization
import Testing
import Vulkan
import VulkanC

@Suite struct VulkanOwnershipTests {
    private final class Count: Sendable {
        let destroyed = Atomic<Int>(0)
    }

    // Intentionally recycle every C identity across logical devices.
    private func device() -> VulkanDeviceLifetime {
        let raw = unsafe OpaquePointer(bitPattern: 1)!
        let instance = unsafe VulkanInstanceLifetime(
            adopting: raw,
            dispatch: VK.InstanceDispatch(nil, commands: [], loader: { _, _ in nil }),
            destroy: { _, _ in })
        return unsafe VulkanDeviceLifetime(
            adopting: raw, dispatch: VK.DeviceDispatch(nil, commands: [], loader: { _, _ in nil }),
            destroy: { _, _ in }, instance: instance, physicalDevice: raw,
            graphicsQueue: raw, graphicsQueueFamily: 0)
    }

    @Test func borrowCannotAuthenticateAReplacement() {
        let count = Count()
        weak var parent: VulkanDeviceLifetime?
        let borrowed: VkBorrowed<VK.Image> = {
            let original = device()
            parent = original
            let owner = unsafe VkOwned(
                adopting: VK.Image(OpaquePointer(bitPattern: 7)!),
                device: original
            ) { _, _ in count.destroyed.add(1, ordering: .relaxed) }
            let moved = VkOwnedImageBox(consuming: owner)
            #expect(moved.borrowed.belongs(to: original))
            return moved.borrowed
        }()
        #expect(parent == nil)
        #expect(!borrowed.belongs(to: device()))
        #expect(count.destroyed.load(ordering: .relaxed) == 1)
    }

    @Test func independentChildrenReleaseTheirSharedParent() async {
        let count = Count()
        var parent: VulkanDeviceLifetime? = device()
        weak var lifetime: VulkanDeviceLifetime?
        lifetime = parent
        await withTaskGroup(of: Void.self) { tasks in
            for index in 1...64 {
                tasks.addTask { [device = parent!] in
                    // Each task has exclusive access to its own synthetic child.
                    let fence = unsafe VkOwned(
                        adopting: VK.Fence(OpaquePointer(bitPattern: index)!),
                        device: device
                    ) { _, _ in count.destroyed.add(1, ordering: .relaxed) }
                    let moved = consume fence
                    #expect(moved.borrowed.belongs(to: device))
                }
            }
            parent = nil
        }
        #expect(lifetime == nil)
        #expect(count.destroyed.load(ordering: .relaxed) == 64)
    }
}
