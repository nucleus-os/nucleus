internal import NucleusRendering
// Client images that reach their textures in the renderer's own submission.
// Graphite copies an upload into a transfer buffer it chooses while it
// records, on the renderer's thread, and takes complete images only. Here a
// writer elsewhere fills exported system memory, and one submission a frame,
// ahead of Graphite's, transfers the rows that changed into each surface's
// texture. Graphite samples that texture and never writes it.

#if os(Linux)
import Glibc
import NucleusDiagnostics
import NucleusSynchronization
internal import Renderer
import SkiaGraphiteBridge
import Vulkan
import VulkanC

/// System memory a client image is staged in, exported as a DMA-BUF a writer
/// in another process maps. It belongs to no device: the DMA-BUF keeps the
/// memory, and each device that transfers from it reads it through a buffer
/// of its own over it. Memory a lost device allocated stays, and the device
/// that replaces it imports the same memory.
@safe final class ClientStagingBuffer: ClientStaging, Sendable {
    let byteCount: Int
    /// The DMA-BUF of the memory, closed with it.
    let descriptor: Int32
    /// Each device's buffer over the memory, by device. They go with the
    /// staging, in the call that lets go of it last, which the renderer runs
    /// between frames and times. A device that goes first takes its buffer
    /// back, so the staging keeps no device. A buffer keeps its device, so
    /// no other device takes its key while it is here.
    private let buffers = Lock<[ObjectIdentifier: StagingBuffer]>([:])

    fileprivate init(byteCount: Int, descriptor: Int32) {
        self.byteCount = byteCount
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }

    /// `device`'s buffer over the memory, if it made one.
    fileprivate func buffer(of device: VulkanDeviceLifetime) -> StagingBuffer? {
        buffers.withLock { $0[ObjectIdentifier(device)] }
    }

    fileprivate func keep(_ buffer: StagingBuffer, of device: VulkanDeviceLifetime) {
        buffers.withLock { $0[ObjectIdentifier(device)] = buffer }
    }

    /// Let go of `device`'s buffer, which a transfer still reading it keeps
    /// until its fence signals.
    fileprivate func release(of device: VulkanDeviceLifetime) {
        let released = buffers.withLock { $0.removeValue(forKey: ObjectIdentifier(device)) }
        withExtendedLifetime(released) {}
    }
}

/// One device's buffer over staging memory: the buffer the device allocated
/// the memory with, or one over the memory's DMA-BUF that a device which
/// replaced a lost one imported. Its staging and each transfer that reads it
/// keep it; it frees the device's hold on the memory.
///
/// Unchecked because it owns raw Vulkan handles. Nothing in it changes after
/// it is made, and Vulkan asks only that a buffer and its memory are freed
/// once nothing else uses them, on any thread: its last holder frees them.
@safe private final class StagingBuffer: @unchecked Sendable {
    private let storage: VkOwned<VK.Buffer>
    var buffer: VkBuffer { unsafe storage.handle.raw }

    private init(storage: consuming VkOwned<VK.Buffer>) {
        self.storage = storage
    }

    private static let dmaBuf = VK.ExternalMemoryHandleTypeFlags.dmaBufBitEXT.rawValue

    /// Staging of `byteCount` bytes in host memory the CPU writes through its
    /// cache, and `device`'s buffer over it, or nil when the device refuses
    /// any step.
    static func allocate(device: VulkanDeviceLifetime, byteCount: Int)
        -> (staging: ClientStagingBuffer, buffer: StagingBuffer)?
    {
        let handle = unsafe device.handle
        guard let allocateMemory = unsafe device.dispatch.vkAllocateMemory,
            let freeMemory = unsafe device.dispatch.vkFreeMemory,
            let getMemoryFd = unsafe device.dispatch.vkGetMemoryFdKHR
        else { return nil }
        var descriptor: Int32 = -1
        guard
            let storage = unsafe make(
                device: device, byteCount: byteCount,
                memory: { _, requirements in
                    guard
                        let typeIndex = clientMemoryType(
                            device: device, allowed: requirements.memoryTypeBits, host: true)
                    else { return nil }
                    var export = unsafe VkExportMemoryAllocateInfo()
                    unsafe export.handleTypes = dmaBuf
                    var info = unsafe VkMemoryAllocateInfo()
                    unsafe info.allocationSize = requirements.size
                    unsafe info.memoryTypeIndex = typeIndex
                    var memory: VkDeviceMemory? = nil
                    let allocated = unsafe VK.withInput(&info, &export) {
                        unsafe allocateMemory(handle, $0.pointer, nil, &memory)
                    }
                    guard allocated == VK_SUCCESS, let memory = unsafe memory else { return nil }
                    var getFd = unsafe VkMemoryGetFdInfoKHR()
                    unsafe getFd.sType = VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR
                    unsafe getFd.memory = memory
                    unsafe getFd.handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT
                    guard unsafe getMemoryFd(handle, &getFd, &descriptor) == VK_SUCCESS,
                        descriptor >= 0
                    else {
                        unsafe freeMemory(handle, memory, nil)
                        return nil
                    }
                    return unsafe memory
                })
        else {
            if descriptor >= 0 { close(descriptor) }
            return nil
        }
        return (
            ClientStagingBuffer(byteCount: byteCount, descriptor: descriptor),
            StagingBuffer(storage: storage)
        )
    }

