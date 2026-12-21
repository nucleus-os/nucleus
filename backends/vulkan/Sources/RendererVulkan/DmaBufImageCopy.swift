// The copy that carries a frame from the image the GPU rendered it in to a
// DMA-BUF another device scans out. Some GPUs cannot render into the layout a
// different display device takes but can copy into it: NVIDIA's Vulkan offers
// linear only as a copy destination, and vkms scans out linear only.

#if os(Linux)
package import Vulkan
internal import VulkanC

/// One frame's copy on the graphics queue, between two semaphores: it waits
/// for the render to signal the supplied semaphore, copies the rendered image
/// into the imported destination, releases the destination to the foreign
/// device, and signals the semaphore whose sync_file that device waits on.
/// It owns one command buffer, so a copy is recorded only once the previous
/// one completed. The presenter reserves the slot through copy and
/// display retirement and owns both semaphores. It retains its device, and
/// waits for its last copy before it releases its objects.
@safe package final class DmaBufImageCopy {
    private let device: VulkanDeviceLifetime
    private let api: TransferCommands
    private let copyImage: PFN_vkCmdCopyImage
    private let resetPool: PFN_vkResetCommandPool
    private let storage: VulkanCommandSlot
    private let completion: VkOwned<VK.Fence>
    private var fence: VkFence { unsafe completion.handle.raw }

    /// A ticket stays distinct even if a replacement device reuses every
    /// pointer and the new fence has the same submission count.
    package struct Submission {
        fileprivate let scope: Scope
        fileprivate let serial: UInt64
    }

    fileprivate final class Scope {
        let generation: VulkanDeviceGeneration
        init(_ device: VulkanDeviceLifetime) { generation = device.generation }
    }

    private let scope: Scope
    private var submissions: UInt64 = 0
    /// Whether a copy found the device lost. It records the loss on the
    /// device too, so the renderer replaces it at once rather than when its
    /// next frame finds it lost.
    private var lost = false {
        didSet { if lost { device.markLost() } }
    }
    private var pending:
        (
            VkOwnedImageBox, VkOwnedImageBox,
            RenderCompletionSemaphore, RenderCompletionSemaphore
        )?

    package init?(device: VulkanDeviceLifetime) {
        let dispatch = device.dispatch
        guard let api = TransferCommands(dispatch),
            let copyImage = unsafe dispatch.vkCmdCopyImage,
            let resetPool = unsafe dispatch.vkResetCommandPool,
            let storage = VulkanCommandSlot(device: device),
            let completion = device.createFence()
        else { return nil }
        self.api = api
        unsafe self.copyImage = copyImage
        unsafe self.resetPool = resetPool
        self.device = device
        self.scope = Scope(device)
        self.storage = storage
        self.completion = completion
    }

    private func succeeded(_ result: VkResult) -> Bool {
        if result == VK_ERROR_DEVICE_LOST { lost = true }
        return result == VK_SUCCESS
    }

    /// Record and submit the copy of `source`, which the render left in
    /// `VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL`, into `destination`, whose
    /// contents it replaces, and signal `signal` once the copy completes.
    /// Returns the copy's ticket for ``hasCompleted(_:)``, or nil when Vulkan
    /// refuses any step; nothing is then submitted.
    package func submit(
        source: VkOwnedImageBox, destination: VkOwnedImageBox, width: UInt32, height: UInt32,
        waitingOn renderedSemaphore: RenderCompletionSemaphore, signal: RenderCompletionSemaphore
    ) -> Submission? {
        guard !lost, source.borrowed.belongs(to: device), destination.borrowed.belongs(to: device),
            renderedSemaphore.semaphore.belongs(to: device), signal.semaphore.belongs(to: device),
            poll()
        else { return nil }
        var fence: VkFence? = unsafe self.fence
        guard succeeded(unsafe api.vkResetFences(device.handle, 1, &fence)),
            succeeded(unsafe resetPool(device.handle, storage.pool.handle.raw, 0))
        else { return nil }
        let commandBuffer = unsafe storage.command.raw
        var beginInfo = unsafe VkCommandBufferBeginInfo()
        unsafe beginInfo.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        unsafe beginInfo.flags = VkCommandBufferUsageFlags(
            VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT.rawValue)
        guard succeeded(unsafe api.vkBeginCommandBuffer(commandBuffer, &beginInfo)) else {
            return nil
        }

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
        unsafe acquire.image = destination.borrowed.handle.raw
        unsafe acquire.subresourceRange = colorRange
        unsafe api.vkCmdPipelineBarrier(
            commandBuffer, transfer, transfer, 0, 0, nil, 0, nil, 1, &acquire)

        let layers = VkImageSubresourceLayers(
            aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue),
            mipLevel: 0, baseArrayLayer: 0, layerCount: 1)
        var region = VkImageCopy()
        region.srcSubresource = layers
        region.dstSubresource = layers
        region.extent = VkExtent3D(width: width, height: height, depth: 1)
        unsafe copyImage(
            commandBuffer, source.borrowed.handle.raw, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            destination.borrowed.handle.raw,
            VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region)

        // Release it back to the display device.
        var release = unsafe VkImageMemoryBarrier()
        unsafe release.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER
        unsafe release.srcAccessMask = VkAccessFlags(VK_ACCESS_TRANSFER_WRITE_BIT.rawValue)
        unsafe release.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL
        unsafe release.newLayout = VK_IMAGE_LAYOUT_GENERAL
        unsafe release.srcQueueFamilyIndex = device.graphicsQueueFamily
        unsafe release.dstQueueFamilyIndex = foreign
        unsafe release.image = destination.borrowed.handle.raw
        unsafe release.subresourceRange = colorRange
        unsafe api.vkCmdPipelineBarrier(
            commandBuffer, transfer,
            VkPipelineStageFlags(VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT.rawValue), 0, 0, nil, 0,
            nil, 1, &release)
        guard succeeded(unsafe api.vkEndCommandBuffer(commandBuffer)) else { return nil }

        var waitSemaphore: VkSemaphore? = unsafe renderedSemaphore.semaphore.handle.raw
        var waitStage = transfer
        var signalSemaphore: VkSemaphore? = unsafe signal.semaphore.handle.raw
        var recorded: VkCommandBuffer? = unsafe commandBuffer
        var info = unsafe VkSubmitInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO
        unsafe info.waitSemaphoreCount = 1
        unsafe info.signalSemaphoreCount = 1
        unsafe info.commandBufferCount = 1
        let submitted = withUnsafePointer(to: &waitSemaphore) { waits in
            withUnsafePointer(to: &waitStage) { stages in
                withUnsafePointer(to: &signalSemaphore) { signals in
                    withUnsafePointer(to: &recorded) { buffers in
                        unsafe info.pWaitSemaphores = waits
                        unsafe info.pWaitDstStageMask = stages
                        unsafe info.pSignalSemaphores = signals
                        unsafe info.pCommandBuffers = buffers
                        return unsafe api.vkQueueSubmit(
                            device.graphicsQueue.raw, 1, &info, self.fence)
                    }
                }
            }
        }
        guard succeeded(submitted) else { return nil }
        pending = (source, destination, renderedSemaphore, signal)
        submissions += 1
        return Submission(scope: scope, serial: submissions)
    }

    package func hasCompleted(_ submission: Submission) -> Bool {
        guard submission.scope.generation === device.generation, submission.scope === scope else {
            return false
        }
        return submission.serial < submissions || poll()
    }

    private func poll() -> Bool {
        guard pending != nil else { return true }
        guard !lost, succeeded(unsafe api.vkGetFenceStatus(device.handle, fence)) else {
            return false
        }
        pending = nil
        return true
    }

    /// Teardown only. Device loss ends use without certifying a successful copy.
    @discardableResult
    package func waitForLastCopy() -> Bool {
        guard pending != nil else { return true }
        var fence: VkFence? = unsafe self.fence
        guard !lost,
            succeeded(unsafe api.vkWaitForFences(device.handle, 1, &fence, VK_TRUE, UInt64.max))
        else { return false }
        pending = nil
        return true
    }

    deinit {
        let finished = waitForLastCopy()
        precondition(finished || lost, "Cannot release a pending copy")
    }
}
#endif
