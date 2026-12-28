// Hand-written ergonomic helpers layered on the generated Vulkan binding.
// These are generic Swift-Vulkan utilities — not tied to any particular
// application's instance/device creation contracts.

#if os(Linux) || os(Android) || os(Windows)
package import VulkanC

// MARK: - Base dispatch bootstrap

extension VK {
    /// The high three bits identify the API variant. A different variant
    /// cannot satisfy a version requirement by sorting after Vulkan.
    package static func supportsVersion(_ reported: UInt32, minimum: UInt32) -> Bool {
        reported >> 29 == minimum >> 29 && reported >= minimum
    }

    /// A Vulkan C enumerant as the `uint32_t` that Vulkan's structures, masks
    /// and the renderer bridge hold. Clang imports C enumerations as signed
    /// on Windows and unsigned elsewhere.
    @inlinable
    package static func bits<Enumerant: RawRepresentable>(_ value: Enumerant) -> UInt32
    where Enumerant.RawValue: FixedWidthInteger {
        UInt32(truncatingIfNeeded: value.rawValue)
    }

    /// Bootstrap the base dispatch table from the process-linked
    /// `vkGetInstanceProcAddr` exported by the Vulkan loader. Declared in the VK
    /// scope (not BaseDispatch) so the loader symbol is not shadowed by the
    /// stored property of the same name.
    package static func loadBaseDispatch() -> BaseDispatch {
        unsafe BaseDispatch(
            commands: [
                .vkCreateInstance, .vkEnumerateInstanceVersion,
                .vkEnumerateInstanceExtensionProperties, .vkEnumerateInstanceLayerProperties,
            ], loader: vkGetInstanceProcAddr)
    }
}

// MARK: - Two-call enumeration

package enum VkEnumerationError: Error, Equatable {
    case driver(command: String, result: Int32)
    case invalidCount(command: String, capacity: UInt32, returned: UInt32)
}

/// The callback must initialize the reported prefix on success and never
/// write beyond the supplied capacity. Only trivial C values can be dropped
/// when a partial result must be discarded.
package enum VkEnumerate {
    @unsafe package static func array<T: BitwiseCopyable>(
        _ command: String,
        _ body: (_ count: UnsafeMutablePointer<UInt32>, _ out: UnsafeMutablePointer<T>?) -> VkResult
    ) throws(VkEnumerationError) -> [T] {
        while true {
            var count: UInt32 = 0
            let query = unsafe body(&count, nil)
            if query == VK_INCOMPLETE { continue }
            guard query == VK_SUCCESS else {
                throw .driver(command: command, result: query.rawValue)
            }
            if count == 0 { return [] }
            guard let capacity = Int(exactly: count), capacity <= Int.max / MemoryLayout<T>.stride
            else {
                throw .invalidCount(command: command, capacity: 0, returned: count)
            }

            var result = VK_SUCCESS
            var written = count
            let items = unsafe [T](unsafeUninitializedCapacity: capacity) { buffer, initialized in
                result = unsafe body(&written, buffer.baseAddress)
                initialized = result == VK_SUCCESS && written <= count ? Int(written) : 0
            }
            if result == VK_INCOMPLETE { continue }
            guard result == VK_SUCCESS else {
                throw .driver(command: command, result: result.rawValue)
            }
            guard written <= count else {
                throw .invalidCount(command: command, capacity: count, returned: written)
            }
            return items
        }
    }
}

// MARK: - C-string array borrowing

