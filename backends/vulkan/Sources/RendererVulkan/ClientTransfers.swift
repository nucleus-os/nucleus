internal import NucleusRendering
// Client images that reach their textures in the renderer's own submission.
// Graphite copies an upload into a transfer buffer it chooses while it
// records, on the main actor, and takes complete images only. Here a writer
// fills exported system memory off the main actor, and one submission a
// frame, ahead of Graphite's, transfers the rows that changed into each
// surface's texture. Graphite samples that texture and never writes it.

#if os(Linux)
import Glibc
import NucleusDiagnostics
internal import Renderer
import SkiaGraphiteBridge
import Vulkan
import VulkanC

/// System memory a client image is staged in, exported as a DMA-BUF a writer
/// in another process maps. The transfers keep it alive while one reads it.
@MainActor
@safe final class ClientStagingBuffer: ClientStaging {
    let byteCount: Int
    /// The DMA-BUF of the memory. The buffer closes it.
    let descriptor: Int32
    /// The buffer, which frees its memory with it.
    private let storage: VkOwned<VkBuffer>
    /// The device the buffer belongs to: only its transfers may read it.
    let device: VulkanDeviceLifetime

    var buffer: VkBuffer { unsafe storage.handle }

    private init(
        byteCount: Int, descriptor: Int32, storage: consuming VkOwned<VkBuffer>,
        device: VulkanDeviceLifetime
    ) {
        self.byteCount = byteCount
        self.descriptor = descriptor
        unsafe self.storage = storage
        self.device = device
    }

    deinit { close(descriptor) }

    /// Storage of `byteCount` bytes in host memory the CPU writes through its
    /// cache, or nil when the device refuses any step.
    static func allocate(device: VulkanDeviceLifetime, byteCount: Int) -> ClientStagingBuffer? {
        let dispatch = device.dispatch
        let handle = unsafe device.handle
        guard byteCount > 0,
            let createBuffer = unsafe dispatch.vkCreateBuffer,
            let destroyBuffer = unsafe dispatch.vkDestroyBuffer,
            let getRequirements = unsafe dispatch.vkGetBufferMemoryRequirements,
            let allocateMemory = unsafe dispatch.vkAllocateMemory,
            let freeMemory = unsafe dispatch.vkFreeMemory,
            let bindMemory = unsafe dispatch.vkBindBufferMemory,
            let getMemoryFd = unsafe dispatch.vkGetMemoryFdKHR
        else { return nil }
        let dmaBuf = VK.ExternalMemoryHandleTypeFlags.dmaBufBitEXT.rawValue

        var buffer: VkBuffer? = nil
        var external = unsafe VkExternalMemoryBufferCreateInfo()
        unsafe external.sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_BUFFER_CREATE_INFO
        unsafe external.handleTypes = dmaBuf
        let created = withUnsafePointer(to: &external) { externalPointer -> VkResult in
            var info = unsafe VkBufferCreateInfo()
            unsafe info.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO
            unsafe info.pNext = UnsafeRawPointer(externalPointer)
            unsafe info.size = VkDeviceSize(byteCount)
            unsafe info.usage = VkBufferUsageFlags(VK_BUFFER_USAGE_TRANSFER_SRC_BIT.rawValue)
            unsafe info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
            return unsafe createBuffer(handle, &info, nil, &buffer)
        }
        guard created == VK_SUCCESS, let buffer = unsafe buffer else { return nil }
        var memory: VkDeviceMemory? = nil
        var adopted = false
        defer {
            if !adopted {
                unsafe destroyBuffer(handle, buffer, nil)
                if let memory = unsafe memory { unsafe freeMemory(handle, memory, nil) }
            }
        }

        var requirements = VkMemoryRequirements()
        unsafe getRequirements(handle, buffer, &requirements)
        guard
            let typeIndex = clientMemoryType(
                device: device, allowed: requirements.memoryTypeBits, host: true)
        else { return nil }
        var export = unsafe VkExportMemoryAllocateInfo()
        unsafe export.sType = VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO
        unsafe export.handleTypes = dmaBuf
        let allocated = withUnsafePointer(to: &export) { exportPointer -> VkResult in
            var info = unsafe VkMemoryAllocateInfo()
            unsafe info.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO
            unsafe info.pNext = UnsafeRawPointer(exportPointer)
            unsafe info.allocationSize = requirements.size
            unsafe info.memoryTypeIndex = typeIndex
            return unsafe allocateMemory(handle, &info, nil, &memory)
        }
        guard allocated == VK_SUCCESS, let bound = unsafe memory,
            unsafe bindMemory(handle, buffer, bound, 0) == VK_SUCCESS
        else { return nil }

        var getFd = unsafe VkMemoryGetFdInfoKHR()
        unsafe getFd.sType = VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR
        unsafe getFd.memory = bound
        unsafe getFd.handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT
        var fd: Int32 = -1
        guard unsafe getMemoryFd(handle, &getFd, &fd) == VK_SUCCESS, fd >= 0 else { return nil }

        adopted = true
        let owned = unsafe VkOwned(
            adopting: buffer, device: device,
            destroy: { device, buffer in
                unsafe destroyBuffer(device, buffer, nil)
                unsafe freeMemory(device, bound, nil)
            })
        return unsafe ClientStagingBuffer(
            byteCount: byteCount, descriptor: fd, storage: owned, device: device)
    }
}

