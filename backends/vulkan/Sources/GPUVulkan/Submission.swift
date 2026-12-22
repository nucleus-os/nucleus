#if os(Linux) || os(Android)
#if os(Android)
internal import Android
#else
internal import Glibc
#endif
internal import Vulkan
internal import VulkanC
internal import GPUCore

/// Only the device's recording owner mutates the last-use stamp.
protocol SubmissionResource: AnyObject {
    var device: VulkanDeviceLifetime { get }
    var lastUse: UInt64 { get set }
}

// A slot owns its command pool and export semaphore until the timeline
// reaches the submission. Each SYNC_FD export resets the binary semaphore.
@safe final class Submission {
    private let storage: VulkanCommandSlot
    var command: VkCommandBuffer { unsafe storage.command.raw }
    let ready: VkOwned<VK.Semaphore>
    var serial: UInt64 = 0
    // Resource handles may leave the device registry while the GPU still
    // reads their storage. Keep one strong reference per distinct use.
    var uses: [AnyObject] = []
    let descriptors: DescriptorSets

    init(_ gpu: VulkanDeviceLifetime, api: QueueCommands) throws(GPUError) {
        guard let storage = VulkanCommandSlot(device: gpu) else {
            throw .deviceUnavailable("Command pool and primary buffer")
        }
        self.storage = storage
        descriptors = DescriptorSets(gpu, api: api)

        var export = unsafe VkExportSemaphoreCreateInfo()
        unsafe export.handleTypes = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT.rawValue
        var create = unsafe VkSemaphoreCreateInfo()
        var signal: VkSemaphore?
        let result = unsafe VK.withInput(&create, &export) {
            unsafe api.vkCreateSemaphore(gpu.handle, $0.pointer, nil, &signal)
        }
        try checked(result, "vkCreateSemaphore (sync_file)")
        unsafe ready = VkOwned(adopting: VK.Semaphore(signal!), device: gpu) { device, sem in
            unsafe api.vkDestroySemaphore(device, sem.raw, nil)
        }
    }
}

@safe final class Queue {
    let gpu: VulkanDeviceLifetime
    let api: QueueCommands
    let timeline: VkOwned<VK.Semaphore>
    let slots: [Submission]
    private(set) var serial: UInt64 = 0
    private(set) var recording = false
    var activePass: UInt64?

    func use(_ resource: some SubmissionResource) {
        precondition(
            recording && resource.device === gpu, "Resource belongs to a different device or frame")
        guard resource.lastUse != serial else { return }
        current.uses.append(resource)
        resource.lastUse = serial
    }

    func releaseUses(through completed: UInt64) {
        for slot in slots where slot.serial != 0 && slot.serial <= completed {
            slot.uses.removeAll(keepingCapacity: true)
        }
    }

    var current: Submission { slots[Int((serial - 1) % UInt64(slots.count))] }
    var completed: UInt64 {
        var value: UInt64 = 0
        verify(
            .vkGetSemaphoreCounterValue,
            unsafe api.vkGetSemaphoreCounterValue(gpu.handle, timeline.handle.raw, &value))
        return value
    }
    /// Whether the slot the next frame takes has left the GPU.
    var hasFreeSlot: Bool { slots[Int(serial % UInt64(slots.count))].serial <= completed }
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
        unsafe timeline = VkOwned(adopting: VK.Semaphore(semaphore!), device: gpu) { device, sem in
            unsafe api.vkDestroySemaphore(device, sem.raw, nil)
        }
        slots = try [
            Submission(gpu, api: api), Submission(gpu, api: api), Submission(gpu, api: api),
        ]
    }

    deinit {
        let result = unsafe api.vkDeviceWaitIdle(gpu.handle)
        precondition(result == VK_SUCCESS || result == VK_ERROR_DEVICE_LOST)
        if fd >= 0 { close(fd) }
    }

    private func verify(_ command: VK.DeviceDispatch.Command, _ result: VkResult) {
        precondition(result == VK_SUCCESS, "\(command.rawValue) failed: \(result.rawValue)")
    }

    /// A recording has no signal yet. Only accepted submissions participate
    /// in an explicit drain or a slot reuse wait.
    func waitForSubmittedWork() {
        wait(through: recording ? serial - 1 : serial)
    }

    private func wait(through submitted: UInt64) {
        guard submitted != 0, submitted > completed else { return }
        var wait = unsafe VkSemaphoreWaitInfo()
        unsafe wait.sType = VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO
        unsafe wait.semaphoreCount = 1
        unsafe withUnsafePointer(to: Optional(timeline.handle.raw)) { semaphore in
            withUnsafePointer(to: submitted) { value in
                unsafe wait.pSemaphores = semaphore
                unsafe wait.pValues = value
                verify(.vkWaitSemaphores, unsafe api.vkWaitSemaphores(gpu.handle, &wait, .max))
            }
        }
    }

    func begin() {
        precondition(!recording)
        serial += 1
        output = nil
        if fd >= 0 { close(fd); fd = -1 }
        let slot = current
        wait(through: slot.serial)
        slot.uses.removeAll(keepingCapacity: true)
        slot.descriptors.reset()
        slot.serial = 0
        recording = true
        var info = unsafe VkCommandBufferBeginInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        unsafe info.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT.rawValue
        verify(.vkBeginCommandBuffer, unsafe api.vkBeginCommandBuffer(slot.command, &info))
    }

    func submit() {
        precondition(recording && activePass == nil)
        let slot = current
        verify(.vkEndCommandBuffer, unsafe api.vkEndCommandBuffer(slot.command))
        var command = unsafe VkCommandBufferSubmitInfo()
        unsafe command.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO
        unsafe command.commandBuffer = slot.command
        var signal = unsafe VkSemaphoreSubmitInfo()
        unsafe signal.sType = VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO
        unsafe signal.semaphore = timeline.handle.raw
        unsafe signal.value = serial
        unsafe signal.stageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
        var export = unsafe signal
        unsafe export.semaphore = slot.ready.handle.raw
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
                    .vkQueueSubmit2,
                    unsafe api.vkQueueSubmit2(gpu.graphicsQueue.raw, 1, &submit, nil))
            }
        }
        recording = false
        slot.serial = serial
        var get = unsafe VkSemaphoreGetFdInfoKHR()
        unsafe get.sType = VK_STRUCTURE_TYPE_SEMAPHORE_GET_FD_INFO_KHR
        unsafe get.semaphore = slot.ready.handle.raw
        unsafe get.handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT
        verify(.vkGetSemaphoreFdKHR, unsafe api.vkGetSemaphoreFdKHR(gpu.handle, &get, &fd))
    }
}
#endif