/// Borrow a `[String]` as a count-delimited table of pointers to NUL-terminated
/// C strings for the duration of `body`. Every CString stays alive through the
/// nested `withCString` scopes; no pointer escapes the call. Vulkan contracts
/// carry an explicit count, so the pointer table itself has no trailing sentinel.
@unsafe package func withCStringArray<R>(
    _ strings: [String],
    _ body: (_ pointers: UnsafePointer<UnsafePointer<CChar>?>?, _ count: UInt32) -> R
) -> R {
    guard !strings.isEmpty else { return body(nil, 0) }
    precondition(strings.count <= Int(UInt32.max), "Vulkan string array exceeds UInt32 capacity")

    func recurse(
        _ index: Int,
        _ pointers: inout OutputSpan<UnsafePointer<CChar>?>
    ) -> R {
        if index == strings.count {
            return unsafe pointers.span.withUnsafeBufferPointer { buffer in
                unsafe body(buffer.baseAddress, UInt32(buffer.count))
            }
        }
        return strings[index].withCString { pointer in
            unsafe pointers.append(pointer)
            return unsafe recurse(index + 1, &pointers)
        }
    }

    return unsafe withTemporaryAllocation(
        of: UnsafePointer<CChar>?.self,
        capacity: strings.count
    ) { pointers in
        unsafe recurse(0, &pointers)
    }
}

// MARK: - Owned device-child handle

/// Only independently destroyed device children can enter VkOwned.
/// A queue or command buffer borrows its parent instead.
package protocol VulkanDeviceChild: Hashable {}
extension VK.Fence: VulkanDeviceChild {}
extension VK.Semaphore: VulkanDeviceChild {}
extension VK.Buffer: VulkanDeviceChild {}
extension VK.Image: VulkanDeviceChild {}
extension VK.CommandPool: VulkanDeviceChild {}
extension VK.DeviceMemory: VulkanDeviceChild {}
extension VK.ImageView: VulkanDeviceChild {}
extension VK.Sampler: VulkanDeviceChild {}
extension VK.SamplerYcbcrConversion: VulkanDeviceChild {}
extension VK.ShaderModule: VulkanDeviceChild {}
extension VK.PipelineCache: VulkanDeviceChild {}
extension VK.Pipeline: VulkanDeviceChild {}
extension VK.PipelineLayout: VulkanDeviceChild {}
extension VK.DescriptorPool: VulkanDeviceChild {}
extension VK.DescriptorSetLayout: VulkanDeviceChild {}
extension VK.QueryPool: VulkanDeviceChild {}

/// A non-owning identity. The presenter or submission holds the resource
/// owner separately until the last consumer has finished.
package struct VkBorrowed<Handle: VulkanDeviceChild>: Equatable {
    package let handle: Handle
    private let generation: VulkanDeviceGeneration

    /// The resource must have been acquired from this device.
    @unsafe package init(_ handle: Handle, device: VulkanDeviceLifetime) {
        self.handle = handle
        generation = device.generation
    }

    package func belongs(to device: VulkanDeviceLifetime) -> Bool {
        generation === device.generation
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.generation === rhs.generation && lhs.handle == rhs.handle
    }
}

/// A noncopyable owner for a device-child handle. It retains the device it was
/// created on, so the device outlives it; the destroy closure wraps the typed
/// `PFN_vkDestroy*`, and `deinit` runs it once. The owner never dereferences
/// the opaque handle. Its caller must arrange Vulkan-required external
/// synchronization while constructing or destroying it.
@safe package struct VkOwned<Handle: VulkanDeviceChild>: ~Copyable {
    package let handle: Handle
    package let device: VulkanDeviceLifetime
    private let destroyer: (VkDevice, Handle) -> Void

    @unsafe package init(
        adopting handle: Handle, device: VulkanDeviceLifetime,
        destroy: @escaping (VkDevice, Handle) -> Void
    ) {
        self.handle = handle
        self.device = device
        unsafe self.destroyer = destroy
    }

    package var borrowed: VkBorrowed<Handle> { unsafe VkBorrowed(handle, device: device) }

    deinit { unsafe destroyer(device.handle, handle) }
}

// MARK: - Owned-image box