/// The memory type for client storage among `allowed`: system memory the CPU
/// writes through its cache for staging, the GPU's own memory for a texture.
private func clientMemoryType(device: VulkanDeviceLifetime, allowed: UInt32, host: Bool)
    -> UInt32?
{
    guard
        let getProperties = unsafe device.instance.dispatch.vkGetPhysicalDeviceMemoryProperties
    else { return nil }
    var properties = VkPhysicalDeviceMemoryProperties()
    unsafe getProperties(device.physicalDevice, &properties)
    let flags = withUnsafeBytes(of: properties.memoryTypes) { bytes in
        unsafe bytes.bindMemory(to: VkMemoryType.self).map(\.propertyFlags)
    }
    let deviceLocal = VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT.rawValue
    let visible = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT.rawValue
    let cached = VK_MEMORY_PROPERTY_HOST_CACHED_BIT.rawValue
    let indices = (0..<Int(properties.memoryTypeCount)).filter {
        allowed & (1 << UInt32($0)) != 0
    }
    let index: Int?
    if host {
        let mappable = indices.filter { flags[$0] & visible != 0 }
        index =
            mappable.first { flags[$0] & cached != 0 && flags[$0] & deviceLocal == 0 }
            ?? mappable.first { flags[$0] & cached != 0 } ?? mappable.first
    } else {
        index = indices.first { flags[$0] & deviceLocal != 0 } ?? indices.first
    }
    return index.map { UInt32($0) }
}

/// A client surface's texture: the complete image the transfers keep current
/// and Graphite samples.
@MainActor
@safe private final class ClientTexture {
    /// Graphite's image of the texture, in the layout the transfers leave.
    /// Released before the texture it borrows.
    let sampled: nucleus.skia.Image
    /// The image, which frees its memory with it.
    let image: VkOwned<VkImage>
    let width: Int32
    let height: Int32
    let opaque: Bool
    /// Whether a submitted transfer filled it. Until then its content and
    /// layout are undefined.
    var filled = false
    /// Submitted transfers into it that have not been seen to finish.
    var writers = 0

    init(
        sampled: nucleus.skia.Image, image: consuming VkOwned<VkImage>, width: Int32,
        height: Int32, opaque: Bool
    ) {
        unsafe self.sampled = unsafe sampled
        unsafe self.image = image
        self.width = width
        self.height = height
        self.opaque = opaque
    }
}

/// Two queries per traced command slot, reset on the queue before use.
/// The transfer fence protects both the commands and the query results.
@MainActor
@safe private final class TransferTimestamps {
    private let device: VulkanDeviceLifetime
    private let pool: VkQueryPool
    private let period: Double
    private let mask: UInt64

