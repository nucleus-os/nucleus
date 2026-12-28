#if os(Linux) || os(Android) || os(Windows)
#if os(Android)
internal import Android
#elseif os(Linux)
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

// A slot owns its command pool and, where a window takes sync files, its
// export semaphore until the timeline reaches the submission. Each SYNC_FD
// export resets the binary semaphore. A Windows window waits for the timeline.
@safe final class Submission {
    private let storage: VulkanCommandSlot
    var command: VkCommandBuffer { unsafe storage.command.raw }
    #if !os(Windows)
    let ready: VkOwned<VK.Semaphore>
    #endif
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

        #if !os(Windows)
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
        #endif
    }
}

@safe final class Queue {
    let gpu: VulkanDeviceLifetime
    let api: QueueCommands
    /// Each submission signals it with its serial.
    let timeline: VkOwned<VK.Semaphore>
    #if os(Windows)
    /// The timeline, as a window imports it.
    let sharedTimeline: SharedHandle
    #endif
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
    /// The newest frame the GPU has, or had: a recording is not submitted yet.
    private var submitted: UInt64 { recording ? serial - 1 : serial }
    /// The newest frame the GPU has finished. A lost device's are all over.
    var completed: UInt64 {
        guard !gpu.isLost else { return submitted }
        var value: UInt64 = 0
        guard
            verify(
                .vkGetSemaphoreCounterValue,
                unsafe api.vkGetSemaphoreCounterValue(gpu.handle, timeline.handle.raw, &value))
        else { return submitted }
        return min(value, submitted)
    }
    /// Whether the slot the next frame takes has left the GPU.
    var hasFreeSlot: Bool { slots[Int(serial % UInt64(slots.count))].serial <= completed }
    #if !os(Windows)
    private(set) var fd: Int32 = -1
    #endif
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
        #if os(Windows)
        var detail = ""
        guard gpu.sharesImages,
            let timeline = gpu.makeTimeline(shared: true, report: { detail = $0 }),
            let shared = gpu.shareTimeline(timeline, report: { detail = $0 })
        else {
            throw .deviceUnavailable(
                detail.isEmpty ? "The driver shares no images between devices" : detail)
        }
        self.timeline = timeline
        sharedTimeline = shared
        #else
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
        #endif
        slots = try [
            Submission(gpu, api: api), Submission(gpu, api: api), Submission(gpu, api: api),
        ]
    }

    deinit {
        let result = unsafe api.vkDeviceWaitIdle(gpu.handle)
        precondition(result == VK_SUCCESS || result == VK_ERROR_DEVICE_LOST)
        #if !os(Windows)
        if fd >= 0 { close(fd) }
        #endif
    }

    /// Whether `command` succeeded, noting a device lost in it.
    @discardableResult
    private func verify(_ command: VK.DeviceDispatch.Command, _ result: VkResult) -> Bool {
        if result == VK_ERROR_DEVICE_LOST {
            gpu.markLost()
            return false
        }
        precondition(result == VK_SUCCESS, "\(command.rawValue) failed: \(result.rawValue)")
        return true
    }

    /// A recording has no signal yet. Only accepted submissions participate
    /// in an explicit drain or a slot reuse wait.
    func waitForSubmittedWork() { wait(through: submitted) }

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
        #if !os(Windows)
        if fd >= 0 { close(fd); fd = -1 }
        #endif
        let slot = current
        wait(through: slot.serial)
        slot.uses.removeAll(keepingCapacity: true)
        slot.descriptors.reset()
        slot.serial = 0
        recording = true
        var info = unsafe VkCommandBufferBeginInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        unsafe info.flags = VK.bits(VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT)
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
        var signals = unsafe [signal]
        #if !os(Windows)
        var export = unsafe signal
        unsafe export.semaphore = slot.ready.handle.raw
        unsafe export.value = 0
        unsafe signals.append(export)
        #endif
        var submit = unsafe VkSubmitInfo2()
        unsafe submit.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO_2
        unsafe submit.commandBufferInfoCount = 1
        unsafe submit.signalSemaphoreInfoCount = UInt32(signals.count)
        let accepted = withUnsafePointer(to: &command) { commandPtr in
            signals.withUnsafeBufferPointer { signals in
                unsafe submit.pCommandBufferInfos = commandPtr
                unsafe submit.pSignalSemaphoreInfos = signals.baseAddress
                return verify(
                    .vkQueueSubmit2,
                    unsafe api.vkQueueSubmit2(gpu.graphicsQueue.raw, 1, &submit, nil))
            }
        }
        recording = false
        slot.serial = serial
        guard accepted else { return }
        #if !os(Windows)
        var get = unsafe VkSemaphoreGetFdInfoKHR()
        unsafe get.sType = VK_STRUCTURE_TYPE_SEMAPHORE_GET_FD_INFO_KHR
        unsafe get.semaphore = slot.ready.handle.raw
        unsafe get.handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT
        verify(.vkGetSemaphoreFdKHR, unsafe api.vkGetSemaphoreFdKHR(gpu.handle, &get, &fd))
        #endif
    }
}
#endif