    /// `device`'s buffer over `staging`, which another device allocated, or
    /// nil when `device` refuses its DMA-BUF.
    static func importing(_ staging: ClientStagingBuffer, device: VulkanDeviceLifetime)
        -> StagingBuffer?
    {
        let handle = unsafe device.handle
        guard let allocateMemory = unsafe device.dispatch.vkAllocateMemory,
            let getMemoryFdProperties = unsafe device.dispatch.vkGetMemoryFdPropertiesKHR
        else { return nil }
        guard
            let storage = unsafe make(
                device: device, byteCount: staging.byteCount,
                memory: { buffer, requirements in
                    // The memory owns the descriptor it imports.
                    let descriptor = fcntl(staging.descriptor, F_DUPFD_CLOEXEC, 0)
                    guard descriptor >= 0 else { return nil }
                    var properties = unsafe VkMemoryFdPropertiesKHR()
                    unsafe properties.sType = VK_STRUCTURE_TYPE_MEMORY_FD_PROPERTIES_KHR
                    let queried = unsafe getMemoryFdProperties(
                        handle, VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT, descriptor,
                        &properties)
                    guard queried == VK_SUCCESS,
                        let typeIndex = unsafe clientMemoryType(
                            device: device,
                            allowed: requirements.memoryTypeBits & properties.memoryTypeBits,
                            host: true)
                    else {
                        close(descriptor)
                        return nil
                    }
                    var importInfo = unsafe VkImportMemoryFdInfoKHR()
                    unsafe importInfo.handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT
                    unsafe importInfo.fd = descriptor
                    // The import serves this buffer alone.
                    var dedicated = unsafe VkMemoryDedicatedAllocateInfo()
                    unsafe dedicated.buffer = buffer
                    var info = unsafe VkMemoryAllocateInfo()
                    unsafe info.allocationSize = requirements.size
                    unsafe info.memoryTypeIndex = typeIndex
                    var memory: VkDeviceMemory? = nil
                    let allocated = unsafe VK.withInput(&info, &importInfo, &dedicated) {
                        unsafe allocateMemory(handle, $0.pointer, nil, &memory)
                    }
                    guard allocated == VK_SUCCESS, let memory = unsafe memory else {
                        close(descriptor)
                        return nil
                    }
                    return unsafe memory
                })
        else { return nil }
        return StagingBuffer(storage: storage)
    }