    init?(device: VulkanDeviceLifetime) {
        let api = device.instance.dispatch
        let dispatch = device.dispatch
        guard let properties = unsafe api.vkGetPhysicalDeviceProperties,
            let families = unsafe api.vkGetPhysicalDeviceQueueFamilyProperties,
            let create = unsafe dispatch.vkCreateQueryPool,
            unsafe dispatch.vkDestroyQueryPool != nil,
            unsafe dispatch.vkCmdResetQueryPool != nil,
            unsafe dispatch.vkCmdWriteTimestamp != nil,
            unsafe dispatch.vkGetQueryPoolResults != nil
        else { return nil }
        var count: UInt32 = 0
        unsafe families(device.physicalDevice, &count, nil)
        var queues = Array(repeating: VkQueueFamilyProperties(), count: Int(count))
        unsafe families(device.physicalDevice, &count, &queues)
        guard device.graphicsQueueFamily < count else { return nil }
        let bits = queues[Int(device.graphicsQueueFamily)].timestampValidBits
        guard (1...64).contains(bits) else { return nil }
        mask = UInt64.max >> (64 - bits)
        var props = VkPhysicalDeviceProperties()
        unsafe properties(device.physicalDevice, &props)
        period = Double(props.limits.timestampPeriod)
        var info = unsafe VkQueryPoolCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO
        unsafe info.queryType = VK_QUERY_TYPE_TIMESTAMP
        unsafe info.queryCount = 2
        var pool: VkQueryPool?
        guard unsafe create(device.handle, &info, nil, &pool) == VK_SUCCESS,
            let pool = unsafe pool
        else { return nil }
        unsafe self.pool = pool
        self.device = device
    }

    @unsafe func start(_ commands: VkCommandBuffer) {
        unsafe device.dispatch.vkCmdResetQueryPool?(commands, pool, 0, 2)
        unsafe device.dispatch.vkCmdWriteTimestamp?(
            commands, VK_PIPELINE_STAGE_TRANSFER_BIT, pool, 0)
    }

    @unsafe func stop(_ commands: VkCommandBuffer) {
        unsafe device.dispatch.vkCmdWriteTimestamp?(
            commands, VK_PIPELINE_STAGE_TRANSFER_BIT, pool, 1)
    }

    func elapsedNs() -> UInt64? {
        // No WAIT flag. A missing result must never delay reuse of this slot.
        var times: [UInt64] = [0, 0]
        guard
            unsafe device.dispatch.vkGetQueryPoolResults?(
                device.handle, pool, 0, 2,
                16, &times, 8, VkQueryResultFlags(VK_QUERY_RESULT_64_BIT.rawValue)) == VK_SUCCESS
        else { return nil }
        let ns = Double((times[1] &- times[0]) & mask) * period
        return UInt64(exactly: ns.rounded())
    }

    isolated deinit { unsafe device.dispatch.vkDestroyQueryPool?(device.handle, pool, nil) }
}

/// The transfers of client images into their textures: one submission a
/// frame on the graphics queue, ahead of the frame that samples them. A
/// staging lease returns when its transfer's fence signals. A texture is
/// destroyed after the last frame that sampled it and the last transfer that
/// wrote it.
@MainActor
@safe final class ClientTransfers {
    private let device: VulkanDeviceLifetime
    private let pool: VkCommandPool
    /// The texture each client surface displays.
    private var textures: [UInt64: ClientTexture] = [:]
    /// Replaced or released textures a submitted frame may still sample.
    private var retired: [(serial: UInt64, texture: ClientTexture)] = []

    private struct Transfer {
        var clientSurfaceID: UInt64
        var texture: ClientTexture
        /// The last submission that may sample the texture this one replaces.
        var previousRetirementSerial: UInt64
        var staging: ClientStagingBuffer
        var lease: AnyObject?
        var stride: Int
        var rows: [Range<Int>]
    }
    /// The staged transfers, in arrival order. A texture one of them creates
    /// displays nothing until they are submitted.
    private var batch: [Transfer] = []

