import Glibc
import Testing
import Vulkan
import VulkanC

@testable import RendererVulkan

// Each device retains one isolated counter. Its queue and pool children use
// the same synthetic pointer for callbacks. No real loader sees these values.
private final class Driver {
    var attempts = 0
    var failAt = 0
    var live: Set<Int> = []
    var signaled = 0
    var allocate = true
    var resets = 0
    var submits = 0
    var waits = 0
    var end = VK_SUCCESS
    var submit = VK_SUCCESS
    var status = VK_NOT_READY
    var releasedImages = 0

    @unsafe func create(_ out: UnsafeMutablePointer<OpaquePointer?>?) -> VkResult {
        attempts += 1
        guard attempts != failAt else { return VK_ERROR_OUT_OF_DEVICE_MEMORY }
        live.insert(attempts)
        unsafe out?.pointee = OpaquePointer(bitPattern: attempts)
        return VK_SUCCESS
    }

    @unsafe func destroy(_ value: OpaquePointer?) {
        let key = Int(bitPattern: value)
        let removed = live.remove(key)
        #expect(removed == key)
    }

    func makeDevice() -> VulkanDeviceLifetime {
        let raw = unsafe OpaquePointer(Unmanaged.passRetained(self).toOpaque())
        let instance = unsafe VulkanInstanceLifetime(
            adopting: raw,
            dispatch: VK.InstanceDispatch(nil, commands: [], loader: { _, _ in nil }),
            destroy: { _, _ in })
        let dispatch = unsafe VK.DeviceDispatch(
            raw,
            commands: [
                .vkCreateCommandPool, .vkDestroyCommandPool, .vkAllocateCommandBuffers,
                .vkCreateFence, .vkDestroyFence, .vkCreateSemaphore, .vkDestroySemaphore,
                .vkGetSemaphoreFdKHR, .vkResetCommandPool, .vkResetFences, .vkBeginCommandBuffer,
                .vkCmdPipelineBarrier2, .vkCmdCopyImage, .vkCmdCopyBufferToImage,
                .vkCmdCopyImageToBuffer, .vkEndCommandBuffer, .vkQueueSubmit2,
                .vkGetFenceStatus, .vkWaitForFences, .vkImportSemaphoreFdKHR,
            ], loader: lookup)
        return unsafe VulkanDeviceLifetime(
            adopting: raw, dispatch: dispatch,
            destroy: { device, _ in
                unsafe Unmanaged<Driver>.fromOpaque(UnsafeRawPointer(device!)).release()
            }, instance: instance, physicalDevice: raw, graphicsQueue: raw, graphicsQueueFamily: 0)
    }
}

@unsafe private func state(_ raw: OpaquePointer?) -> Driver {
    unsafe Unmanaged<Driver>.fromOpaque(UnsafeRawPointer(raw!)).takeUnretainedValue()
}

@unsafe private func lookup(_ device: VkDevice?, _ name: UnsafePointer<CChar>?)
    -> PFN_vkVoidFunction?
{
    guard let name = unsafe name else { return nil }
    switch unsafe String(cString: name) {
    case "vkCreateCommandPool":
        let command: PFN_vkCreateCommandPool = { device, _, _, out in
            unsafe state(device).create(out)
        }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkDestroyCommandPool":
        let command: PFN_vkDestroyCommandPool = { device, handle, _ in
            unsafe state(device).destroy(handle)
        }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkAllocateCommandBuffers":
        let command: PFN_vkAllocateCommandBuffers = { device, _, out in
            guard unsafe state(device).allocate else { return VK_ERROR_OUT_OF_DEVICE_MEMORY }
            unsafe out?.pointee = device
            return VK_SUCCESS
        }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkCreateFence":
        let command: PFN_vkCreateFence = { device, info, _, out in
            if unsafe info?.pointee.flags == VK_FENCE_CREATE_SIGNALED_BIT.rawValue {
                unsafe state(device).signaled += 1
            }
            return unsafe state(device).create(out)
        }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkDestroyFence":
        let command: PFN_vkDestroyFence = { device, handle, _ in
            unsafe state(device).destroy(handle)
        }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkCreateSemaphore":
        let command: PFN_vkCreateSemaphore = { device, _, _, out in unsafe state(device).create(out)
        }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkDestroySemaphore":
        let command: PFN_vkDestroySemaphore = { device, handle, _ in
            unsafe state(device).destroy(handle)
        }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkGetSemaphoreFdKHR":
        let command: PFN_vkGetSemaphoreFdKHR = { _, _, _ in VK_ERROR_UNKNOWN }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkResetCommandPool":
        let command: PFN_vkResetCommandPool = { device, _, _ in
            unsafe state(device).resets += 1
            return VK_SUCCESS
        }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkResetFences":
        let command: PFN_vkResetFences = { _, _, _ in VK_SUCCESS }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkBeginCommandBuffer":
        let command: PFN_vkBeginCommandBuffer = { _, _ in VK_SUCCESS }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkCmdPipelineBarrier2":
        let command: PFN_vkCmdPipelineBarrier2 = { _, _ in }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkCmdCopyImage":
        let command: PFN_vkCmdCopyImage = { _, _, _, _, _, _, _ in }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkCmdCopyBufferToImage":
        let command: PFN_vkCmdCopyBufferToImage = { _, _, _, _, _, _ in }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkCmdCopyImageToBuffer":
        let command: PFN_vkCmdCopyImageToBuffer = { _, _, _, _, _, _ in }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkEndCommandBuffer":
        let command: PFN_vkEndCommandBuffer = { command in unsafe state(command).end }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkQueueSubmit2":
        let command: PFN_vkQueueSubmit2 = { queue, _, _, _ in
            unsafe state(queue).submits += 1
            return unsafe state(queue).submit
        }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkGetFenceStatus":
        let command: PFN_vkGetFenceStatus = { device, _ in unsafe state(device).status }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkWaitForFences":
        let command: PFN_vkWaitForFences = { device, _, _, _, _ in
            unsafe state(device).waits += 1
            return unsafe state(device).status
        }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    case "vkImportSemaphoreFdKHR":
        let command: PFN_vkImportSemaphoreFdKHR = { device, info in
            if unsafe state(device).submit == VK_SUCCESS { close(unsafe info!.pointee.fd) }
            return unsafe state(device).submit
        }
        return unsafe unsafeBitCast(command, to: PFN_vkVoidFunction.self)
    default: return nil
    }
}

