import Testing
import Vulkan
import VulkanC
import VulkanProbeC

/// The commands of `vk_probe_record`, through the generated calls. `slot`
/// supplies the buffer, whose handle the others are made from.
private func record(
    _ slot: borrowing VulkanCommandSlot, with commands: VK.EncodingCommands, elements: Int,
    repeats: Int
) {
    let base = unsafe UInt(bitPattern: slot.command.raw)
    let image = unsafe VK.Image(OpaquePointer(bitPattern: base + 1)!)
    let layers = VkImageSubresourceLayers(
        aspectMask: VK.ImageAspectFlags.colorBit.rawValue, mipLevel: 0, baseArrayLayer: 0,
        layerCount: 1)
    var barriers: [VkImageMemoryBarrier2] = unsafe []
    var copies: [VkImageCopy] = []
    var uploads: [VkBufferImageCopy] = []
    for index in 0..<elements {
        unsafe barriers.append(
            VkImageMemoryBarrier2(
                srcStageMask: .copyBit, srcAccessMask: .transferWriteBit,
                dstStageMask: .fragmentShaderBit, dstAccessMask: .shaderSampledReadBit,
                oldLayout: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                newLayout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                srcQueueFamilyIndex: UInt32(index), dstQueueFamilyIndex: UInt32.max, image: image,
                subresourceRange: VkImageSubresourceRange(
                    aspectMask: VK.ImageAspectFlags.colorBit.rawValue, baseMipLevel: 0,
                    levelCount: 1, baseArrayLayer: 0, layerCount: 1)))
        var copy = VkImageCopy()
        copy.srcSubresource = layers
        copy.dstSubresource = layers
        copy.extent = VkExtent3D(width: UInt32(index) + 1, height: 2, depth: 1)
        copies.append(copy)
        var upload = VkBufferImageCopy()
        upload.bufferOffset = UInt64(index) * 256
        upload.bufferRowLength = 64
        upload.imageSubresource = layers
        upload.imageOffset.y = Int32(index)
        upload.imageExtent = VkExtent3D(width: 64, height: 1, depth: 1)
        uploads.append(upload)
    }
    let written: [1 of VkMemoryBarrier2] = unsafe [
        VkMemoryBarrier2(
            srcStageMask: .copyBit, srcAccessMask: .transferWriteBit, dstStageMask: .hostBit,
            dstAccessMask: .hostReadBit)
    ]
    let recorded = slot.record(with: commands) { recording in
        for _ in 0..<repeats {
            unsafe recording.pipelineBarrier2(
                memoryBarriers: written.span, imageMemoryBarriers: barriers.span)
            unsafe recording.copyImage(
                srcImage: image, srcImageLayout: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                dstImage: image, dstImageLayout: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                regions: copies.span)
            unsafe recording.copyBufferToImage(
                srcBuffer: VK.Buffer(OpaquePointer(bitPattern: base + 2)!), dstImage: image,
                dstImageLayout: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, regions: uploads.span)
            unsafe recording.copyImageToBuffer(
                srcImage: image, srcImageLayout: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                dstBuffer: VK.Buffer(OpaquePointer(bitPattern: base + 2)!), regions: uploads.span)
        }
    }
    #expect(recorded == VK_SUCCESS)
    let semaphore = unsafe VK.Semaphore(OpaquePointer(bitPattern: base + 3)!)
    let waits: [1 of VkSemaphoreSubmitInfo] = unsafe [
        VkSemaphoreSubmitInfo(semaphore: semaphore, value: 7, stageMask: .copyBit, deviceIndex: 0)
    ]
    let signals: [1 of VkSemaphoreSubmitInfo] = unsafe [
        VkSemaphoreSubmitInfo(
            semaphore: semaphore, value: 8, stageMask: .allCommandsBit, deviceIndex: 0)
    ]
    let buffers: [1 of VkCommandBufferSubmitInfo] = unsafe [
        VkCommandBufferSubmitInfo(commandBuffer: slot.command, deviceMask: 0)
    ]
    let submitted = unsafe commands.queueSubmit2(
        VK.Queue(slot.command.raw), waitSemaphoreInfos: waits.span,
        commandBufferInfos: buffers.span, signalSemaphoreInfos: signals.span,
        fence: VK.Fence(OpaquePointer(bitPattern: base + 4)!))
    #expect(submitted == VK_SUCCESS)
}