    @safe private struct Slot {
        var commands: VkCommandBuffer
        var fence: VkFence
        var timestamps: TransferTimestamps?
    }
    private var idle: [Slot] = []

    private struct Submission {
        var slot: Slot
        /// What the transfers read and write, alive until the fence signals.
        var transfers: [Transfer]
        var measure: (@MainActor (UInt64?) -> Void)?
    }
    /// Submissions whose fences have not been seen signaled, oldest first.
    private var submitted: [Submission] = []

    init?(device: VulkanDeviceLifetime) {
        guard let createPool = unsafe device.dispatch.vkCreateCommandPool else { return nil }
        var info = unsafe VkCommandPoolCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO
        unsafe info.flags = VkCommandPoolCreateFlags(
            VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT.rawValue)
        unsafe info.queueFamilyIndex = device.graphicsQueueFamily
        var pool: VkCommandPool? = nil
        guard unsafe createPool(device.handle, &info, nil, &pool) == VK_SUCCESS,
            let pool = unsafe pool
        else { return nil }
        self.device = device
        unsafe self.pool = pool
    }

    /// Stage a transfer of `upload` into `clientSurfaceID`'s texture and
    /// return Graphite's image of that texture, which holds the upload once
    /// the staged transfers are submitted. An upload of another size takes a
    /// new texture; the one it replaces retires at `previousRetirementSerial`.
    /// Returns nil when the upload carries rows alone and no texture holds
    /// their image, or when Vulkan refuses a texture; nothing is then staged.
    func stage(
        _ upload: ClientUpload, forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder, retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image? {
        guard let staging = upload.staging as? ClientStagingBuffer, staging.device === device
        else { return nil }
        let staged = batch.last { $0.clientSurfaceID == clientSurfaceID }?.texture
        var texture = staged ?? textures[clientSurfaceID]
        if let existing = texture,
            existing.width != upload.width || existing.height != upload.height
                || existing.opaque != upload.opaque
        {
            texture = nil
        }
        if upload.rows != nil {
            // Rows update an image a transfer already wrote, or one staged
            // ahead of this one.
            guard let texture, texture.filled || texture === staged else { return nil }
        }
        guard
            let target = unsafe texture
                ?? makeTexture(
                    width: upload.width, height: upload.height, opaque: upload.opaque,
                    recorder: recorder)
        else { return nil }
        batch.append(
            Transfer(
                clientSurfaceID: clientSurfaceID, texture: target,
                previousRetirementSerial: previousRetirementSerial, staging: staging,
                lease: upload.lease, stride: upload.stride,
                rows: upload.rows ?? [0..<Int(upload.height)]))
        return unsafe target.sampled
    }

    /// Submit the staged transfers as one submission. Returns false when
    /// Vulkan refuses any step; nothing is then submitted, the transfers are
    /// dropped and every surface displays what it did. With no transfers it
    /// submits nothing.
    func submit(measure: (@MainActor (UInt64?) -> Void)?) -> Bool {
        guard !batch.isEmpty else { return true }
        let transfers = batch
        batch.removeAll(keepingCapacity: true)
        poll()
        let dispatch = device.dispatch
        guard let resetFences = unsafe dispatch.vkResetFences,
            let begin = unsafe dispatch.vkBeginCommandBuffer,
            let end = unsafe dispatch.vkEndCommandBuffer,
            let barrier = unsafe dispatch.vkCmdPipelineBarrier,
            let copy = unsafe dispatch.vkCmdCopyBufferToImage,
            let queueSubmit = unsafe dispatch.vkQueueSubmit,
            var slot = idle.popLast() ?? makeSlot()
        else { return false }
        var fence: VkFence? = unsafe slot.fence
        var beginInfo = unsafe VkCommandBufferBeginInfo()
        unsafe beginInfo.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        unsafe beginInfo.flags = VkCommandBufferUsageFlags(
            VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT.rawValue)
        guard unsafe resetFences(device.handle, 1, &fence) == VK_SUCCESS,
            unsafe begin(slot.commands, &beginInfo) == VK_SUCCESS
        else {
            idle.append(slot)
            return false
        }

        if measure != nil {
            if slot.timestamps == nil { slot.timestamps = TransferTimestamps(device: device) }
            unsafe slot.timestamps?.start(slot.commands)
        }
        let color = VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue)
        let transferStage = VkPipelineStageFlags(VK_PIPELINE_STAGE_TRANSFER_BIT.rawValue)
        let fragmentStage = VkPipelineStageFlags(VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT.rawValue)
        let topOfPipe = VkPipelineStageFlags(VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT.rawValue)
        let layers = VkImageSubresourceLayers(
            aspectMask: color, mipLevel: 0, baseArrayLayer: 0, layerCount: 1)
        var written: Set<ObjectIdentifier> = []
        for transfer in transfers {
            let texture = transfer.texture
            // A texture a transfer wrote is in the layout Graphite samples;
            // the rows outside this transfer survive.
            let filled = texture.filled || !written.insert(ObjectIdentifier(texture)).inserted
            var toTransfer = unsafe VkImageMemoryBarrier()
            unsafe toTransfer.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER
            unsafe toTransfer.srcAccessMask =
                filled ? VkAccessFlags(VK_ACCESS_SHADER_READ_BIT.rawValue) : 0
            unsafe toTransfer.dstAccessMask = VkAccessFlags(VK_ACCESS_TRANSFER_WRITE_BIT.rawValue)
            unsafe toTransfer.oldLayout =
                filled ? VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL : VK_IMAGE_LAYOUT_UNDEFINED
            unsafe toTransfer.newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL
            unsafe toTransfer.srcQueueFamilyIndex = UInt32.max
            unsafe toTransfer.dstQueueFamilyIndex = UInt32.max
            unsafe toTransfer.image = texture.image.handle
            unsafe toTransfer.subresourceRange = VkImageSubresourceRange(
                aspectMask: color, baseMipLevel: 0, levelCount: 1, baseArrayLayer: 0,
                layerCount: 1)
            unsafe barrier(
                slot.commands, filled ? fragmentStage : topOfPipe, transferStage, 0, 0,
                nil, 0, nil, 1, &toTransfer)

            let width = UInt32(texture.width)
            withUnsafeTemporaryAllocation(of: VkBufferImageCopy.self, capacity: transfer.rows.count)
            { regions in
                for (index, rows) in transfer.rows.enumerated() {
                    var region = VkBufferImageCopy()
                    region.bufferOffset = VkDeviceSize(rows.lowerBound * transfer.stride)
                    region.bufferRowLength = UInt32(transfer.stride / 4)
                    region.imageSubresource = layers
                    region.imageOffset = VkOffset3D(x: 0, y: Int32(rows.lowerBound), z: 0)
                    region.imageExtent = VkExtent3D(
                        width: width, height: UInt32(rows.count), depth: 1)
                    unsafe regions.initializeElement(at: index, to: region)
                }
                unsafe copy(
                    slot.commands, transfer.staging.buffer, texture.image.handle,
                    VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, UInt32(transfer.rows.count),
                    regions.baseAddress)
            }

            var toSampled = unsafe toTransfer
            unsafe toSampled.srcAccessMask = VkAccessFlags(VK_ACCESS_TRANSFER_WRITE_BIT.rawValue)
            unsafe toSampled.dstAccessMask = VkAccessFlags(VK_ACCESS_SHADER_READ_BIT.rawValue)
            unsafe toSampled.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL
            unsafe toSampled.newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
            unsafe barrier(
                slot.commands, transferStage, fragmentStage, 0, 0, nil, 0, nil, 1, &toSampled)
        }
        if measure != nil { unsafe slot.timestamps?.stop(slot.commands) }
        guard unsafe end(slot.commands) == VK_SUCCESS else {
            idle.append(slot)
            return false
        }

        var commands: VkCommandBuffer? = unsafe slot.commands
        var info = unsafe VkSubmitInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO
        unsafe info.commandBufferCount = 1
        let result = withUnsafePointer(to: &commands) { buffers in
            unsafe info.pCommandBuffers = buffers
            return unsafe queueSubmit(device.graphicsQueue, 1, &info, slot.fence)
        }
        guard result == VK_SUCCESS else {
            idle.append(slot)
            return false
        }
        for transfer in transfers {
            let texture = transfer.texture
            if let shown = textures.updateValue(texture, forKey: transfer.clientSurfaceID),
                shown !== texture
            {
                retired.append((transfer.previousRetirementSerial, shown))
            }
            texture.filled = true
            texture.writers += 1
        }
        submitted.append(Submission(slot: slot, transfers: transfers, measure: measure))
        return true
    }

