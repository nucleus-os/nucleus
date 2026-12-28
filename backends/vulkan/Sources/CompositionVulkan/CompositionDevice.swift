#if os(Linux) || os(Android) || os(Windows)
package import Vulkan
internal import VulkanC

/// Why the device did not do what composition asked of it.
package enum CompositionError: Error, Equatable, Sendable {
    /// The device was opened without a function composition calls.
    case missingCommands
    /// The device has no room for an allocation, and may later.
    case outOfMemory
    /// The device has no images of that size, however much memory there is.
    case unsupportedSize
    /// Every use of the device fails from here on.
    case deviceLost
    /// A call failed with this `VkResult`.
    case failed(VK.DeviceDispatch.Command, Int32)
    /// An image a frame needs was not given.
    case missingImage
    /// The painter cannot draw or submit any more, though the device is there.
    case painterFailed
}

/// The functions recording and submission call, resolved once.
///
/// Callers serialize use of the queue and of each pool, and keep every handle
/// they pass alive until the GPU is done with it.
@safe struct CompositionCommands {
    let encoding: VK.EncodingCommands
    let vkCmdBeginRendering: PFN_vkCmdBeginRendering
    let vkCmdBindDescriptorSets: PFN_vkCmdBindDescriptorSets
    let vkCmdBindPipeline: PFN_vkCmdBindPipeline
    let vkCmdBindVertexBuffers: PFN_vkCmdBindVertexBuffers
    let vkCmdClearAttachments: PFN_vkCmdClearAttachments
    let vkCmdDraw: PFN_vkCmdDraw
    let vkCmdEndRendering: PFN_vkCmdEndRendering
    let vkCmdPushConstants: PFN_vkCmdPushConstants
    let vkCmdSetScissor: PFN_vkCmdSetScissor
    let vkCmdSetViewport: PFN_vkCmdSetViewport
    let vkGetSemaphoreCounterValue: PFN_vkGetSemaphoreCounterValue
    let vkWaitSemaphores: PFN_vkWaitSemaphores

    init(_ table: VK.DeviceDispatch) throws(CompositionError) {
        guard let encoding = VK.EncodingCommands(table),
            let vkCmdBeginRendering = unsafe table.vkCmdBeginRendering,
            let vkCmdBindDescriptorSets = unsafe table.vkCmdBindDescriptorSets,
            let vkCmdBindPipeline = unsafe table.vkCmdBindPipeline,
            let vkCmdBindVertexBuffers = unsafe table.vkCmdBindVertexBuffers,
            let vkCmdClearAttachments = unsafe table.vkCmdClearAttachments,
            let vkCmdDraw = unsafe table.vkCmdDraw,
            let vkCmdEndRendering = unsafe table.vkCmdEndRendering,
            let vkCmdPushConstants = unsafe table.vkCmdPushConstants,
            let vkCmdSetScissor = unsafe table.vkCmdSetScissor,
            let vkCmdSetViewport = unsafe table.vkCmdSetViewport,
            let vkGetSemaphoreCounterValue = unsafe table.vkGetSemaphoreCounterValue,
            let vkWaitSemaphores = unsafe table.vkWaitSemaphores
        else { throw .missingCommands }
        self.encoding = encoding
        unsafe self.vkCmdBeginRendering = vkCmdBeginRendering
        unsafe self.vkCmdBindDescriptorSets = vkCmdBindDescriptorSets
        unsafe self.vkCmdBindPipeline = vkCmdBindPipeline
        unsafe self.vkCmdBindVertexBuffers = vkCmdBindVertexBuffers
        unsafe self.vkCmdClearAttachments = vkCmdClearAttachments
        unsafe self.vkCmdDraw = vkCmdDraw
        unsafe self.vkCmdEndRendering = vkCmdEndRendering
        unsafe self.vkCmdPushConstants = vkCmdPushConstants
        unsafe self.vkCmdSetScissor = vkCmdSetScissor
        unsafe self.vkCmdSetViewport = vkCmdSetViewport
        unsafe self.vkGetSemaphoreCounterValue = vkGetSemaphoreCounterValue
        unsafe self.vkWaitSemaphores = vkWaitSemaphores
    }
}

/// Names stretches of a command buffer for a debugger that captures it.
@safe struct CommandLabels {
    private let vkCmdBegin: PFN_vkCmdBeginDebugUtilsLabelEXT
    private let vkCmdEnd: PFN_vkCmdEndDebugUtilsLabelEXT

    /// Nil where the instance was created without debug labels.
    init?(_ device: VulkanDeviceLifetime) {
        guard let loader = unsafe device.instance.dispatch.vkGetDeviceProcAddr else { return nil }
        let table = unsafe VK.DeviceDispatch(
            device.handle, commands: [.vkCmdBeginDebugUtilsLabelEXT, .vkCmdEndDebugUtilsLabelEXT],
            loader: loader)
        guard let begin = unsafe table.vkCmdBeginDebugUtilsLabelEXT,
            let end = unsafe table.vkCmdEndDebugUtilsLabelEXT
        else { return nil }
        unsafe vkCmdBegin = begin
        unsafe vkCmdEnd = end
    }

    func begin(_ buffer: VK.CommandBuffer, _ name: String) {
        name.withCString { name in
            var label = unsafe VkDebugUtilsLabelEXT()
            unsafe label.sType = VK_STRUCTURE_TYPE_DEBUG_UTILS_LABEL_EXT
            unsafe label.pLabelName = name
            unsafe vkCmdBegin(buffer.raw, &label)
        }
    }

    func end(_ buffer: VK.CommandBuffer) { unsafe vkCmdEnd(buffer.raw) }
}

