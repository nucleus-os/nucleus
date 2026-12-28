#if os(Linux) || os(Android) || os(Windows)
public import GPUCore
internal import Vulkan
internal import VulkanC
internal import Synchronization

// Allocation identity must remain unique across simultaneous devices.
private let allocationID = Atomic<UInt64>(1)

/// Direct rendering with Vulkan 1.3 to images a window shows: DMA-BUFs on
/// Linux, hardware buffers on Android and shared images on Windows. On Linux
/// use the DRM device and ARGB8888 modifiers advertised by the destination.
/// Elsewhere a `GPUView` opens the device its window draws on. SPIR-V modules
/// use the entry point main, set zero and a shared buffer namespace across
/// stages.
public struct VulkanDevice: RenderDevice, ~Copyable {
    #if os(Linux)
    /// DRM_FORMAT_ARGB8888 with B, G, R, A bytes on little-endian hosts.
    public static let argb8888: UInt32 = 0x34325241
    #endif
    /// Driver-reported adapter name.
    public let adapterName: String
    let queue: Queue
    let modifiers: [UInt64]
    let modules: [String: [UInt32]]
    let uniforms: [Int: Int]
    let storage: Set<Int>
    let limits: VkPhysicalDeviceLimits
    private let retirement = Retirement()
    var buffers: [BufferHandle: Buffer] = [:]
    var targets: [TextureHandle: Target] = [:]
    var pipelines: [RenderPipelineHandle: Pipeline] = [:]

    #if os(Android) || os(Windows)
    /// Open the window's GPU. The bindings are as on Linux.
    package init(
        deviceUUID: [UInt8], shaders: [String: [UInt32]], uniformBuffers: [Int: Int],
        storageBuffers: Set<Int>
    ) throws(GPUError) {
        try Self.validate(uniformBuffers, storageBuffers)
        let (device, properties) = try openAdapter(deviceUUID: deviceUUID)
        try self.init(
            device, properties, modifiers: [], shaders: shaders, uniformBuffers: uniformBuffers,
            storageBuffers: storageBuffers)
    }
    #else
    /// Open only the specified device. Each uniform binding supplies its byte
    /// count. Storage buffers extend from the bound offset to the buffer end.
    /// Use offsets aligned to the adapter's uniform and storage requirements.
    /// A 256-byte stride satisfies both alignments on every adapter.
    public init(
        renderDevice: UInt64, modifiers: [UInt64]? = nil, shaders: [String: [UInt32]],
        uniformBuffers: [Int: Int], storageBuffers: Set<Int>
    ) throws(GPUError) {
        try Self.validate(uniformBuffers, storageBuffers)
        let (device, properties) = try openAdapter(renderDevice: renderDevice)
        let supported = VulkanDmaBuf.exportModifiers(
            device: device,
            format: VK_FORMAT_B8G8R8A8_SRGB, usage: [.colorAttachmentBit, .sampledBit])
        let negotiated = supported.filter { modifiers?.contains($0) ?? true }
        guard !negotiated.isEmpty else { throw .surface("No common exportable ARGB8888 modifier") }
        // Prefer tiled images for depth-tested rendering. Keep linear only
        // when it is the sole compatible layout.
        let tiled = negotiated.filter { $0 != 0 }
        try self.init(
            device, properties, modifiers: tiled.isEmpty ? negotiated : tiled, shaders: shaders,
            uniformBuffers: uniformBuffers, storageBuffers: storageBuffers)
    }
    #endif

    private static func validate(_ uniformBuffers: [Int: Int], _ storageBuffers: Set<Int>)
        throws(GPUError)
    {
        let slots = storageBuffers.union(uniformBuffers.keys)
        guard storageBuffers.isDisjoint(with: uniformBuffers.keys),
            slots.allSatisfy({ (0..<ArgumentTable.bufferSlots).contains($0) }),
            uniformBuffers.values.allSatisfy({ (1...65536).contains($0) })
        else { throw .invalidResource }
    }