    /// A transfer source of `byteCount` bytes that can be bound to DMA-BUF
    /// memory, bound to the memory `allocate` makes for it and its
    /// requirements. Nil when the device refuses the buffer, the memory or
    /// the binding.
    private static func make(
        device: VulkanDeviceLifetime, byteCount: Int,
        memory allocate: (VkBuffer, VkMemoryRequirements) -> VkDeviceMemory?
    ) -> VkOwned<VK.Buffer>? {
        let dispatch = device.dispatch
        let handle = unsafe device.handle
        guard byteCount > 0,
            let createBuffer = unsafe dispatch.vkCreateBuffer,
            let destroyBuffer = unsafe dispatch.vkDestroyBuffer,
            let getRequirements = unsafe dispatch.vkGetBufferMemoryRequirements,
            let freeMemory = unsafe dispatch.vkFreeMemory,
            let bindMemory = unsafe dispatch.vkBindBufferMemory
        else { return nil }
        var buffer: VkBuffer? = nil
        var external = unsafe VkExternalMemoryBufferCreateInfo()
        unsafe external.handleTypes = dmaBuf
        var bufferInfo = unsafe VkBufferCreateInfo()
        unsafe bufferInfo.size = VkDeviceSize(byteCount)
        unsafe bufferInfo.usage = VkBufferUsageFlags(VK_BUFFER_USAGE_TRANSFER_SRC_BIT.rawValue)
        unsafe bufferInfo.sharingMode = VK_SHARING_MODE_EXCLUSIVE
        let created = unsafe VK.withInput(&bufferInfo, &external) {
            unsafe createBuffer(handle, $0.pointer, nil, &buffer)
        }
        guard created == VK_SUCCESS, let buffer = unsafe buffer else { return nil }
        var requirements = VkMemoryRequirements()
        unsafe getRequirements(handle, buffer, &requirements)
        guard let memory = unsafe allocate(buffer, requirements) else {
            unsafe destroyBuffer(handle, buffer, nil)
            return nil
        }
        guard unsafe bindMemory(handle, buffer, memory, 0) == VK_SUCCESS else {
            unsafe destroyBuffer(handle, buffer, nil)
            unsafe freeMemory(handle, memory, nil)
            return nil
        }
        return unsafe VkOwned(
            adopting: VK.Buffer(buffer), device: device,
            destroy: { device, buffer in
                unsafe destroyBuffer(device, buffer.raw, nil)
                unsafe freeMemory(device, memory, nil)
            })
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
@safe private final class ClientTexture {
    /// Graphite's image of the texture in the current context, in the layout
    /// the transfers leave: wrapped by the first upload into it, and again
    /// after the context is replaced. Released before the texture it borrows.
    var sampled: nucleus.skia.Image?
    /// The image, which frees its memory with it.
    let image: VkOwned<VK.Image>
    let width: Int32
    let height: Int32
    let opaque: Bool
    /// Whether a submitted transfer filled it. Until then its content and
    /// layout are undefined.
    var filled = false
    /// Submitted transfers into it that have not been seen to finish.
    var writers = 0

    init(image: consuming VkOwned<VK.Image>, width: Int32, height: Int32, opaque: Bool) {
        self.image = image
        self.width = width
        self.height = height
        self.opaque = opaque
    }
}

/// Two queries per traced command slot, reset on the queue before use.
/// The transfer fence protects both the commands and the query results.
@safe private final class TransferTimestamps {
    private let device: VulkanDeviceLifetime
    private let api: TimestampCommands
    private let pool: VkQueryPool
    private let period: Double
    private let mask: UInt64

    init?(device: VulkanDeviceLifetime) {
        let api = device.instance.dispatch
        let dispatch = device.dispatch
        guard let properties = unsafe api.vkGetPhysicalDeviceProperties,
            let families = unsafe api.vkGetPhysicalDeviceQueueFamilyProperties,
            let create = unsafe dispatch.vkCreateQueryPool,
            let api = TimestampCommands(dispatch)
        else { return nil }
        self.api = api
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
        self.device = device
        unsafe self.pool = pool
    }

    @unsafe func start(_ commands: VkCommandBuffer) {
        unsafe api.vkCmdResetQueryPool(commands, pool, 0, 2)
        unsafe api.vkCmdWriteTimestamp(
            commands, VK_PIPELINE_STAGE_TRANSFER_BIT, pool, 0)
    }

    @unsafe func stop(_ commands: VkCommandBuffer) {
        unsafe api.vkCmdWriteTimestamp(
            commands, VK_PIPELINE_STAGE_TRANSFER_BIT, pool, 1)
    }

    func elapsedNs() -> UInt64? {
        // No WAIT flag. A missing result must never delay reuse of this slot.
        var times: [UInt64] = [0, 0]
        guard
            unsafe api.vkGetQueryPoolResults(
                device.handle, pool, 0, 2,
                16, &times, 8, VkQueryResultFlags(VK_QUERY_RESULT_64_BIT.rawValue)) == VK_SUCCESS
        else { return nil }
        let ns = Double((times[1] &- times[0]) & mask) * period
        return UInt64(exactly: ns.rounded())
    }

    deinit { unsafe api.vkDestroyQueryPool(device.handle, pool, nil) }
}

/// The transfers of client images into their textures: one submission a
/// frame on the graphics queue, ahead of the frame that samples them. A
/// staging lease returns when its transfer's fence signals. A texture is
/// destroyed after the last frame that sampled it and the last transfer that
/// wrote it.
@safe final class ClientTransfers {
    private let device: VulkanDeviceLifetime
    private let api: TransferCommands
    private let copyImage: PFN_vkCmdCopyBufferToImage
    /// The texture each client surface displays.
    private var textures: [UInt64: ClientTexture] = [:]
    /// Replaced or released textures a submitted frame may still sample.
    private var retired: [(serial: UInt64, texture: ClientTexture)] = []
    /// The staging that keeps a buffer of the device's, which takes each
    /// back when it goes.
    private var lent: [Lent] = []
    private struct Lent { weak var staging: ClientStagingBuffer? }

    private struct Transfer {
        var clientSurfaceID: UInt64
        var texture: ClientTexture
        /// The last submission that may sample the texture this one replaces.
        var previousRetirementSerial: UInt64
        var staging: StagingBuffer
        var lease: AnyObject?
        var stride: Int
        var rows: [Range<Int>]
    }
    /// The staged transfers, in arrival order. A texture one of them creates
    /// displays nothing until they are submitted.
    private var batch: [Transfer] = []

    @safe private final class Slot {
        let storage: VulkanCommandSlot
        let completion: VkOwned<VK.Fence>
        var commands: VkCommandBuffer { unsafe storage.command.raw }
        var fence: VkFence { unsafe completion.handle.raw }
        var timestamps: TransferTimestamps?

        init?(device: VulkanDeviceLifetime) {
            guard let storage = VulkanCommandSlot(device: device),
                let completion = device.createFence()
            else { return nil }
            self.storage = storage
            self.completion = completion
        }
    }
    private var idle: [Slot] = []

    private struct Submission {
        var slot: Slot
        /// What the transfers read and write, alive until the fence signals.
        var transfers: [Transfer]
        var measure: ((UInt64?) -> Void)?
    }
    /// Submissions whose fences have not been seen signaled, oldest first.
    private var submitted: [Submission] = []
    /// Whether a transfer found the device lost. It records the loss on the
    /// device too, for whoever else uses it.
    private var lost = false {
        didSet { if lost { device.markLost() } }
    }

    private func succeeded(_ result: VkResult) -> Bool {
        if result == VK_ERROR_DEVICE_LOST { lost = true }
        return result == VK_SUCCESS
    }

    init?(device: VulkanDeviceLifetime) {
        guard let api = TransferCommands(device.dispatch),
            let copyImage = unsafe device.dispatch.vkCmdCopyBufferToImage
        else { return nil }
        self.device = device
        self.api = api
        unsafe self.copyImage = copyImage
    }

    /// Staging of `byteCount` bytes a writer outside the renderer fills, or
    /// nil when the device refuses it.
    func makeStaging(byteCount: Int) -> ClientStagingBuffer? {
        guard let made = StagingBuffer.allocate(device: device, byteCount: byteCount) else {
            return nil
        }
        lend(made.buffer, to: made.staging)
        return made.staging
    }

    /// The device's buffer over `staging`, imported when another device
    /// allocated it; nil when the device refuses it.
    private func buffer(over staging: ClientStagingBuffer) -> StagingBuffer? {
        if let known = staging.buffer(of: device) { return known }
        guard let imported = StagingBuffer.importing(staging, device: device) else { return nil }
        lend(imported, to: staging)
        return imported
    }

    private func lend(_ buffer: StagingBuffer, to staging: ClientStagingBuffer) {
        staging.keep(buffer, of: device)
        lent.removeAll { $0.staging == nil }
        lent.append(Lent(staging: staging))
    }

    /// Take back every buffer of the device's that staging keeps.
    private func takeBackStaging() {
        for staging in lent.compactMap(\.staging) { staging.release(of: device) }
        lent.removeAll()
    }

    /// Stage a transfer of `upload` into `clientSurfaceID`'s texture and
    /// return Graphite's image of that texture, which holds the upload once
    /// the staged transfers are submitted. An upload of another size takes a
    /// new texture; the one it replaces retires at `previousRetirementSerial`.
    /// Returns nil when the upload carries rows alone and no texture holds
    /// their image, or when Vulkan refuses a texture; nothing is then staged.
    /// Staging another device allocated, which this device inherits from a
    /// lost one, is imported first. Staging that no ``ClientTransfers`` made
    /// is refused.
    func stage(
        _ upload: ClientUpload, forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder, retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image? {
        guard !lost, let owned = upload.staging as? ClientStagingBuffer,
            let staging = buffer(over: owned)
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
            let target = texture
                ?? makeTexture(width: upload.width, height: upload.height, opaque: upload.opaque),
            let sampled = unsafe sampledImage(of: target, recorder: recorder)
        else { return nil }
        batch.append(
            Transfer(
                clientSurfaceID: clientSurfaceID, texture: target,
                previousRetirementSerial: previousRetirementSerial, staging: staging,
                lease: upload.lease, stride: upload.stride,
                rows: upload.rows ?? [0..<Int(upload.height)]))
        return unsafe sampled
    }

    /// Let go of Graphite's images of every texture: the context they belong
    /// to is being replaced. The textures and their pixels stay.
    func forgetWraps() {
        for texture in textures.values { unsafe texture.sampled = nil }
        for entry in retired { unsafe entry.texture.sampled = nil }
        for transfer in batch { unsafe transfer.texture.sampled = nil }
    }

    /// Each surface's texture wrapped for `recorder`, a replacement
    /// context's. A texture whose wrap fails is left out, and the next upload
    /// into it wraps it again.
    func wrapTextures(for recorder: nucleus.skia.Recorder) -> [ClientSurfaceWrap] {
        textures.compactMap { id, texture in
            guard let sampled = unsafe sampledImage(of: texture, recorder: recorder) else {
                return nil
            }
            return unsafe ClientSurfaceWrap(
                clientSurfaceID: id, image: sampled, width: texture.width, height: texture.height)
        }
    }

    /// Graphite's image of `texture` for `recorder`, wrapped once per
    /// context. A transfer leaves the texture in the layout Graphite samples,
    /// and Graphite first samples it after the transfer that fills it, so the
    /// wrap describes that layout. Nil when the wrap failed.
    private func sampledImage(
        of texture: ClientTexture, recorder: nucleus.skia.Recorder
    ) -> nucleus.skia.Image? {
        if let sampled = unsafe texture.sampled { return unsafe sampled }
        var descriptor = unsafe nucleus.skia.VulkanImageDescriptor()
        unsafe descriptor.image = UnsafeMutableRawPointer(texture.image.handle.raw)
        unsafe descriptor.format = VK_FORMAT_B8G8R8A8_UNORM.rawValue
        unsafe descriptor.width = texture.width
        unsafe descriptor.height = texture.height
        unsafe descriptor.imageTiling = VK_IMAGE_TILING_OPTIMAL.rawValue
        unsafe descriptor.imageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL.rawValue
        unsafe descriptor.imageUsageFlags = Self.textureUsage.rawValue
        unsafe descriptor.queueFamilyIndex = device.graphicsQueueFamily
        unsafe descriptor.hasAlpha = !texture.opaque
        unsafe descriptor.alphaUndefined = texture.opaque
        let sampled = unsafe recorder.wrapBackendImage(descriptor)
        guard unsafe sampled.isValid() else { return nil }
        unsafe texture.sampled = unsafe sampled
        return unsafe sampled
    }

    /// Submit the staged transfers as one submission. Returns false when
    /// Vulkan refuses any step; nothing is then submitted, the transfers are
    /// dropped and every surface displays what it did. With no transfers it
    /// submits nothing.
    func submit(measure: ((UInt64?) -> Void)?) -> Bool {
        guard !batch.isEmpty else { return true }
        let transfers = batch
        batch.removeAll(keepingCapacity: true)
        poll()
        guard !lost, let slot = idle.popLast() ?? Slot(device: device)
        else { return false }
        var fence: VkFence? = unsafe slot.fence
        var beginInfo = unsafe VkCommandBufferBeginInfo()
        unsafe beginInfo.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        unsafe beginInfo.flags = VkCommandBufferUsageFlags(
            VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT.rawValue)
        guard succeeded(unsafe api.vkResetFences(device.handle, 1, &fence)),
            succeeded(unsafe api.vkBeginCommandBuffer(slot.commands, &beginInfo))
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
            unsafe toTransfer.image = texture.image.handle.raw
            unsafe toTransfer.subresourceRange = VkImageSubresourceRange(
                aspectMask: color, baseMipLevel: 0, levelCount: 1, baseArrayLayer: 0,
                layerCount: 1)
            unsafe api.vkCmdPipelineBarrier(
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
                unsafe copyImage(
                    slot.commands, transfer.staging.buffer, texture.image.handle.raw,
                    VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, UInt32(transfer.rows.count),
                    regions.baseAddress)
            }

            var toSampled = unsafe toTransfer
            unsafe toSampled.srcAccessMask = VkAccessFlags(VK_ACCESS_TRANSFER_WRITE_BIT.rawValue)
            unsafe toSampled.dstAccessMask = VkAccessFlags(VK_ACCESS_SHADER_READ_BIT.rawValue)
            unsafe toSampled.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL
            unsafe toSampled.newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
            unsafe api.vkCmdPipelineBarrier(
                slot.commands, transferStage, fragmentStage, 0, 0, nil, 0, nil, 1, &toSampled)
        }
        if measure != nil { unsafe slot.timestamps?.stop(slot.commands) }
        guard succeeded(unsafe api.vkEndCommandBuffer(slot.commands)) else {
            idle.append(slot)
            return false
        }

        var commands: VkCommandBuffer? = unsafe slot.commands
        var info = unsafe VkSubmitInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO
        unsafe info.commandBufferCount = 1
        let result = withUnsafePointer(to: &commands) { buffers in
            unsafe info.pCommandBuffers = buffers
            return unsafe api.vkQueueSubmit(device.graphicsQueue.raw, 1, &info, slot.fence)
        }
        guard succeeded(result) else {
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
        guard !lost else { return }
        var finished = 0
        for submission in submitted {
            guard succeeded(unsafe api.vkGetFenceStatus(device.handle, submission.slot.fence))
            else { break }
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

    /// Wait for every submitted transfer, then drop every texture and take
    /// back every buffer over staging. The caller has already dropped
    /// Graphite's work that samples them.
    func releaseAll() {
        waitForSubmissions()
        batch.removeAll()
        textures.removeAll()
        retired.removeAll()
        takeBackStaging()
    }

    private func waitForSubmissions() {
        for submission in submitted {
            var fence: VkFence? = unsafe submission.slot.fence
            if !lost {
                let result = unsafe api.vkWaitForFences(
                    device.handle, 1, &fence, VK_TRUE, UInt64.max)
                precondition(result == VK_SUCCESS || result == VK_ERROR_DEVICE_LOST)
                lost = result == VK_ERROR_DEVICE_LOST
            }
            if lost {
                // Release the lease without reporting a timestamp or recycling the slot.
                for transfer in submission.transfers { transfer.texture.writers -= 1 }
                submission.measure?(nil)
            } else {
                finish(submission)
            }
        }
        submitted.removeAll()
    }

    /// What a texture is used for: transfers write it and frames sample it.
    private static let textureUsage: VK.ImageUsageFlags = [.sampledBit, .transferDstBit]

    private func makeTexture(width: Int32, height: Int32, opaque: Bool) -> ClientTexture? {
        let dispatch = device.dispatch
        let handle = unsafe device.handle
        guard let createImage = unsafe dispatch.vkCreateImage,
            let destroyImage = unsafe dispatch.vkDestroyImage,
            let getRequirements = unsafe dispatch.vkGetImageMemoryRequirements,
            let allocateMemory = unsafe dispatch.vkAllocateMemory,
            let freeMemory = unsafe dispatch.vkFreeMemory,
            let bindMemory = unsafe dispatch.vkBindImageMemory
        else { return nil }
        var info = unsafe VkImageCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
        unsafe info.imageType = VK_IMAGE_TYPE_2D
        unsafe info.format = VK_FORMAT_B8G8R8A8_UNORM
        unsafe info.extent = VkExtent3D(width: UInt32(width), height: UInt32(height), depth: 1)
        unsafe info.mipLevels = 1
        unsafe info.arrayLayers = 1
        unsafe info.samples = VK_SAMPLE_COUNT_1_BIT
        unsafe info.tiling = VK_IMAGE_TILING_OPTIMAL
        unsafe info.usage = Self.textureUsage.rawValue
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

        adopted = true
        let owned = unsafe VkOwned(
            adopting: VK.Image(image), device: device,
            destroy: { device, image in
                unsafe destroyImage(device, image.raw, nil)
                unsafe freeMemory(device, bound, nil)
            })
        return ClientTexture(image: owned, width: width, height: height, opaque: opaque)
    }

    deinit {
        waitForSubmissions()
        takeBackStaging()
    }
}
#endif