@Suite struct VulkanTransferOwnershipTests {
    @Test(arguments: 0...6)
    func partialSwapchainBatch(failAt: Int) {
        let driver = Driver()
        driver.failAt = failAt
        let device = driver.makeDevice()
        do {
            let batch = unsafe SwapchainImage.acquire(
                [
                    OpaquePointer(bitPattern: 11), OpaquePointer(bitPattern: 12),
                    OpaquePointer(bitPattern: 13),
                ],
                of: Swapchain(), extent: VkExtent2D(width: 8, height: 4),
                format: VK_FORMAT_B8G8R8A8_UNORM, on: device)
            #expect((batch != nil) == (failAt == 0))
            if let batch {
                #expect(batch.count == 3)
                #expect(driver.signaled == 3)
                #expect(driver.live.count == 6)
                #expect(batch[0].shared.image.belongs(to: device))
                #expect(!batch[0].shared.image.belongs(to: driver.makeDevice()))
                #expect(batch[0].shared.width == 8 && batch[0].shared.height == 4)
            }
        }
        #expect(driver.live.isEmpty)
    }

    private final class Swapchain {}

    /// What a composer made of a swapchain's image and keeps for a submission.
    private final class Composed {
        let image: AnyObject
        init(_ image: AnyObject) { self.image = image }
    }

    @Test func aSwapchainLivesWhileASubmissionUsesItsImage() throws {
        let device = Driver().makeDevice()
        var submitted: Composed?
        weak var swapchain: Swapchain?
        do {
            let made = Swapchain()
            swapchain = made
            let batch = unsafe SwapchainImage.acquire(
                [OpaquePointer(bitPattern: 11)], of: made, extent: VkExtent2D(width: 8, height: 8),
                format: VK_FORMAT_B8G8R8A8_UNORM, on: device)
            let image = try #require(batch?.first).shared
            submitted = Composed(image.owner)
            image.composed = submitted
        }
        // The window was resized, and its presenter let go of the images.
        #expect(swapchain != nil)
        #expect(submitted?.image === swapchain)
        submitted = nil
        #expect(swapchain == nil)
    }

    @Test func replacementKeepsOldPresentEvidenceSeparate() throws {
        let driver = Driver()
        let device = driver.makeDevice()
        let replacement = driver.makeDevice()
        func acquire(on device: VulkanDeviceLifetime) throws -> SwapchainImage {
            let batch = unsafe SwapchainImage.acquire(
                [OpaquePointer(bitPattern: 11)], of: Swapchain(),
                extent: VkExtent2D(width: 8, height: 8), format: VK_FORMAT_B8G8R8A8_UNORM,
                on: device)
            return try #require(batch?.first)
        }
        do {
            let old = try acquire(on: device)
            let current = try acquire(on: replacement)
            let audit = SwapchainAudit()
            let first = audit.acquire()
            first.begin(.submission)
            old.arm(first)
            first.finish(.submission)
            let second = audit.acquire()
            second.begin(.submission)
            #expect(audit.live[.presentation] == [first.id])
            #expect(audit.live[.image] == [second.id])
            #expect(!old.presentationComplete)
            #expect(current.presentationComplete)
            func frame(_ signal: SwapchainImage) -> VulkanFrameTarget {
                VulkanFrameTarget(
                    image: current.shared.image, width: 8, height: 8,
                    format: VK_FORMAT_B8G8R8A8_UNORM, tiling: VK_IMAGE_TILING_OPTIMAL,
                    initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
                    usageFlags: [.colorAttachmentBit], queueFamily: 0, hasAlpha: false,
                    kind: .swapchainColor, signalSemaphore: signal.ready.borrowed)
            }
            #expect(frame(current).belongs(to: replacement))
            #expect(!frame(current).belongs(to: device))
            #expect(!frame(old).belongs(to: replacement))
            driver.status = VK_SUCCESS
            #expect(old.presentationComplete)
            old.retirePresentation()
            #expect(audit.live[.presentation]?.isEmpty == true)
            #expect(audit.live[.submission] == [second.id])
            second.finish(.submission)
            second.finish(.image)
            audit.verifyDrained()
        }
        #expect(driver.live.isEmpty)
    }