    private init(
        _ device: VulkanDeviceLifetime, _ properties: VkPhysicalDeviceProperties,
        modifiers: [UInt64], shaders: [String: [UInt32]], uniformBuffers: [Int: Int],
        storageBuffers: Set<Int>
    ) throws(GPUError) {
        let submissions = try Queue(device)
        let limits = properties.limits
        guard uniformBuffers.count <= limits.maxPerStageDescriptorUniformBuffers,
            storageBuffers.count <= limits.maxPerStageDescriptorStorageBuffers,
            uniformBuffers.count <= limits.maxDescriptorSetUniformBuffers,
            storageBuffers.count <= limits.maxDescriptorSetStorageBuffers,
            uniformBuffers.values.allSatisfy({ $0 <= limits.maxUniformBufferRange })
        else { throw .invalidResource }
        self.limits = limits
        adapterName = withUnsafeBytes(of: properties.deviceName) { bytes in
            unsafe String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        queue = submissions
        self.modifiers = modifiers
        modules = shaders
        uniforms = uniformBuffers
        storage = storageBuffers
    }

    func nextIdentity() -> UInt64 {
        let next = allocationID.wrappingAdd(1, ordering: .relaxed).oldValue
        precondition(next != 0, "Vulkan allocation identity exhausted")
        return next
    }

    private mutating func register<K: GPUResourceKind>() -> GPUHandle<K> {
        let next = nextIdentity()
        return GPUHandle(index: UInt32(truncatingIfNeeded: next), generation: next)
    }

    /// Allocate a persistently mapped coherent buffer.
    public mutating func makeBuffer(_ descriptor: BufferDescriptor) throws(GPUError) -> GPUBuffer {
        let h: BufferHandle = register()
        buffers[h] = try Buffer(queue.gpu, size: descriptor.size)
        return GPUBuffer(
            handle: h, info: .init(size: descriptor.size, usage: descriptor.usage),
            retirement: retirement)
    }

    /// Write a range whose previous GPU uses have completed.
    public mutating func write<T: BitwiseCopyable>(
        _ values: Span<T>, to buffer: borrowing GPUBuffer, offset: Int
    ) {
        let entry = buffers[buffer.handle]!
        let bytes = unsafe values.bytes
        precondition(offset >= 0 && bytes.byteCount <= entry.length - offset)
        bytes.withUnsafeBytes { source in
            if let base = source.baseAddress {
                unsafe (entry.contents + offset).copyMemory(from: base, byteCount: source.count)
            }
        }
    }

    /// Read coherent storage after its writing frame has completed.
    public func read<T: BitwiseCopyable>(
        _ buffer: borrowing GPUBuffer, offset: Int, into destination: inout MutableSpan<T>
    ) {
        let entry = buffers[buffer.handle]!
        destination.withUnsafeMutableBytes { target in
            precondition(offset >= 0 && target.count <= entry.length - offset)
            if let base = target.baseAddress {
                unsafe base.copyMemory(from: entry.contents + offset, byteCount: target.count)
            }
        }
    }

    /// Allocate an exportable sRGB color target, BGRA8 or Android's RGBA8, or private RGBA16F and D32 targets.
    /// Include `.sampled` on private targets read by a later fragment shader.
    public mutating func makeTexture(_ d: TextureDescriptor) throws(GPUError) -> GPUTexture {
        guard d.depth == 1, d.width <= limits.maxImageDimension2D,
            d.height <= limits.maxImageDimension2D, d.width <= limits.maxFramebufferWidth,
            d.height <= limits.maxFramebufferHeight
        else { throw .invalidResource }
        let h: TextureHandle = register()
        targets[h] = try Target(queue, d, modifiers)
        return GPUTexture(
            handle: h,
            info: TextureInfo(
                dimension: .d2, format: d.format,
                width: d.width, height: d.height, depth: 1, mipLevels: 1), retirement: retirement)
    }

    /// Compile a vertex and fragment pipeline without texture inputs.
    public mutating func makeRenderPipeline(_ d: RenderPipelineDescriptor) throws(GPUError)
        -> RenderPipeline
    {
        try makeRenderPipeline(d, sampledTextures: [])
    }

    /// Compile a pipeline with fragment-stage sampled images in set zero.
    /// Bind every declared texture slot with a stored private attachment from
    /// an earlier pass. Use integer texel loads without a sampler. Image slots
    /// and the device's buffer slots must be disjoint.
    public mutating func makeRenderPipeline(
        _ d: RenderPipelineDescriptor, sampledTextures: Set<Int>
    ) throws(GPUError) -> RenderPipeline {
        guard sampledTextures.isDisjoint(with: storage),
            sampledTextures.isDisjoint(with: uniforms.keys),
            sampledTextures.allSatisfy({ (0..<ArgumentTable.textureSlots).contains($0) }),
            sampledTextures.count <= limits.maxPerStageDescriptorSampledImages,
            sampledTextures.count <= limits.maxDescriptorSetSampledImages
        else { throw .invalidResource }
        let h: RenderPipelineHandle = register()
        pipelines[h] = try Pipeline(
            queue.gpu, descriptor: d, modules: modules,
            uniforms: uniforms, storage: storage, sampled: sampledTextures)
        return RenderPipeline(handle: h, info: .init(isMeshPipeline: false), retirement: retirement)
    }

    /// Whether `beginFrame` would find a free slot now. When every slot is
    /// still on the GPU it waits for the oldest.
    package var canBeginFrameWithoutWaiting: Bool { queue.hasFreeSlot }

    /// Whether every submitted frame that used `texture` has finished on the
    /// GPU, so its memory and what was recorded with it can be written again.
    package func hasCompletedWork(on texture: borrowing GPUTexture) -> Bool {
        guard let target = targets[texture.handle] else { return false }
        return target.lastUse <= queue.completed
    }

    /// Open a frame and retire completed resources.
    public mutating func beginFrame() {
        queue.begin()
        retirement.beginFrame(queue.serial)
        collect()
    }

    private mutating func collect() {
        let completed = queue.completed
        queue.releaseUses(through: completed)
        retirement.drain(completed: completed) { item in
            switch item.kind {
            case .buffer:
                buffers.removeValue(forKey: .init(index: item.index, generation: item.generation))
            case .texture:
                targets.removeValue(forKey: .init(index: item.index, generation: item.generation))
            case .renderPipeline:
                pipelines.removeValue(forKey: .init(index: item.index, generation: item.generation))
            default: preconditionFailure("Unknown Vulkan resource")
            }
        }
    }

    /// Submit the recorded work and export its completion fence.
    public mutating func endFrame() { queue.submit() }

    /// Wait for outstanding submissions and reclaim retired resources.
    public mutating func waitIdle() {
        queue.waitForSubmittedWork()
        collect()
    }

    /// Why the driver lost this device, once it did: a GPU reset, a hang or a
    /// driver update loses it. Frames on a lost device complete at once and
    /// draw nothing. Open a new device to draw again.
    public var loss: GPUError? {
        queue.gpu.isLost ? .deviceUnavailable("Vulkan lost the device \(adapterName)") : nil
    }

    /// Throws once the driver has lost the device.
    package func checkHealth() throws(GPUError) {
        if let loss { throw loss }
    }

    #if os(Windows)
    /// What a window needs to show the most recent frame: the NT handles of
    /// the image's memory and of the timeline that reaches `drawn` once the
    /// frame is drawn. `owner` keeps both open. The consumer tells the
    /// producer before this texture is drawn again.
    package borrowing func withPresentationImage<R>(
        _ texture: borrowing GPUTexture,
        _ body: (
            _ memory: UnsafeMutableRawPointer, _ timeline: UnsafeMutableRawPointer,
            _ drawn: UInt64, _ owner: any AnyObject & Sendable
        ) throws -> R
    ) throws -> R {
        let (image, serial) = try latestImage(texture)
        let handles = image.handles
        return try unsafe body(handles.memory.raw, handles.timeline.raw, serial, handles)
    }
    #elseif os(Android)
    /// Borrow the most recent frame's `AHardwareBuffer` and the sync file its
    /// drawing signals, if it is still under way. The consumer takes its own
    /// references and tells the producer before this texture is drawn again.
    package borrowing func withPresentationImage<R>(
        _ texture: borrowing GPUTexture, _ body: (UnsafeMutableRawPointer, Int32?) throws -> R
    ) throws -> R {
        let (image, _) = try latestImage(texture)
        return try unsafe body(image.buffer.raw, queue.fd < 0 ? nil : queue.fd)
    }
    #else
    /// Borrow the most recent frame's DMA-BUF, plane layouts and sync_file.
    /// The consumer must duplicate descriptors before returning and notify
    /// the producer before this texture can be overwritten.
    public borrowing func withPresentationImage<R>(
        _ texture: borrowing GPUTexture,
        _ body: (Int32, UInt64, [(offset: UInt32, rowPitch: UInt32)], Int32?) throws -> R
    ) throws -> R {
        let (image, _) = try latestImage(texture)
        let planes = try image.planes.map { plane in
            guard let offset = UInt32(exactly: plane.offset),
                let pitch = UInt32(exactly: plane.rowPitch)
            else { throw GPUError.invalidResource }
            return (offset, pitch)
        }
        return try body(image.fileDescriptor, image.modifier, planes, queue.fd < 0 ? nil : queue.fd)
    }
    #endif

    /// The image `texture` shares, when the most recent frame drew it, and
    /// that frame's number. A lost device drew nothing.
    private borrowing func latestImage(_ texture: borrowing GPUTexture) throws(GPUError)
        -> (SharedImage, UInt64)
    {
        try checkHealth()
        guard let target = targets[texture.handle], target === queue.output,
            let image = target.external, queue.serial > 0, queue.current.serial == queue.serial
        else { throw .invalidResource }
        return (image, queue.serial)
    }
}
#endif