/// Shared retention for users of one image. No reference can destroy
/// another user's image early.
///
/// `@unchecked Sendable`: the handle never changes, and whoever submits work
/// on the image keeps a reference until that work completes. So the last
/// release, on any thread, is the only use of the image left.
@safe package final class VkOwnedImageBox: @unchecked Sendable {
    private let image: VkOwned<VK.Image>
    package var borrowed: VkBorrowed<VK.Image> { image.borrowed }
    package init(consuming image: consuming VkOwned<VK.Image>) {
        self.image = consume image
    }
}

/// One primary command buffer freed by destroying its pool. Each recording
/// slot owns its own pool. Only that slot may reset or record into it.
@safe package struct VulkanCommandSlot: ~Copyable {
    package let pool: VkOwned<VK.CommandPool>
    package let command: VK.CommandBuffer

    package init?(device: VulkanDeviceLifetime) {
        guard let allocate = unsafe device.dispatch.vkAllocateCommandBuffers,
            let pool = device.createCommandPool(queueFamily: device.graphicsQueueFamily)
        else { return nil }
        var info = unsafe VkCommandBufferAllocateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO
        unsafe info.commandPool = pool.handle.raw
        unsafe info.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY
        unsafe info.commandBufferCount = 1
        var command: VkCommandBuffer?
        guard unsafe allocate(device.handle, &info, &command) == VK_SUCCESS,
            let command = unsafe command
        else { return nil }
        unsafe self.command = VK.CommandBuffer(command)
        self.pool = pool
    }
}

// MARK: - Device-child resource constructors

extension VulkanDeviceLifetime {
    package func createFence(signaled: Bool = false) -> VkOwned<VK.Fence>? {
        guard let create = unsafe dispatch.vkCreateFence,
            let destroy = unsafe dispatch.vkDestroyFence
        else { return nil }
        var ci = unsafe VkFenceCreateInfo()
        unsafe ci.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO
        unsafe ci.flags = signaled ? VK.FenceCreateFlags.signaledBit.rawValue : 0
        var h: VkFence? = nil
        guard unsafe create(handle, &ci, nil, &h) == VK_SUCCESS else { return nil }
        guard let h = unsafe h else { return nil }
        return unsafe VkOwned(
            adopting: VK.Fence(h),
            device: self,
            destroy: { d, x in unsafe destroy(d, x.raw, nil) })
    }

    package func createSemaphore() -> VkOwned<VK.Semaphore>? {
        guard let create = unsafe dispatch.vkCreateSemaphore,
            let destroy = unsafe dispatch.vkDestroySemaphore
        else { return nil }
        var ci = unsafe VkSemaphoreCreateInfo()
        unsafe ci.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO
        var h: VkSemaphore? = nil
        guard unsafe create(handle, &ci, nil, &h) == VK_SUCCESS else { return nil }
        guard let h = unsafe h else { return nil }
        return unsafe VkOwned(
            adopting: VK.Semaphore(h),
            device: self,
            destroy: { d, x in unsafe destroy(d, x.raw, nil) })
    }

    package func createCommandPool(queueFamily: UInt32) -> VkOwned<VK.CommandPool>? {
        guard let create = unsafe dispatch.vkCreateCommandPool,
            let destroy = unsafe dispatch.vkDestroyCommandPool
        else { return nil }
        var ci = unsafe VkCommandPoolCreateInfo()
        unsafe ci.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO
        unsafe ci.queueFamilyIndex = queueFamily
        unsafe ci.flags = VK.CommandPoolCreateFlags.resetCommandBufferBit.rawValue
        var h: VkCommandPool? = nil
        guard unsafe create(handle, &ci, nil, &h) == VK_SUCCESS else { return nil }
        guard let h = unsafe h else { return nil }
        return unsafe VkOwned(
            adopting: VK.CommandPool(h),
            device: self,
            destroy: { d, x in unsafe destroy(d, x.raw, nil) })
    }