    @Test func poolChildrenAndPartialAllocation() {
        for failure in 0...2 {
            let driver = Driver()
            driver.failAt = failure
            driver.allocate = failure != 0
            let copy = DmaBufImageCopy(device: driver.makeDevice())
            #expect(copy == nil)
            #expect(driver.live.isEmpty)
        }
    }

    private func submit(_ copy: DmaBufImageCopy, _ device: VulkanDeviceLifetime) throws
        -> DmaBufImageCopy.Submission?
    {
        func image(_ index: Int) -> VkOwnedImageBox {
            let owner = unsafe VkOwned(
                adopting: VK.Image(OpaquePointer(bitPattern: index)!),
                device: device
            ) { raw, _ in unsafe state(raw).releasedImages += 1 }
            return VkOwnedImageBox(consuming: owner)
        }
        return copy.submit(
            .rendered(image(101), try #require(RenderCompletionSemaphore(device: device))),
            into: image(102), width: 8, height: 8,
            signal: try #require(RenderCompletionSemaphore(device: device)))
    }

    @Test func delayedCompletionAndReplacement() throws {
        let driver = Driver()
        let device = driver.makeDevice()
        let replacement = driver.makeDevice()
        do {
            let first = try #require(DmaBufImageCopy(device: device))
            let other = try #require(DmaBufImageCopy(device: device))
            let next = try #require(DmaBufImageCopy(device: replacement))
            let ticket = try #require(try submit(first, device))
            #expect(driver.releasedImages == 0)
            #expect(!first.hasCompleted(ticket))
            #expect(try submit(first, device) == nil)
            #expect(try submit(next, device) == nil)
            #expect(driver.resets == 1)
            #expect(driver.releasedImages == 4)
            let independent = try #require(try submit(other, device))
            driver.status = VK_SUCCESS
            #expect(other.hasCompleted(independent))
            #expect(!other.hasCompleted(ticket))
            #expect(!next.hasCompleted(ticket))
            #expect(driver.releasedImages == 6)
            #expect(first.hasCompleted(ticket))
            #expect(driver.releasedImages == 8)
            driver.status = VK_NOT_READY
            let second = try #require(try submit(first, device))
            #expect(first.hasCompleted(ticket))
            #expect(!first.hasCompleted(second))
            driver.status = VK_SUCCESS
            #expect(driver.waits == 0)
        }
        #expect(driver.waits == 1)
        #expect(driver.releasedImages == 10)
        #expect(driver.live.isEmpty)
    }

    @Test func abandonedRejectedAndLost() throws {
        let driver = Driver()
        let device = driver.makeDevice()
        do {
            let copy = try #require(DmaBufImageCopy(device: device))
            driver.end = VK_ERROR_OUT_OF_HOST_MEMORY
            #expect(try submit(copy, device) == nil)
            #expect(driver.submits == 0)
            driver.end = VK_SUCCESS
            driver.submit = VK_ERROR_OUT_OF_DEVICE_MEMORY
            #expect(try submit(copy, device) == nil)
            #expect(driver.releasedImages == 4)
            driver.submit = VK_SUCCESS
            let ticket = try #require(try submit(copy, device))
            driver.status = VK_ERROR_DEVICE_LOST
            #expect(!copy.hasCompleted(ticket))
            #expect(try submit(copy, device) == nil)
            #expect(driver.resets == 3)
            #expect(driver.submits == 2)
        }
        #expect(driver.waits == 0)
        #expect(driver.releasedImages == 8)
        #expect(driver.live.isEmpty)
    }

    @Test(arguments: [true, false])
    func syncDescriptorTransfer(success: Bool) throws {
        let driver = Driver()
        driver.submit = success ? VK_SUCCESS : VK_ERROR_INVALID_EXTERNAL_HANDLE
        let device = driver.makeDevice()
        var ends: [Int32] = [-1, -1]
        let result = unsafe pipe(&ends)
        try #require(result == 0)
        defer { close(ends[1]) }
        do {
            let acquired = ClientAcquireSemaphore(device: device, consumingSyncFd: ends[0])
            #expect((acquired != nil) == success)
            var status = pollfd(fd: ends[1], events: 0, revents: 0)
            let ready = unsafe poll(&status, 1, 0)
            #expect(ready == 1 && status.revents & Int16(POLLERR) != 0)
        }
        #expect(driver.live.isEmpty)
    }
}
