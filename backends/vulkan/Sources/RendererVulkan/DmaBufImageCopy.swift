// The copy that carries an image to a DMA-BUF another device reads: a frame
// from the image the GPU rendered it in to the buffer a different display
// device scans out, or a client's image to memory a GPU that does not sample
// its layout reads. Some GPUs cannot render into the layout another device
// takes but can copy into it: NVIDIA's Vulkan offers linear only as a copy
// destination, and vkms scans out linear only.

#if os(Linux)
import Glibc
package import RenderModel
package import Vulkan
internal import VulkanC

/// One copy on the graphics queue, between semaphores: it waits for its
/// source, copies it into the imported destination, releases the destination
/// to the foreign device, and signals the semaphore whose sync_file that
/// device waits on. It owns one command buffer, so a copy is recorded only
/// once the previous one completed. Its user owns the signal semaphore and
/// keeps the destination through the foreign device's reads. It retains its
/// device, and waits for its last copy before it releases its objects.
@safe package final class DmaBufImageCopy {
    /// What a copy reads.
    package enum Source {
        /// An image the render left in `VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL`,
        /// once the render signals the semaphore.
        case rendered(VkOwnedImageBox, RenderCompletionSemaphore)
        /// A client's image, imported for copying, which the copy acquires
        /// from its foreign owner in `VK_IMAGE_LAYOUT_GENERAL` and hands back
        /// in it, once the client's acquire fence signals. The copy consumes
        /// the fence; -1 when the client synchronizes implicitly.
        case client(VkOwnedImageBox, acquireFence: Int32)
    }

    private let device: VulkanDeviceLifetime
    private let api: TransferCommands
    private let encoding: VK.EncodingCommands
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
    /// What the copy in flight reads, writes, waits on and signals.
    private var pending: (VkOwnedImageBox, VkOwnedImageBox, AnyObject?, RenderCompletionSemaphore)?

    package init?(device: VulkanDeviceLifetime) {
        let dispatch = device.dispatch
        guard let api = TransferCommands(dispatch),
            let encoding = VK.EncodingCommands(dispatch),
            let resetPool = unsafe dispatch.vkResetCommandPool,
            let storage = VulkanCommandSlot(device: device),
            let completion = device.createFence()
        else { return nil }
        self.api = api
        self.encoding = encoding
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

    /// Record and submit the copy of `source` into `destination`. `areas` limits
    /// it to those pixels of a destination an earlier copy filled, which keeps
    /// the others; nil replaces everything. Signal `signal` once the copy completes.
    /// Returns the copy's ticket for ``hasCompleted(_:)``, or nil when Vulkan
    /// refuses any step; nothing is then submitted. A client source's acquire
    /// fence is consumed either way.
    package func submit(
        _ source: Source, into destination: VkOwnedImageBox, width: UInt32, height: UInt32,
        areas: Region? = nil, signal: RenderCompletionSemaphore
    ) -> Submission? {
        let image: VkOwnedImageBox
        var waitSemaphore: VK.Semaphore?
        let wait: AnyObject?
        let fromClient: Bool
        switch source {
        case .rendered(let rendered, let semaphore):
            guard semaphore.semaphore.belongs(to: device) else { return nil }
            image = rendered
            waitSemaphore = semaphore.semaphore.handle
            wait = semaphore
            fromClient = false
        case .client(let client, let acquireFence):
            image = client
            if acquireFence >= 0 {
                // Read before its client finished drawing, it could copy
                // half an image.
                guard
                    let acquire = ClientAcquireSemaphore(
                        device: device, consumingSyncFd: acquireFence)
                else { return nil }
                waitSemaphore = acquire.semaphore
                wait = acquire
            } else {
                wait = nil
            }
            fromClient = true
        }
        guard !lost, image.borrowed.belongs(to: device), destination.borrowed.belongs(to: device),
            signal.semaphore.belongs(to: device), poll()
        else { return nil }
        var fence: VkFence? = unsafe self.fence
        guard succeeded(unsafe api.vkResetFences(device.handle, 1, &fence)),
            succeeded(unsafe resetPool(device.handle, storage.pool.handle.raw, 0))
        else { return nil }

        let graphics = device.graphicsQueueFamily
        let foreign = VK_QUEUE_FAMILY_FOREIGN_EXT
        let colorRange = VkImageSubresourceRange(
            aspectMask: VK.ImageAspectFlags.colorBit.rawValue,
            baseMipLevel: 0, levelCount: 1, baseArrayLayer: 0, layerCount: 1)
        // An acquire follows the submission's wait and a release precedes its
        // signal, so the semaphores order each against the foreign device's
        // accesses and the barriers name only the copy's.
        func acquire(
            _ target: VkOwnedImageBox, from layout: VkImageLayout, to copying: VkImageLayout,
            for access: VK.AccessFlags2
        ) -> VkImageMemoryBarrier2 {
            unsafe VkImageMemoryBarrier2(
                srcStageMask: .copyBit, srcAccessMask: [], dstStageMask: .copyBit,
                dstAccessMask: access, oldLayout: layout, newLayout: copying,
                srcQueueFamilyIndex: foreign, dstQueueFamilyIndex: graphics,
                image: target.borrowed.handle, subresourceRange: colorRange)
        }
        func release(
            _ target: VkOwnedImageBox, from copying: VkImageLayout, after access: VK.AccessFlags2
        ) -> VkImageMemoryBarrier2 {
            unsafe VkImageMemoryBarrier2(
                srcStageMask: .copyBit, srcAccessMask: access, dstStageMask: [],
                dstAccessMask: [], oldLayout: copying, newLayout: VK_IMAGE_LAYOUT_GENERAL,
                srcQueueFamilyIndex: graphics, dstQueueFamilyIndex: foreign,
                image: target.borrowed.handle, subresourceRange: colorRange)
        }

        let recorded = storage.record(with: encoding) { recording in
            // Acquire the destination from the device that reads it, with its
            // contents unless the copy replaces them all. A client's image
            // comes from its client's device with its contents.
            let toDestination = unsafe acquire(
                destination,
                from: areas == nil ? VK_IMAGE_LAYOUT_UNDEFINED : VK_IMAGE_LAYOUT_GENERAL,
                to: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, for: .transferWriteBit)
            if fromClient {
                let barriers: [2 of VkImageMemoryBarrier2] = unsafe [
                    toDestination,
                    acquire(
                        image, from: VK_IMAGE_LAYOUT_GENERAL,
                        to: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, for: .transferReadBit),
                ]
                unsafe recording.pipelineBarrier2(imageMemoryBarriers: barriers.span)
            } else {
                let barriers: [1 of VkImageMemoryBarrier2] = unsafe [toDestination]
                unsafe recording.pipelineBarrier2(imageMemoryBarriers: barriers.span)
            }

            let layers = VkImageSubresourceLayers(
                aspectMask: VK.ImageAspectFlags.colorBit.rawValue,
                mipLevel: 0, baseArrayLayer: 0, layerCount: 1)
            let whole = RegionRect(
                x: 0, y: 0, width: Int32(width), height: Int32(height))
            let regions = (areas?.rectangles ?? [whole]).map { area in
                var region = VkImageCopy()
                region.srcSubresource = layers
                region.dstSubresource = layers
                region.srcOffset = VkOffset3D(x: area.x, y: area.y, z: 0)
                region.dstOffset = region.srcOffset
                region.extent = VkExtent3D(
                    width: UInt32(area.width), height: UInt32(area.height), depth: 1)
                return region
            }
            unsafe recording.copyImage(
                srcImage: image.borrowed.handle,
                srcImageLayout: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                dstImage: destination.borrowed.handle,
                dstImageLayout: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, regions: regions.span)

            // Release the destination to the device that reads it, and a
            // client's image back to its client in the layout it lent it.
            let fromDestination = unsafe release(
                destination, from: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, after: .transferWriteBit)
            if fromClient {
                let barriers: [2 of VkImageMemoryBarrier2] = unsafe [
                    fromDestination,
                    release(image, from: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, after: []),
                ]
                unsafe recording.pipelineBarrier2(imageMemoryBarriers: barriers.span)
            } else {
                let barriers: [1 of VkImageMemoryBarrier2] = unsafe [fromDestination]
                unsafe recording.pipelineBarrier2(imageMemoryBarriers: barriers.span)
            }
        }
        guard succeeded(recorded) else { return nil }

        let buffers: [1 of VkCommandBufferSubmitInfo] = unsafe [
            VkCommandBufferSubmitInfo(commandBuffer: storage.command, deviceMask: 0)
        ]
        // The signal covers the releases as well as the copy.
        let signals: [1 of VkSemaphoreSubmitInfo] = unsafe [
            VkSemaphoreSubmitInfo(
                semaphore: signal.semaphore.handle, value: 0, stageMask: .allCommandsBit,
                deviceIndex: 0)
        ]
        let submitted: VkResult
        if let waitSemaphore {
            let waits: [1 of VkSemaphoreSubmitInfo] = unsafe [
                VkSemaphoreSubmitInfo(
                    semaphore: waitSemaphore, value: 0, stageMask: .copyBit, deviceIndex: 0)
            ]
            submitted = unsafe encoding.queueSubmit2(
                device.graphicsQueue, waitSemaphoreInfos: waits.span,
                commandBufferInfos: buffers.span, signalSemaphoreInfos: signals.span,
                fence: completion.handle)
        } else {
            submitted = unsafe encoding.queueSubmit2(
                device.graphicsQueue, commandBufferInfos: buffers.span,
                signalSemaphoreInfos: signals.span, fence: completion.handle)
        }
        guard succeeded(submitted) else { return nil }
        pending = (image, destination, wait, signal)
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