    package func allocateMemory(info: VkMemoryAllocateInfo) -> VkOwned<VK.DeviceMemory>? {
        guard let allocate = unsafe dispatch.vkAllocateMemory,
            let free = unsafe dispatch.vkFreeMemory
        else { return nil }
        var ci = unsafe info
        unsafe ci.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO
        var h: VkDeviceMemory? = nil
        guard unsafe allocate(handle, &ci, nil, &h) == VK_SUCCESS else { return nil }
        guard let h = unsafe h else { return nil }
        return unsafe VkOwned(
            adopting: VK.DeviceMemory(h),
            device: self,
            destroy: { d, x in unsafe free(d, x.raw, nil) })
    }

    package func createBuffer(info: VkBufferCreateInfo) -> VkOwned<VK.Buffer>? {
        guard let create = unsafe dispatch.vkCreateBuffer,
            let destroy = unsafe dispatch.vkDestroyBuffer
        else { return nil }
        var ci = unsafe info
        unsafe ci.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO
        var h: VkBuffer? = nil
        guard unsafe create(handle, &ci, nil, &h) == VK_SUCCESS else { return nil }
        guard let h = unsafe h else { return nil }
        return unsafe VkOwned(
            adopting: VK.Buffer(h),
            device: self,
            destroy: { d, x in unsafe destroy(d, x.raw, nil) })
    }

    package func createImage(info: VkImageCreateInfo) -> VkOwned<VK.Image>? {
        guard let create = unsafe dispatch.vkCreateImage,
            let destroy = unsafe dispatch.vkDestroyImage
        else { return nil }
        var ci = unsafe info
        unsafe ci.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
        var h: VkImage? = nil
        guard unsafe create(handle, &ci, nil, &h) == VK_SUCCESS else { return nil }
        guard let h = unsafe h else { return nil }
        return unsafe VkOwned(
            adopting: VK.Image(h),
            device: self,
            destroy: { d, x in unsafe destroy(d, x.raw, nil) })
    }

    package func createImageView(info: VkImageViewCreateInfo) -> VkOwned<VK.ImageView>? {
        guard let create = unsafe dispatch.vkCreateImageView,
            let destroy = unsafe dispatch.vkDestroyImageView
        else { return nil }
        var ci = unsafe info
        unsafe ci.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO
        var h: VkImageView? = nil
        guard unsafe create(handle, &ci, nil, &h) == VK_SUCCESS else { return nil }
        guard let h = unsafe h else { return nil }
        return unsafe VkOwned(
            adopting: VK.ImageView(h),
            device: self,
            destroy: { d, x in unsafe destroy(d, x.raw, nil) })
    }

    package func createDescriptorPool(info: VkDescriptorPoolCreateInfo)
        -> VkOwned<VK.DescriptorPool>?
    {
        guard let create = unsafe dispatch.vkCreateDescriptorPool,
            let destroy = unsafe dispatch.vkDestroyDescriptorPool
        else { return nil }
        var ci = unsafe info
        unsafe ci.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO
        var h: VkDescriptorPool? = nil
        guard unsafe create(handle, &ci, nil, &h) == VK_SUCCESS else { return nil }
        guard let h = unsafe h else { return nil }
        return unsafe VkOwned(
            adopting: VK.DescriptorPool(h),
            device: self,
            destroy: { d, x in unsafe destroy(d, x.raw, nil) })
    }

    package func createPipelineLayout(info: VkPipelineLayoutCreateInfo)
        -> VkOwned<VK.PipelineLayout>?
    {
        guard let create = unsafe dispatch.vkCreatePipelineLayout,
            let destroy = unsafe dispatch.vkDestroyPipelineLayout
        else { return nil }
        var ci = unsafe info
        unsafe ci.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO
        var h: VkPipelineLayout? = nil
        guard unsafe create(handle, &ci, nil, &h) == VK_SUCCESS else { return nil }
        guard let h = unsafe h else { return nil }
        return unsafe VkOwned(
            adopting: VK.PipelineLayout(h),
            device: self,
            destroy: { d, x in unsafe destroy(d, x.raw, nil) })
    }
}
#endif