extension VulkanDeviceLifetime {
    /// Throws what `result`, which `command` returned, says went wrong.
    func check(_ result: VkResult, _ command: VK.DeviceDispatch.Command)
        throws(CompositionError)
    {
        switch result {
        case VK_SUCCESS: return
        case VK_ERROR_OUT_OF_DEVICE_MEMORY, VK_ERROR_OUT_OF_HOST_MEMORY: throw .outOfMemory
        case VK_ERROR_DEVICE_LOST:
            markLost()
            throw .deviceLost
        default: throw .failed(command, Int32(truncatingIfNeeded: result.rawValue))
        }
    }

    /// The longest side of an image that can be sampled and drawn into.
    func longestImageSide() throws(CompositionError) -> Int32 {
        guard let getProperties = unsafe instance.dispatch.vkGetPhysicalDeviceProperties
        else { throw .missingCommands }
        var properties = VkPhysicalDeviceProperties()
        unsafe getProperties(physicalDevice, &properties)
        let limits = properties.limits
        return Int32(
            clamping: min(
                limits.maxImageDimension2D, limits.maxFramebufferWidth,
                limits.maxFramebufferHeight, limits.maxViewportDimensions.0,
                limits.maxViewportDimensions.1))
    }

    /// The first memory type among `allowed` that has all of `flags`: a driver
    /// lists those that perform best first.
    private func memoryType(_ allowed: UInt32, _ flags: VK.MemoryPropertyFlags) -> UInt32? {
        guard
            let getProperties = unsafe instance.dispatch.vkGetPhysicalDeviceMemoryProperties
        else { return nil }
        var properties = VkPhysicalDeviceMemoryProperties()
        unsafe getProperties(physicalDevice, &properties)
        let count = Int(properties.memoryTypeCount)
        return withUnsafeBytes(of: properties.memoryTypes) { bytes in
            let types = unsafe bytes.bindMemory(to: VkMemoryType.self)
            return (0..<count).first {
                unsafe allowed & (1 << UInt32($0)) != 0
                    && VK.MemoryPropertyFlags(rawValue: UInt32(types[$0].propertyFlags))
                        .isSuperset(of: flags)
            }.map(UInt32.init)
        }
    }

    func memoryRequirements(of image: borrowing VkOwned<VK.Image>) throws(CompositionError)
        -> VkMemoryRequirements
    {
        guard let getRequirements = unsafe dispatch.vkGetImageMemoryRequirements
        else { throw .missingCommands }
        var needed = VkMemoryRequirements()
        unsafe getRequirements(handle, image.handle.raw, &needed)
        return needed
    }

    /// Memory for one image alone.
    ///
    /// Each gets an allocation of its own: NVIDIA's Linux driver draws slower
    /// into an image that shares one, and these are few and outlive frames.
    func allocateMemory(for image: borrowing VkOwned<VK.Image>) throws(CompositionError)
        -> VkOwned<VK.DeviceMemory>
    {
        guard let bind = unsafe dispatch.vkBindImageMemory else { throw .missingCommands }
        let needed = try memoryRequirements(of: image)
        guard let type = memoryType(needed.memoryTypeBits, .deviceLocalBit)
        else { throw .outOfMemory }
        var info = unsafe VkMemoryAllocateInfo()
        unsafe info.allocationSize = needed.size
        unsafe info.memoryTypeIndex = type
        var dedicated = unsafe VkMemoryDedicatedAllocateInfo()
        unsafe dedicated.sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO
        unsafe dedicated.image = image.handle.raw
        let nested = VulkanParameters()
        defer { withExtendedLifetime(nested) {} }
        unsafe info.pNext = UnsafeRawPointer(nested.copy(dedicated))
        guard let memory = unsafe allocateMemory(info: info) else { throw .outOfMemory }
        try check(
            unsafe bind(handle, image.handle.raw, memory.handle.raw, 0), .vkBindImageMemory)
        return memory
    }

    /// Memory for one buffer alone, of the first of `kinds` that it can have.
    func allocateMemory(
        for buffer: borrowing VkOwned<VK.Buffer>, preferring kinds: [VK.MemoryPropertyFlags]
    ) throws(CompositionError) -> VkOwned<VK.DeviceMemory> {
        guard let getRequirements = unsafe dispatch.vkGetBufferMemoryRequirements,
            let bind = unsafe dispatch.vkBindBufferMemory
        else { throw .missingCommands }
        var needed = VkMemoryRequirements()
        unsafe getRequirements(handle, buffer.handle.raw, &needed)
        guard
            let type = kinds.lazy.compactMap({ self.memoryType(needed.memoryTypeBits, $0) }).first
        else { throw .outOfMemory }
        var info = unsafe VkMemoryAllocateInfo()
        unsafe info.allocationSize = needed.size
        unsafe info.memoryTypeIndex = type
        guard let memory = unsafe allocateMemory(info: info) else { throw .outOfMemory }
        try check(
            unsafe bind(handle, buffer.handle.raw, memory.handle.raw, 0), .vkBindBufferMemory)
        return memory
    }

    /// A semaphore that counts up from zero.
    func createTimeline() throws(CompositionError) -> VkOwned<VK.Semaphore> {
        guard let create = unsafe dispatch.vkCreateSemaphore,
            let destroy = unsafe dispatch.vkDestroySemaphore
        else { throw .missingCommands }
        var info = unsafe VkSemaphoreCreateInfo()
        var type = unsafe VkSemaphoreTypeCreateInfo()
        unsafe type.semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE
        var made: VkSemaphore?
        let result = unsafe VK.withInput(&info, &type) {
            unsafe create(handle, $0.pointer, nil, &made)
        }
        try check(result, .vkCreateSemaphore)
        return unsafe VkOwned(adopting: VK.Semaphore(made!), device: self) {
            unsafe destroy($0, $1.raw, nil)
        }
    }
}
#endif
