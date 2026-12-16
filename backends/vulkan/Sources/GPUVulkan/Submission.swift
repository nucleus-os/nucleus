#if os(Linux)
internal import Glibc
internal import Vulkan
internal import VulkanC
internal import GPUCore

// A slot owns its command pool and export semaphore until the timeline
// reaches the submission. Each SYNC_FD export resets the binary semaphore.
@safe final class Submission {
    let pool: VkOwned<VkCommandPool>
    let command: VkCommandBuffer
    let ready: VkOwned<VkSemaphore>
    var serial: UInt64 = 0

    init(_ gpu: VulkanDeviceLifetime) throws(GPUError) {
        guard let owner = unsafe gpu.createCommandPool(queueFamily: gpu.graphicsQueueFamily) else {
            throw .deviceUnavailable("Command pool")
        }
        var info = unsafe VkCommandBufferAllocateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO
        unsafe info.commandPool = owner.handle
        unsafe info.commandBufferCount = 1
        var cmd: VkCommandBuffer?
        try unsafe checked(
            gpu.dispatch.vkAllocateCommandBuffers!(gpu.handle, &info, &cmd), "command buffer")
        unsafe command = cmd!
        unsafe pool = owner

        var export = unsafe VkExportSemaphoreCreateInfo()
        unsafe export.sType = VK_STRUCTURE_TYPE_EXPORT_SEMAPHORE_CREATE_INFO
        unsafe export.handleTypes = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT.rawValue
        var create = unsafe VkSemaphoreCreateInfo()
        unsafe create.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO
        var signal: VkSemaphore?
        let result = withUnsafePointer(to: &export) {
            unsafe create.pNext = UnsafeRawPointer($0)
            return unsafe gpu.dispatch.vkCreateSemaphore!(gpu.handle, &create, nil, &signal)
        }
        try checked(result, "sync_file semaphore")
        unsafe ready = VkOwned(adopting: signal!, device: gpu) { device, sem in
            unsafe gpu.dispatch.vkDestroySemaphore!(device, sem, nil)
        }
    }
}

@safe final class Queue {
    let gpu: VulkanDeviceLifetime
    let timeline: VkOwned<VkSemaphore>
    let slots: [Submission]
    var serial: UInt64 = 0
    var current: Submission { slots[Int((serial - 1) % UInt64(slots.count))] }
    var completed: UInt64 {
        var value: UInt64 = 0
        verify(unsafe gpu.dispatch.vkGetSemaphoreCounterValue!(gpu.handle, timeline.handle, &value))
        return value
    }
    private(set) var fd: Int32 = -1
    var output: Target?
    var colorAttachment: Target?
    var depthAttachment: Target?
    var storeDepth = false

    init(_ gpu: VulkanDeviceLifetime) throws(GPUError) {
        self.gpu = gpu
        var type = unsafe VkSemaphoreTypeCreateInfo()
        unsafe type.sType = VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO
        unsafe type.semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE
        var info = unsafe VkSemaphoreCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO
        var semaphore: VkSemaphore?
        let result = withUnsafePointer(to: &type) {
            unsafe info.pNext = UnsafeRawPointer($0)
            return unsafe gpu.dispatch.vkCreateSemaphore!(gpu.handle, &info, nil, &semaphore)
        }
        try checked(result, "timeline semaphore")
        unsafe timeline = VkOwned(adopting: semaphore!, device: gpu) { device, sem in
            unsafe gpu.dispatch.vkDestroySemaphore!(device, sem, nil)
        }
        slots = try [Submission(gpu), Submission(gpu), Submission(gpu)]
    }

    deinit {
        _ = unsafe gpu.dispatch.vkDeviceWaitIdle!(gpu.handle)
        if fd >= 0 { close(fd) }
    }

    private func verify(_ result: VkResult) {
        precondition(result == VK_SUCCESS, "Vulkan queue failed: \(result.rawValue)")
    }

    func begin() {
        serial += 1
        output = nil
        if fd >= 0 { close(fd); fd = -1 }
        let slot = current
        if slot.serial > completed {
            var wait = unsafe VkSemaphoreWaitInfo()
            unsafe wait.sType = VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO
            unsafe wait.semaphoreCount = 1
            unsafe withUnsafePointer(to: Optional(timeline.handle)) { semaphore in
                withUnsafePointer(to: slot.serial) { value in
                    unsafe wait.pSemaphores = semaphore
                    unsafe wait.pValues = value
                    verify(unsafe gpu.dispatch.vkWaitSemaphores!(gpu.handle, &wait, .max))
                }
            }
        }
        var info = unsafe VkCommandBufferBeginInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        unsafe info.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT.rawValue
        verify(unsafe gpu.dispatch.vkBeginCommandBuffer!(slot.command, &info))
    }

    func submit() {
        let slot = current
        verify(unsafe gpu.dispatch.vkEndCommandBuffer!(slot.command))
        var command = unsafe VkCommandBufferSubmitInfo()
        unsafe command.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO
        unsafe command.commandBuffer = slot.command
        var signal = unsafe VkSemaphoreSubmitInfo()
        unsafe signal.sType = VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO
        unsafe signal.semaphore = timeline.handle
        unsafe signal.value = serial
        unsafe signal.stageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
        var export = unsafe signal
        unsafe export.semaphore = slot.ready.handle
        unsafe export.value = 0
        var submit = unsafe VkSubmitInfo2()
        unsafe submit.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO_2
        unsafe submit.commandBufferInfoCount = 1
        unsafe submit.signalSemaphoreInfoCount = 2
        withUnsafePointer(to: &command) { commandPtr in
            unsafe [signal, export].withUnsafeBufferPointer { signals in
                unsafe submit.pCommandBufferInfos = commandPtr
                unsafe submit.pSignalSemaphoreInfos = signals.baseAddress
                verify(unsafe gpu.dispatch.vkQueueSubmit2!(gpu.graphicsQueue, 1, &submit, nil))
            }
        }
        slot.serial = serial
        var get = unsafe VkSemaphoreGetFdInfoKHR()
        unsafe get.sType = VK_STRUCTURE_TYPE_SEMAPHORE_GET_FD_INFO_KHR
        unsafe get.semaphore = slot.ready.handle
        unsafe get.handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT
        verify(unsafe gpu.dispatch.vkGetSemaphoreFdKHR!(gpu.handle, &get, &fd))
    }
}
#endif
