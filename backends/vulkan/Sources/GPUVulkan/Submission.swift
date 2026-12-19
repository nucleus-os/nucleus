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

    init(_ gpu: VulkanDeviceLifetime, api: QueueCommands) throws(GPUError) {
        guard let owner = unsafe gpu.createCommandPool(queueFamily: gpu.graphicsQueueFamily) else {
            throw .deviceUnavailable("Command pool")
        }
        var info = unsafe VkCommandBufferAllocateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO
        unsafe info.commandPool = owner.handle
        unsafe info.commandBufferCount = 1
        var cmd: VkCommandBuffer?
        try unsafe checked(
            api.vkAllocateCommandBuffers(gpu.handle, &info, &cmd), "vkAllocateCommandBuffers")
        unsafe command = cmd!
        unsafe pool = owner

        var export = unsafe VkExportSemaphoreCreateInfo()
        unsafe export.handleTypes = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT.rawValue
        var create = unsafe VkSemaphoreCreateInfo()
        var signal: VkSemaphore?
        let result = unsafe VK.withInput(&create, &export) {
            unsafe api.vkCreateSemaphore(gpu.handle, $0.pointer, nil, &signal)
        }
        try checked(result, "vkCreateSemaphore (sync_file)")
        unsafe ready = VkOwned(adopting: signal!, device: gpu) { device, sem in
            unsafe api.vkDestroySemaphore(device, sem, nil)
        }
    }
}

@safe final class Queue {
    let gpu: VulkanDeviceLifetime
    let api: QueueCommands
    let timeline: VkOwned<VkSemaphore>
    let slots: [Submission]
    var serial: UInt64 = 0
    var current: Submission { slots[Int((serial - 1) % UInt64(slots.count))] }
    var completed: UInt64 {
        var value: UInt64 = 0
        verify(
            .vkGetSemaphoreCounterValue,
            unsafe api.vkGetSemaphoreCounterValue(gpu.handle, timeline.handle, &value))
        return value
    }
    private(set) var fd: Int32 = -1
    var output: Target?
    var colorAttachment: Target?
    var depthAttachment: Target?
    var storeDepth = false

    init(_ gpu: VulkanDeviceLifetime) throws(GPUError) {
        guard let api = QueueCommands(gpu.dispatch) else {
            throw .deviceUnavailable("Incomplete queue dispatch")
        }
        self.api = api
        self.gpu = gpu
        var type = unsafe VkSemaphoreTypeCreateInfo()
        unsafe type.semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE
        var info = unsafe VkSemaphoreCreateInfo()
        var semaphore: VkSemaphore?
        let result = unsafe VK.withInput(&info, &type) {
            unsafe api.vkCreateSemaphore(gpu.handle, $0.pointer, nil, &semaphore)
        }
        try checked(result, "vkCreateSemaphore (timeline)")
        unsafe timeline = VkOwned(adopting: semaphore!, device: gpu) { device, sem in
            unsafe api.vkDestroySemaphore(device, sem, nil)
        }
        slots = try [
            Submission(gpu, api: api), Submission(gpu, api: api), Submission(gpu, api: api),
        ]
    }

    deinit {
        _ = unsafe api.vkDeviceWaitIdle(gpu.handle)
        if fd >= 0 { close(fd) }
    }

    private func verify(_ command: VK.DeviceDispatch.Command, _ result: VkResult) {
        precondition(result == VK_SUCCESS, "\(command.rawValue) failed: \(result.rawValue)")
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
                    verify(.vkWaitSemaphores, unsafe api.vkWaitSemaphores(gpu.handle, &wait, .max))
                }
            }
        }
        var info = unsafe VkCommandBufferBeginInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        unsafe info.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT.rawValue
        verify(.vkBeginCommandBuffer, unsafe api.vkBeginCommandBuffer(slot.command, &info))
    }

    func submit() {
        let slot = current
        verify(.vkEndCommandBuffer, unsafe api.vkEndCommandBuffer(slot.command))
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
                verify(
                    .vkQueueSubmit2, unsafe api.vkQueueSubmit2(gpu.graphicsQueue, 1, &submit, nil))
            }
        }
        slot.serial = serial
        var get = unsafe VkSemaphoreGetFdInfoKHR()
        unsafe get.sType = VK_STRUCTURE_TYPE_SEMAPHORE_GET_FD_INFO_KHR
        unsafe get.semaphore = slot.ready.handle
        unsafe get.handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT
        verify(.vkGetSemaphoreFdKHR, unsafe api.vkGetSemaphoreFdKHR(gpu.handle, &get, &fd))
    }
}
#endif