    /// See which submissions finished and release what their transfers read.
    func poll() {
        guard let status = unsafe device.dispatch.vkGetFenceStatus else { return }
        var finished = 0
        for submission in submitted {
            guard unsafe status(device.handle, submission.slot.fence) == VK_SUCCESS else { break }
            finish(submission)
            finished += 1
        }
        submitted.removeFirst(finished)
    }

    private func finish(_ submission: Submission) {
        submission.measure?(submission.slot.timestamps?.elapsedNs())
        for transfer in submission.transfers { transfer.texture.writers -= 1 }
        idle.append(submission.slot)
    }

    /// Retire `clientSurfaceID`'s texture at `serial`, the last submission
    /// that may sample it.
    func release(clientSurface clientSurfaceID: UInt64, at serial: UInt64) {
        guard let texture = textures.removeValue(forKey: clientSurfaceID) else { return }
        retired.append((serial, texture))
    }

    /// Destroy the retired textures that no submission newer than
    /// `completedSerial` samples and no unfinished transfer writes.
    func release(completedThrough completedSerial: UInt64) {
        poll()
        retired.removeAll {
            $0.texture.writers == 0
                && ClientResourceRetirement(submissionSerial: $0.serial)
                    .isComplete(completedSubmissionSerial: completedSerial)
        }
    }

