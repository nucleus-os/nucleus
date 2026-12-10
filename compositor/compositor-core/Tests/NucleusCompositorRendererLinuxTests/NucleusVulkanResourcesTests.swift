import Testing
import Vulkan
import VulkanC

@testable import NucleusRenderer
@testable import NucleusRendererVulkan

// Converted from NucleusVulkanResourcesFixture: version packing, the
// requirements source of truth, the feature-chain builder (walked via pNext),
// and the noncopyable owner's destroy-exactly-once / take-suppresses-destroy
// semantics (proven with a counter, no Vulkan calls) are hardware-independent
// and assert directly. The live instance + device + leaf-resource path runs
// mandatory in the headless Vulkan lane.
@Suite struct NucleusVulkanResourcesTests {
    @Test func versionAndRequirements() {
        // Version packing round-trips and orders.
        let v = VkVersion(major: 1, minor: 3, patch: 7)
        #expect(v.major == 1 && v.minor == 3 && v.patch == 7, "version-decode")
        #expect(VkVersion(major: 1, minor: 2) < VkVersion(major: 1, minor: 3), "version-order")
        #expect(VkRequirements.minimumApiVersion.major == 1, "version-min-major")
        #expect(VkRequirements.minimumApiVersion.minor == 4, "version-min-minor")

        // Requirements source of truth (compositor presents through DRM/KMS = platformDefault).
        let deviceExtensions = VkRequirements.deviceExtensions()
        #expect(!VkRequirements.instanceExtensions().isEmpty, "req-instance-nonempty")
        #expect(deviceExtensions.contains(VK.Ext.extExternalMemoryDmaBuf), "req-device-dmabuf")
        #expect(deviceExtensions.contains(VK.Ext.khrTimelineSemaphore), "req-device-timeline")
        let contract = VkRequirements.contract()
        #expect(contract.requiresTimelineSemaphore, "req-feature-timeline")
        #expect(contract.requiresSamplerYcbcrConversion, "req-feature-ycbcr")
        #expect(!contract.requiresSynchronization2, "req-feature-synchronization2")

        // C-string array borrowing.
        unsafe withCStringArray(deviceExtensions) { ptr, count in
            let pointerExists = unsafe ptr != nil
            let first = unsafe String(cString: ptr![0]!)
            #expect(count == UInt32(deviceExtensions.count), "cstrings-count")
            #expect(pointerExists, "cstrings-ptr")
            #expect(first == deviceExtensions[0], "cstrings-roundtrip")
        }
        unsafe withCStringArray([]) { ptr, count in
            let isEmpty = unsafe ptr == nil && count == 0
            #expect(isEmpty, "cstrings-empty")
        }
    }