// The probe's functions share one record of what they receive.
@Suite(.serialized) struct VulkanRecordingTests {
    private let commands: VK.EncodingCommands
    private let device: VulkanDeviceLifetime

    init() throws {
        let handle = unsafe OpaquePointer(bitPattern: 0x4000)!
        let instance = unsafe VulkanInstanceLifetime(
            adopting: handle, dispatch: VK.InstanceDispatch(nil, commands: []) { _, _ in nil },
            destroy: { _, _ in })
        let table = unsafe VK.DeviceDispatch(
            handle,
            commands: [
                .vkBeginCommandBuffer, .vkEndCommandBuffer, .vkCmdPipelineBarrier2,
                .vkCmdCopyImage, .vkCmdCopyBufferToImage, .vkCmdCopyImageToBuffer,
                .vkQueueSubmit2,
                .vkCreateCommandPool, .vkDestroyCommandPool, .vkAllocateCommandBuffers,
            ]
        ) { device, name in
            guard let name = unsafe name else { return nil }
            switch unsafe String(cString: name) {
            case "vkCreateCommandPool":
                let create: PFN_vkCreateCommandPool = { _, _, _, out in
                    unsafe out?.pointee = OpaquePointer(bitPattern: 0x5000)
                    return VK_SUCCESS
                }
                return unsafe unsafeBitCast(create, to: PFN_vkVoidFunction.self)
            case "vkDestroyCommandPool":
                let destroy: PFN_vkDestroyCommandPool = { _, _, _ in }
                return unsafe unsafeBitCast(destroy, to: PFN_vkVoidFunction.self)
            case "vkAllocateCommandBuffers":
                let allocate: PFN_vkAllocateCommandBuffers = { _, _, out in
                    unsafe out?.pointee = OpaquePointer(bitPattern: 0x6000)
                    return VK_SUCCESS
                }
                return unsafe unsafeBitCast(allocate, to: PFN_vkVoidFunction.self)
            default: return unsafe vk_probe_command(device, name)
            }
        }
        commands = try #require(VK.EncodingCommands(table))
        device = unsafe VulkanDeviceLifetime(
            adopting: handle, dispatch: table, destroy: { _, _ in }, instance: instance,
            physicalDevice: handle, graphicsQueue: handle, graphicsQueueFamily: 0)
        _ = taken()
    }

    private func taken() -> (value: UInt64, count: UInt64) {
        var count: UInt64 = 0
        let value = unsafe vk_probe_take_commands(&count)
        return (value, count)
    }

    /// Every argument reaches the driver as C passes it, in the same order.
    @Test(arguments: [0, 1, 2, 64])
    func matchesCommandsRecordedFromC(elements: Int) {
        guard let slot = VulkanCommandSlot(device: device) else {
            Issue.record("no command slot")
            return
        }
        record(slot, with: commands, elements: elements, repeats: 3)
        let swift = taken()
        unsafe vk_probe_record(
            vk_probe_command, UInt(bitPattern: slot.command.raw), UInt32(elements), 3)
        let c = taken()
        #expect(swift.count == 15)
        #expect(swift == c)
    }

    /// A throw leaves a buffer that ended, so the slot can record again, and
    /// submits nothing.
    @Test func abandonedRecordingEndsItsBuffer() {
        enum Stop: Error { case done }
        guard let slot = VulkanCommandSlot(device: device) else {
            Issue.record("no command slot")
            return
        }
        #expect(throws: Stop.done) {
            _ = try slot.record(with: commands) { _ in throw Stop.done }
        }
        let abandoned = taken()
        #expect(slot.record(with: commands) { _ in } == VK_SUCCESS)
        #expect(abandoned == taken())
        #expect(abandoned.count == 2)
    }

    /// A device without every function resolves none of them.
    @Test func incompleteTableIsRefused() {
        let table = unsafe VK.DeviceDispatch(
            nil, commands: [.vkBeginCommandBuffer, .vkEndCommandBuffer],
            loader: vk_probe_command)
        #expect(VK.EncodingCommands(table) == nil)
    }
}