    /// Wait for every submitted transfer, then drop every texture. The caller
    /// has already dropped Graphite's work that samples them.
    func releaseAll() {
        waitForSubmissions()
        batch.removeAll()
        textures.removeAll()
        retired.removeAll()
    }

    private func waitForSubmissions() {
        guard let wait = unsafe device.dispatch.vkWaitForFences else { return }
        for submission in submitted {
            var fence: VkFence? = unsafe submission.slot.fence
            _ = unsafe wait(device.handle, 1, &fence, VK_TRUE, UInt64.max)
            finish(submission)
        }
        submitted.removeAll()
    }

    private func makeSlot() -> Slot? {
        let dispatch = device.dispatch
        guard let allocate = unsafe dispatch.vkAllocateCommandBuffers,
            let createFence = unsafe dispatch.vkCreateFence,
            let free = unsafe dispatch.vkFreeCommandBuffers
        else { return nil }
        var allocateInfo = unsafe VkCommandBufferAllocateInfo()
        unsafe allocateInfo.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO
        unsafe allocateInfo.commandPool = pool
        unsafe allocateInfo.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY
        unsafe allocateInfo.commandBufferCount = 1
        var commands: VkCommandBuffer? = nil
        guard unsafe allocate(device.handle, &allocateInfo, &commands) == VK_SUCCESS,
            let commands = unsafe commands
        else { return nil }
        var fenceInfo = unsafe VkFenceCreateInfo()
        unsafe fenceInfo.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO
        var fence: VkFence? = nil
        guard unsafe createFence(device.handle, &fenceInfo, nil, &fence) == VK_SUCCESS,
            let fence = unsafe fence
        else {
            var returned: VkCommandBuffer? = unsafe commands
            unsafe free(device.handle, pool, 1, &returned)
            return nil
        }
        return unsafe Slot(commands: commands, fence: fence)
    }