    @Test func featureChain() {
        // Feature chain: FEATURES_2 -> VULKAN_1_3 -> VULKAN_1_2 -> VULKAN_1_1.
        let contract = VkRequirements.contract(
            for: .waylandSwapchain)
        #expect(!contract.requiresSynchronization2, "chain-does-not-require-synchronization2")
        unsafe withRequiredFeatureEnableChain(contract: contract) { head in
            let headSType = unsafe head.pointee.sType
            #expect(
                headSType == VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2,
                "chain-head-stype")
            // Features2.pNext is a raw void*; subsequent links are VkBaseInStructure.
            guard let raw1 = unsafe head.pointee.pNext else {
                #expect(Bool(false), "chain-link1")
                return
            }
            let link1 = unsafe raw1.assumingMemoryBound(to: VkBaseInStructure.self)
            let link1SType = unsafe link1.pointee.sType
            #expect(
                link1SType == VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
                "chain-link1-stype")
            guard let link2 = unsafe link1.pointee.pNext else {
                #expect(Bool(false), "chain-link2")
                return
            }
            let link2SType = unsafe link2.pointee.sType
            #expect(
                link2SType == VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
                "chain-link2-stype")
            guard let link3 = unsafe link2.pointee.pNext else {
                #expect(Bool(false), "chain-link3")
                return
            }
            let link3SType = unsafe link3.pointee.sType
            #expect(
                link3SType == VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES,
                "chain-link3-stype")
            guard let link4 = unsafe link3.pointee.pNext else {
                #expect(Bool(false), "chain-link4")
                return
            }
            let link4SType = unsafe link4.pointee.sType
            #expect(
                link4SType
                    == VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SWAPCHAIN_MAINTENANCE_1_FEATURES_KHR,
                "chain-link4-stype")
            let tailIsNil = unsafe link4.pointee.pNext == nil
            #expect(tailIsNil, "chain-tail-nil")
        }
    }

    @Test func ownerSemantics() {
        // Owner semantics, proven with a counter and a device lifetime over
        // fabricated handles whose dispatch resolves nothing — no Vulkan calls.
        let fakeDevice = inertDeviceLifetime()
        final class Counter { var n = 0 }
        let destroyed = Counter()
        do {
            _ = unsafe VkOwned<Int>(
                adopting: 7,
                device: fakeDevice,
                destroy: { _, _ in destroyed.n += 1 })
        }
        #expect(destroyed.n == 1, "owner-deinit-destroys-once")

        // Moving a noncopyable owner transfers ownership without destroying; the
        // resource is destroyed exactly once when the final owner's scope ends.
        let movedOnce = Counter()
        do {
            let a = unsafe VkOwned<Int>(
                adopting: 9,
                device: fakeDevice,
                destroy: { _, _ in movedOnce.n += 1 })
            let b = consume a
            #expect(b.handle == 9, "owner-move-preserves-handle")
        }
        #expect(movedOnce.n == 1, "owner-move-destroys-once")
    }

    @Test func aDeviceChildKeepsItsDeviceAlive() {
        weak var released: VulkanDeviceLifetime?
        let destroyed: Bool = {
            var destroyedBeforeDevice = false
            do {
                var device: VulkanDeviceLifetime? = inertDeviceLifetime()
                released = device
                let child = unsafe VkOwned<Int>(
                    adopting: 1, device: device!,
                    destroy: { _, _ in destroyedBeforeDevice = released != nil })
                device = nil
                #expect(released != nil, "the child retains its device")
                _ = consume child
            }
            return destroyedBeforeDevice
        }()
        #expect(destroyed, "the child is destroyed while its device is alive")
        #expect(released == nil, "the device ends with its last child")
    }

    /// A process sees the same devices however many instances it creates
    /// and destroys: the loader's drivers stay loaded between instances. A
    /// driver reloaded for each instance exhausts glibc's static TLS, as
    /// NVIDIA's does after about ten, and then its devices vanish.
    @Test func gpuHeadless_devicesSurviveManyInstances() throws {
        try withExclusiveVulkan {
            let contract = VkRequirements.contract(for: .headless)
            func deviceCount() throws -> Int {
                let instance = try requireValue(
                    unsafe VulkanInstanceLifetime.create(
                        base: VK.loadBaseDispatch(),
                        applicationName: "NucleusVulkanResourcesTests",
                        contract: contract, enableValidation: false),
                    "could not create a Vulkan instance")
                let dispatch = instance.dispatch
                let handle = unsafe instance.handle
                let devices = try unsafe requireValue(
                    unsafe VkEnumerate.array { count, out in
                        unsafe dispatch.vkEnumeratePhysicalDevices!(handle, count, out)
                    },
                    "could not enumerate physical devices")
                return unsafe devices.count
            }
            let first = try deviceCount()
            for round in 1..<24 {
                #expect(try deviceCount() == first, "instance \(round + 1)")
            }
        }
    }

    @Test func gpuHeadless_liveResources() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "NucleusVulkanResourcesTests"
        ) { device, context, recorder in
            // Each leaf owner is consumed by the binding and destroyed by its
            // deinit at block end (exactly once).
            guard let fence = unsafe device.createFence() else {
                throw VulkanLaneTestFailure.requirement(
                    "could not create the required Vulkan fence")
            }
            guard let semaphore = unsafe device.createSemaphore() else {
                throw VulkanLaneTestFailure.requirement(
                    "could not create the required Vulkan semaphore")
            }
            guard
                let pool = unsafe device.createCommandPool(queueFamily: device.graphicsQueueFamily)
            else {
                throw VulkanLaneTestFailure.requirement(
                    "could not create the required Vulkan command pool")
            }
            let surface = unsafe recorder.makeOffscreenSurface(4, 4, .standard)
            let surfaceIsValid = unsafe surface.isValid()
            try requireTrue(
                surfaceIsValid, "headless Graphite surface creation failed")
            let recording = unsafe recorder.snapRecording()
            let submissionCompleted = unsafe submitGraphiteAndWait(
                context: context, recording: recording, serial: 1)
            try requireTrue(
                submissionCompleted,
                "headless resource submission did not complete")
            unsafe keepAlive(fence)
            unsafe keepAlive(semaphore)
            unsafe keepAlive(pool)
        }
    }
}

/// A device lifetime over fabricated handles whose dispatch resolves no entry
/// point, so creating and releasing it calls nothing.
private func inertDeviceLifetime() -> VulkanDeviceLifetime {
    let instance = unsafe VulkanInstanceLifetime(
        adopting: OpaquePointer(bitPattern: 0x1111)!,
        dispatch: VK.InstanceDispatch(nil, loader: { _, _ in nil }))
    return unsafe VulkanDeviceLifetime(
        adopting: OpaquePointer(bitPattern: 0xDEAD_BEEF)!,
        dispatch: VK.DeviceDispatch(nil, loader: { _, _ in nil }),
        instance: instance, physicalDevice: OpaquePointer(bitPattern: 0x2222)!,
        graphicsQueue: OpaquePointer(bitPattern: 0x4444)!, graphicsQueueFamily: 0)
}
