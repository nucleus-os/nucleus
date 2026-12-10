// The copy that carries a frame from the image the GPU rendered it in to a
// DMA-BUF another device scans out. Some GPUs cannot render into the layout a
// different display device takes but can copy into it: NVIDIA's Vulkan offers
// linear only as a copy destination, and vkms scans out linear only.

#if os(Linux)
package import Vulkan
package import VulkanC

/// One frame's copy on the graphics queue, between two semaphores: it waits
/// for the render to signal ``renderedSemaphore``, copies the rendered image
/// into the imported destination, releases the destination to the foreign
/// device, and signals the semaphore whose sync_file that device waits on.
/// It owns one command buffer, so a copy is recorded only once the previous
/// one completed; a presenter keeps one per scanout slot, whose reuse already
/// waits on the scanout of the previous frame. It retains its device, and
/// waits for its last copy before it releases its objects.
@safe package final class DmaBufImageCopy {
    /// The binary semaphore the render signals and the copy waits on.
    package let renderedSemaphore: VkSemaphore
    private let device: VulkanDeviceLifetime
    private let pool: VkCommandPool
    private let commandBuffer: VkCommandBuffer
    private let fence: VkFence
    private var pending = false
    /// How many copies were submitted; the last one's number is this count.
    private var submissions: UInt64 = 0

    package init?(device: VulkanDeviceLifetime) {
        let dispatch = device.dispatch
        guard let createPool = unsafe dispatch.vkCreateCommandPool,
            let allocate = unsafe dispatch.vkAllocateCommandBuffers,
            let createFence = unsafe dispatch.vkCreateFence,
            let createSemaphore = unsafe dispatch.vkCreateSemaphore,
            let destroyPool = unsafe dispatch.vkDestroyCommandPool,
            let destroyFence = unsafe dispatch.vkDestroyFence
        else { return nil }

        var poolInfo = unsafe VkCommandPoolCreateInfo()
        unsafe poolInfo.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO
        unsafe poolInfo.queueFamilyIndex = device.graphicsQueueFamily
        var pool: VkCommandPool? = nil
        guard unsafe createPool(device.handle, &poolInfo, nil, &pool) == VK_SUCCESS,
            let pool = unsafe pool
        else { return nil }

        var allocateInfo = unsafe VkCommandBufferAllocateInfo()
        unsafe allocateInfo.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO
        unsafe allocateInfo.commandPool = pool
        unsafe allocateInfo.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY
        unsafe allocateInfo.commandBufferCount = 1
        var commandBuffer: VkCommandBuffer? = nil
        var fenceInfo = unsafe VkFenceCreateInfo()
        unsafe fenceInfo.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO
        var fence: VkFence? = nil
        guard unsafe allocate(device.handle, &allocateInfo, &commandBuffer) == VK_SUCCESS,
            let commandBuffer = unsafe commandBuffer
        else {
            unsafe destroyPool(device.handle, pool, nil)
            return nil
        }
        guard unsafe createFence(device.handle, &fenceInfo, nil, &fence) == VK_SUCCESS,
            let fence = unsafe fence
        else {
            unsafe destroyPool(device.handle, pool, nil)
            return nil
        }
        var semaphoreInfo = unsafe VkSemaphoreCreateInfo()
        unsafe semaphoreInfo.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO
        var semaphore: VkSemaphore? = nil
        guard unsafe createSemaphore(device.handle, &semaphoreInfo, nil, &semaphore) == VK_SUCCESS,
            let semaphore = unsafe semaphore
        else {
            unsafe destroyFence(device.handle, fence, nil)
            unsafe destroyPool(device.handle, pool, nil)
            return nil
        }
        self.device = device
        unsafe self.pool = pool
        unsafe self.commandBuffer = commandBuffer
        unsafe self.fence = fence
        unsafe self.renderedSemaphore = semaphore
    }

    /// Record and submit the copy of `source`, which the render left in
    /// `VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL`, into `destination`, whose
    /// contents it replaces, and signal `signal` once the copy completes.
    /// Returns the copy's number for ``hasCompleted(_:)``, or nil when Vulkan
    /// refuses any step; nothing is then submitted.
    package func submit(
        source: VkImage, destination: VkImage, width: UInt32, height: UInt32,
        signal: VkSemaphore
    ) -> UInt64? {
        let dispatch = device.dispatch
        guard let resetFences = unsafe dispatch.vkResetFences,
            let resetPool = unsafe dispatch.vkResetCommandPool,
            let begin = unsafe dispatch.vkBeginCommandBuffer,
            let end = unsafe dispatch.vkEndCommandBuffer,
            let barrier = unsafe dispatch.vkCmdPipelineBarrier,
            let copy = unsafe dispatch.vkCmdCopyImage,
            let queueSubmit = unsafe dispatch.vkQueueSubmit
        else { return nil }

        guard waitForLastCopy() else { return nil }
        var fence: VkFence? = unsafe self.fence
        guard unsafe resetFences(device.handle, 1, &fence) == VK_SUCCESS,
            unsafe resetPool(device.handle, pool, 0) == VK_SUCCESS
        else { return nil }

        var beginInfo = unsafe VkCommandBufferBeginInfo()
        unsafe beginInfo.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        unsafe beginInfo.flags = VkCommandBufferUsageFlags(
            VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT.rawValue)
        guard unsafe begin(commandBuffer, &beginInfo) == VK_SUCCESS else { return nil }

        let colorRange = VkImageSubresourceRange(
            aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue),
            baseMipLevel: 0, levelCount: 1, baseArrayLayer: 0, layerCount: 1)
        let transfer = VkPipelineStageFlags(VK_PIPELINE_STAGE_TRANSFER_BIT.rawValue)
        let foreign = VK_QUEUE_FAMILY_FOREIGN_EXT

        // Acquire the destination from the device that scanned it out. Its
        // contents are replaced, so its layout before does not matter.
        var acquire = unsafe VkImageMemoryBarrier()
        unsafe acquire.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER
        unsafe acquire.dstAccessMask = VkAccessFlags(VK_ACCESS_TRANSFER_WRITE_BIT.rawValue)
        unsafe acquire.oldLayout = VK_IMAGE_LAYOUT_UNDEFINED
        unsafe acquire.newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL
        unsafe acquire.srcQueueFamilyIndex = foreign
        unsafe acquire.dstQueueFamilyIndex = device.graphicsQueueFamily
        unsafe acquire.image = destination
        unsafe acquire.subresourceRange = colorRange
        unsafe barrier(commandBuffer, transfer, transfer, 0, 0, nil, 0, nil, 1, &acquire)

        let layers = VkImageSubresourceLayers(
            aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue),
            mipLevel: 0, baseArrayLayer: 0, layerCount: 1)
        var region = VkImageCopy()
        region.srcSubresource = layers
        region.dstSubresource = layers
        region.extent = VkExtent3D(width: width, height: height, depth: 1)
        unsafe copy(
            commandBuffer, source, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, destination,
            VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region)

        // Release it back to the display device.
        var release = unsafe VkImageMemoryBarrier()
        unsafe release.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER
        unsafe release.srcAccessMask = VkAccessFlags(VK_ACCESS_TRANSFER_WRITE_BIT.rawValue)
        unsafe release.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL
        unsafe release.newLayout = VK_IMAGE_LAYOUT_GENERAL
        unsafe release.srcQueueFamilyIndex = device.graphicsQueueFamily
        unsafe release.dstQueueFamilyIndex = foreign
        unsafe release.image = destination
        unsafe release.subresourceRange = colorRange
        unsafe barrier(
            commandBuffer, transfer,
            VkPipelineStageFlags(VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT.rawValue), 0, 0, nil, 0,
            nil, 1, &release)
        guard unsafe end(commandBuffer) == VK_SUCCESS else { return nil }

        var waitSemaphore: VkSemaphore? = unsafe renderedSemaphore
        var waitStage = transfer
        var signalSemaphore: VkSemaphore? = unsafe signal
        var commandBuffer: VkCommandBuffer? = unsafe self.commandBuffer
        var info = unsafe VkSubmitInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO
        unsafe info.waitSemaphoreCount = 1
        unsafe info.signalSemaphoreCount = 1
        unsafe info.commandBufferCount = 1
        let submitted = withUnsafePointer(to: &waitSemaphore) { waits in
            withUnsafePointer(to: &waitStage) { stages in
                withUnsafePointer(to: &signalSemaphore) { signals in
                    withUnsafePointer(to: &commandBuffer) { buffers in
                        unsafe info.pWaitSemaphores = waits
                        unsafe info.pWaitDstStageMask = stages
                        unsafe info.pSignalSemaphores = signals
                        unsafe info.pCommandBuffers = buffers
                        return unsafe queueSubmit(device.graphicsQueue, 1, &info, self.fence)
                    }
                }
            }
        }
        guard submitted == VK_SUCCESS else { return nil }
        pending = true
        submissions += 1
        return submissions
    }

    /// Whether copy `submission` finished: a later copy waited for it, or
    /// the fence of the last one signaled.
    package func hasCompleted(_ submission: UInt64) -> Bool {
        guard submission == submissions, pending else { return true }
        guard unsafe device.dispatch.vkGetFenceStatus?(device.handle, fence) == VK_SUCCESS
        else { return false }
        pending = false
        return true
    }

    /// Wait for the last copy, if one is pending. Returns false when the wait
    /// fails.
    @discardableResult
    package func waitForLastCopy() -> Bool {
        guard pending else { return true }
        var fence: VkFence? = unsafe self.fence
        guard
            unsafe device.dispatch.vkWaitForFences?(device.handle, 1, &fence, VK_TRUE, UInt64.max)
                == VK_SUCCESS
        else { return false }
        pending = false
        return true
    }

    deinit {
        let dispatch = device.dispatch
        waitForLastCopy()
        unsafe dispatch.vkDestroySemaphore?(device.handle, renderedSemaphore, nil)
        unsafe dispatch.vkDestroyFence?(device.handle, self.fence, nil)
        unsafe dispatch.vkDestroyCommandPool?(device.handle, pool, nil)
    }
}
#endif