    private func makeTexture(
        width: Int32, height: Int32, opaque: Bool, recorder: nucleus.skia.Recorder
    ) -> ClientTexture? {
        let dispatch = device.dispatch
        let handle = unsafe device.handle
        guard let createImage = unsafe dispatch.vkCreateImage,
            let destroyImage = unsafe dispatch.vkDestroyImage,
            let getRequirements = unsafe dispatch.vkGetImageMemoryRequirements,
            let allocateMemory = unsafe dispatch.vkAllocateMemory,
            let freeMemory = unsafe dispatch.vkFreeMemory,
            let bindMemory = unsafe dispatch.vkBindImageMemory
        else { return nil }
        let usage: VK.ImageUsageFlags = [.sampledBit, .transferDstBit]
        var info = unsafe VkImageCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
        unsafe info.imageType = VK_IMAGE_TYPE_2D
        unsafe info.format = VK_FORMAT_B8G8R8A8_UNORM
        unsafe info.extent = VkExtent3D(width: UInt32(width), height: UInt32(height), depth: 1)
        unsafe info.mipLevels = 1
        unsafe info.arrayLayers = 1
        unsafe info.samples = VK_SAMPLE_COUNT_1_BIT
        unsafe info.tiling = VK_IMAGE_TILING_OPTIMAL
        unsafe info.usage = usage.rawValue
        unsafe info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
        unsafe info.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED
        var image: VkImage? = nil
        guard unsafe createImage(handle, &info, nil, &image) == VK_SUCCESS,
            let image = unsafe image
        else { return nil }
        var memory: VkDeviceMemory? = nil
        var adopted = false
        defer {
            if !adopted {
                unsafe destroyImage(handle, image, nil)
                if let memory = unsafe memory { unsafe freeMemory(handle, memory, nil) }
            }
        }
        var requirements = VkMemoryRequirements()
        unsafe getRequirements(handle, image, &requirements)
        guard
            let typeIndex = clientMemoryType(
                device: device, allowed: requirements.memoryTypeBits, host: false)
        else { return nil }
        var allocateInfo = unsafe VkMemoryAllocateInfo()
        unsafe allocateInfo.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO
        unsafe allocateInfo.allocationSize = requirements.size
        unsafe allocateInfo.memoryTypeIndex = typeIndex
        guard unsafe allocateMemory(handle, &allocateInfo, nil, &memory) == VK_SUCCESS,
            let bound = unsafe memory,
            unsafe bindMemory(handle, image, bound, 0) == VK_SUCCESS
        else { return nil }

        // Graphite first samples the texture after the transfer that fills
        // it, so it is told the layout that transfer leaves.
        var descriptor = unsafe nucleus.skia.VulkanImageDescriptor()
        unsafe descriptor.image = UnsafeMutableRawPointer(image)
        unsafe descriptor.format = VK_FORMAT_B8G8R8A8_UNORM.rawValue
        unsafe descriptor.width = width
        unsafe descriptor.height = height
        unsafe descriptor.imageTiling = VK_IMAGE_TILING_OPTIMAL.rawValue
        unsafe descriptor.imageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL.rawValue
        unsafe descriptor.imageUsageFlags = usage.rawValue
        unsafe descriptor.queueFamilyIndex = device.graphicsQueueFamily
        unsafe descriptor.hasAlpha = !opaque
        unsafe descriptor.alphaUndefined = opaque
        let sampled = unsafe recorder.wrapBackendImage(descriptor)
        guard unsafe sampled.isValid() else { return nil }

        adopted = true
        let owned = unsafe VkOwned(
            adopting: image, device: device,
            destroy: { device, image in
                unsafe destroyImage(device, image, nil)
                unsafe freeMemory(device, bound, nil)
            })
        return unsafe ClientTexture(
            sampled: sampled, image: owned, width: width, height: height, opaque: opaque)
    }

    isolated deinit {
        waitForSubmissions()
        let dispatch = device.dispatch
        for slot in idle {
            unsafe dispatch.vkDestroyFence?(device.handle, slot.fence, nil)
        }
        unsafe dispatch.vkDestroyCommandPool?(device.handle, pool, nil)
    }
}
#endif
