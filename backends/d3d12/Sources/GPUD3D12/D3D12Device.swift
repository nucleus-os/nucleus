#if os(Windows)
public import GPUCore
internal import WinSDK
internal import WinSDK.DirectX.Direct3D12
internal import WinSDK.DirectX._DXGI
internal import WindowsCOM
internal import WindowsGraphics
internal import Synchronization

// Allocation identity must remain unique across simultaneous devices.
private let allocationID = Atomic<UInt64>(1)

/// Direct3D 12 rendering to private targets at feature level 12.0 and
/// shader model 6.0. Shaders are signed DXIL containers keyed by entry
/// point. Buffer slot `n` reads register `b<n>` when it is a uniform buffer
/// and `u<n>` when it is a storage buffer; sampled texture slot `n` reads
/// `t<n>`.
public struct D3D12Device: RenderDevice, ~Copyable {
    /// Driver-reported adapter name.
    public let adapterName: String
    let context: Context
    let queue: Queue
    var timer: FrameTimer?
    let shaders: [String: [UInt8]]
    let uniforms: [Int: Int]
    let storage: Set<Int>
    private let retirement = Retirement()
    var buffers: [BufferHandle: Buffer] = [:]
    var targets: [TextureHandle: Target] = [:]
    var pipelines: [RenderPipelineHandle: Pipeline] = [:]
    var surface: Surface?

    /// Open the highest-performance hardware adapter; a software rasterizer
    /// is never one. Each uniform binding supplies its byte count. Storage
    /// buffers extend from the bound offset to the buffer end. Uniform
    /// offsets are multiples of 256 bytes and storage offsets of 16.
    public init(
        shaders: [String: [UInt8]], uniformBuffers: [Int: Int], storageBuffers: Set<Int>
    ) throws(GPUError) {
        try requireSlots(uniformBuffers: uniformBuffers, storageBuffers: storageBuffers)
        var name = ""
        try self.init(
            on: try open(name: &name), named: name, shaders: shaders,
            uniformBuffers: uniformBuffers, storageBuffers: storageBuffers)
    }

    /// Open the adapter with this locally unique identifier, which
    /// ``adapterIdentifier(of:)`` reports.
    package init(
        adapter: UInt64, shaders: [String: [UInt8]], uniformBuffers: [Int: Int],
        storageBuffers: Set<Int>
    ) throws(GPUError) {
        try requireSlots(uniformBuffers: uniformBuffers, storageBuffers: storageBuffers)
        var name = ""
        try self.init(
            on: try open(adapter: adapter, name: &name), named: name, shaders: shaders,
            uniformBuffers: uniformBuffers, storageBuffers: storageBuffers)
    }

    /// The locally unique identifier of the adapter an `ID3D12Device` runs on.
    package static func adapterIdentifier(of device: UnsafeMutableRawPointer) -> UInt64 {
        let luid = unsafe D3D12.Device(retaining: device).getAdapterLuid()
        return UInt64(UInt32(bitPattern: luid.HighPart)) << 32 | UInt64(luid.LowPart)
    }

    /// How much of the memory nearest its GPU the system lets this process
    /// use on the adapter an `ID3D12Device` runs on. That is the adapter's own
    /// memory, or the system's where the GPU shares it. Nil when the adapter
    /// does not say.
    package static func memoryBudget(of device: UnsafeMutableRawPointer) -> UInt64? {
        do {
            let runsOn = try adapter(of: unsafe D3D12.Device(retaining: device))
            var info = DXGI_QUERY_VIDEO_MEMORY_INFO()
            try unsafe runsOn.queryVideoMemoryInfo(
                nodeIndex: 0, memorySegmentGroup: DXGI_MEMORY_SEGMENT_GROUP_LOCAL,
                videoMemoryInfo: &info)
            return UInt64(info.Budget)
        } catch {
            return nil
        }
    }

    /// Whether an `ID3D12Device` has no memory of its own and uses the
    /// system's.
    package static func sharesSystemMemory(_ device: UnsafeMutableRawPointer) -> Bool {
        var architecture = D3D12_FEATURE_DATA_ARCHITECTURE()
        do {
            try unsafe D3D12.Device(retaining: device).checkFeatureSupport(
                feature: D3D12_FEATURE_ARCHITECTURE, featureSupportData: &architecture,
                featureSupportDataSize: UInt32(
                    MemoryLayout<D3D12_FEATURE_DATA_ARCHITECTURE>.size))
        } catch {
            return false
        }
        return architecture.UMA.boolValue
    }

    /// Draw on `device`, an `ID3D12Device` another owner made, which this
    /// one retains, so the two can share textures. The queue is this
    /// device's own.
    package init(
        adopting device: UnsafeMutableRawPointer, shaders: [String: [UInt8]],
        uniformBuffers: [Int: Int], storageBuffers: Set<Int>
    ) throws(GPUError) {
        try requireSlots(uniformBuffers: uniformBuffers, storageBuffers: storageBuffers)
        let device = unsafe D3D12.Device(retaining: device)
        try requireFeatureLevel12(device)
        let name = try nameOfAdapter(device)
        try self.init(
            on: device, named: name, shaders: shaders, uniformBuffers: uniformBuffers,
            storageBuffers: storageBuffers)
    }

    private init(
        on device: consuming D3D12.Device, named name: String, shaders: [String: [UInt8]],
        uniformBuffers: [Int: Int], storageBuffers: Set<Int>
    ) throws(GPUError) {
        try requireShaderModel6(device)
        // Every step that can throw runs before a stored property is set.
        let context = try Context(device)
        let queue = try Queue(context)
        self.context = context
        self.queue = queue
        adapterName = name
        self.shaders = shaders
        uniforms = uniformBuffers
        storage = storageBuffers
    }

    func nextIdentity() -> UInt64 {
        let next = allocationID.wrappingAdd(1, ordering: .relaxed).oldValue
        precondition(next != 0, "Direct3D 12 allocation identity exhausted")
        return next
    }

    mutating func register<K: GPUResourceKind>() -> GPUHandle<K> {
        let next = nextIdentity()
        return GPUHandle(index: UInt32(truncatingIfNeeded: next), generation: next)
    }

    /// Allocate a persistently mapped buffer the CPU and GPU share.
    public mutating func makeBuffer(_ descriptor: BufferDescriptor) throws(GPUError) -> GPUBuffer {
        let h: BufferHandle = register()
        buffers[h] = try Buffer(context, size: descriptor.size)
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

    /// Read storage after its writing frame has completed.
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

    /// Allocate a BGRA8 sRGB or RGBA16F color target or a D32 depth target.
    /// Include `.sampled` on targets a later fragment shader reads.
    public mutating func makeTexture(_ d: TextureDescriptor) throws(GPUError) -> GPUTexture {
        // D3D12_REQ_TEXTURE2D_U_OR_V_DIMENSION
        guard d.depth == 1, d.width <= 16384, d.height <= 16384 else { throw .invalidResource }
        let h: TextureHandle = register()
        targets[h] = try Target(context, d)
        return adopt(h, d)
    }

    /// The owner of the texture registered as `h`.
    func adopt(_ h: TextureHandle, _ d: TextureDescriptor) -> GPUTexture {
        GPUTexture(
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

    /// Compile a pipeline whose fragment stage reads sampled textures.
    /// Bind every declared texture slot with a stored sampled attachment
    /// from an earlier pass. Use integer texel loads without a sampler.
    public mutating func makeRenderPipeline(
        _ d: RenderPipelineDescriptor, sampledTextures: Set<Int>
    ) throws(GPUError) -> RenderPipeline {
        guard sampledTextures.allSatisfy({ (0..<ArgumentTable.textureSlots).contains($0) }) else {
            throw .invalidResource
        }
        let h: RenderPipelineHandle = register()
        pipelines[h] = try Pipeline(
            context, descriptor: d, shaders: shaders, uniforms: uniforms, storage: storage,
            sampled: sampledTextures)
        return RenderPipeline(handle: h, info: .init(isMeshPipeline: false), retirement: retirement)
    }

    /// Open a frame and retire completed resources.
    public mutating func beginFrame() {
        queue.begin()
        timer?.record(0, queue)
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
            default: preconditionFailure("Unknown Direct3D 12 resource")
            }
        }
    }

    /// Submit the recorded work.
    public mutating func endFrame() { finishFrame() }

    /// Wait for outstanding submissions and reclaim retired resources.
    public mutating func waitIdle() {
        queue.waitForSubmittedWork()
        collect()
    }

    /// Why Direct3D 12 removed the device, once it did: a driver update, a
    /// GPU reset or a hang removes it. A removed device runs no more work,
    /// and frames on it complete at once and draw nothing. Direct3D 12 gives
    /// every device a process opens on one adapter the same underlying
    /// device, so a removal reaches them all. Once all of them are released,
    /// open a new device to draw again.
    public var removal: GPUError? {
        guard queue.noteRemoval(), let reason = queue.removal else { return nil }
        return .deviceUnavailable("Direct3D 12 removed the device: \(WindowsError(reason))")
    }

    /// The buffers, targets and pipelines the device still holds, released
    /// or not.
    package var resourceCount: Int { buffers.count + targets.count + pipelines.count }

    /// Copies a color target's pixels out once the work drawn to it has
    /// completed: rows top first, each `width` pixels of the target's
    /// format, tightly packed. Call it between frames.
    public mutating func readPixels(_ texture: borrowing GPUTexture) throws(GPUError) -> [UInt8] {
        guard let target = targets[texture.handle], !target.format.isDepth else {
            throw .invalidResource
        }
        if let removal { throw removal }
        queue.begin()
        let readback: Readback
        do {
            readback = try Readback(target, queue: queue)
        } catch {
            queue.submit()
            throw error
        }
        queue.submit()
        queue.waitForSubmittedWork()
        if let removal { throw removal }
        return try readback.pixels()
    }
}

/// A copy of a color target's pixels into memory the CPU reads, recorded
/// into the frame open on `queue`. The pixels are there once that frame
/// completes.
final class Readback {
    let buffer: D3D12.Resource
    let width: Int
    let height: Int
    let row: Int
    let pitch: Int

    init(_ target: Target, queue: Queue) throws(GPUError) {
        width = target.width
        height = target.height
        row = target.width * target.format.bytesPerPixel
        // D3D12_TEXTURE_DATA_PITCH_ALIGNMENT
        pitch = (row + 255) & ~255
        do {
            buffer = unsafe try queue.context.device.createCommittedResource(
                heapProperties: D3D12_HEAP_PROPERTIES(D3D12_HEAP_TYPE_READBACK),
                heapFlags: D3D12_HEAP_FLAG_NONE,
                desc: .buffer(pitch * target.height, flags: D3D12_RESOURCE_FLAG_NONE),
                initialResourceState: D3D12_RESOURCE_STATE_COPY_DEST, optimizedClearValue: nil)
        } catch {
            throw .allocationFailed(label: "readback", bytes: pitch * target.height)
        }
        queue.use(target)
        let restore = target.state
        queue.transition(target, to: D3D12_RESOURCE_STATE_COPY_SOURCE)
        var destination = unsafe D3D12_TEXTURE_COPY_LOCATION()
        unsafe destination.pResource = buffer.pointer
        unsafe destination.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT
        unsafe destination.PlacedFootprint = D3D12_PLACED_SUBRESOURCE_FOOTPRINT(
            Offset: 0,
            Footprint: D3D12_SUBRESOURCE_FOOTPRINT(
                Format: target.stored, Width: UInt32(target.width),
                Height: UInt32(target.height),
                Depth: 1, RowPitch: UInt32(pitch)))
        var source = unsafe D3D12_TEXTURE_COPY_LOCATION()
        unsafe source.pResource = target.resource.pointer
        unsafe source.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX
        unsafe source.SubresourceIndex = 0
        queue.record { list in
            unsafe list.copyTextureRegion(
                dst: destination, dstX: 0, dstY: 0, dstZ: 0, src: source, srcBox: nil)
        }
        queue.transition(target, to: restore)
    }

    /// The copied rows, top first and tightly packed. Call it once the
    /// frame that recorded the copy has completed.
    func pixels() throws(GPUError) -> [UInt8] {
        var mapped: UnsafeMutableRawPointer?
        var range = D3D12_RANGE(Begin: 0, End: UInt64(pitch * height))
        do {
            try unsafe buffer.map(subresource: 0, readRange: &range, data: &mapped)
        } catch {
            throw .deviceUnavailable("Map readback: \(error)")
        }
        var pixels = [UInt8](repeating: 0, count: row * height)
        pixels.withUnsafeMutableBytes { pixels in
            for y in 0..<height {
                unsafe (pixels.baseAddress! + y * row).copyMemory(
                    from: mapped! + y * pitch, byteCount: row)
            }
        }
        var written = D3D12_RANGE(Begin: 0, End: 0)
        unsafe buffer.unmap(subresource: 0, writtenRange: &written)
        return pixels
    }
}

/// Opens a device on `adapter`, or on the highest-performance hardware one,
/// and names it.
private func open(adapter identifier: UInt64? = nil, name: inout String) throws(GPUError)
    -> D3D12.Device
{
    do {
        var iid = DXGI.Factory6.iid
        var created: UnsafeMutableRawPointer? = nil
        try check(unsafe CreateDXGIFactory2(0, &iid, &created))
        let factory = unsafe DXGI.Factory6(owning: created!)
        let adapter: DXGI.Adapter4
        if let identifier {
            adapter = try factory.enumAdapterByLuid(
                adapterLuid: LUID(
                    LowPart: DWORD(truncatingIfNeeded: identifier),
                    HighPart: LONG(truncatingIfNeeded: identifier >> 32)))
        } else {
            adapter = try hardwareAdapter(factory)
        }
        name = try describe(adapter)
        iid = D3D12.Device.iid
        var device: UnsafeMutableRawPointer? = nil
        let unknown = unsafe adapter.raw.assumingMemoryBound(to: IUnknown.self)
        try check(unsafe D3D12CreateDevice(unknown, D3D_FEATURE_LEVEL_12_0, &iid, &device))
        return unsafe D3D12.Device(owning: device!)
    } catch {
        throw .deviceUnavailable("Direct3D 12 at feature level 12.0: \(error)")
    }
}

private func requireSlots(uniformBuffers: [Int: Int], storageBuffers: Set<Int>) throws(GPUError) {
    let slots = storageBuffers.union(uniformBuffers.keys)
    guard storageBuffers.isDisjoint(with: uniformBuffers.keys),
        slots.allSatisfy({ (0..<ArgumentTable.bufferSlots).contains($0) }),
        uniformBuffers.values.allSatisfy({ (1...65536).contains($0) })
    else { throw .invalidResource }
}

private func describe(_ adapter: borrowing DXGI.Adapter4) throws(WindowsError) -> String {
    var description = DXGI_ADAPTER_DESC3()
    try unsafe adapter.getDesc3(desc: &description)
    return withUnsafeBytes(of: description.Description) { bytes in
        let units = unsafe bytes.bindMemory(to: UInt16.self)
        return unsafe String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }
}

/// The adapter `device` runs on.
private func adapter(of device: borrowing D3D12.Device) throws(WindowsError) -> DXGI.Adapter4 {
    var iid = DXGI.Factory6.iid
    var created: UnsafeMutableRawPointer? = nil
    try check(unsafe CreateDXGIFactory2(0, &iid, &created))
    let factory = unsafe DXGI.Factory6(owning: created!)
    return try factory.enumAdapterByLuid(adapterLuid: device.getAdapterLuid())
}

/// The name of the adapter `device` runs on.
private func nameOfAdapter(_ device: borrowing D3D12.Device) throws(GPUError) -> String {
    do {
        return try describe(try adapter(of: device))
    } catch {
        throw .deviceUnavailable("The adopted device's adapter: \(error)")
    }
}

/// The first adapter by performance that is no software rasterizer.
private func hardwareAdapter(_ factory: borrowing DXGI.Factory6) throws(WindowsError)
    -> DXGI.Adapter4
{
    var index: UInt32 = 0
    while true {
        let adapter: DXGI.Adapter4 = try factory.enumAdapterByGpuPreference(
            adapter: index, gpuPreference: DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE)
        var description = DXGI_ADAPTER_DESC3()
        try unsafe adapter.getDesc3(desc: &description)
        if description.Flags.rawValue & DXGI_ADAPTER_FLAG3_SOFTWARE.rawValue == 0 { return adapter }
        index += 1
    }
}

/// A device opened here is created at feature level 12.0; an adopted one
/// may have been created below it.
private func requireFeatureLevel12(_ device: borrowing D3D12.Device) throws(GPUError) {
    var requested = D3D_FEATURE_LEVEL_12_0
    var supported = false
    do {
        try withUnsafePointer(to: &requested) { requested throws(WindowsError) in
            var levels = unsafe D3D12_FEATURE_DATA_FEATURE_LEVELS()
            unsafe levels.NumFeatureLevels = 1
            unsafe levels.pFeatureLevelsRequested = requested
            try unsafe device.checkFeatureSupport(
                feature: D3D12_FEATURE_FEATURE_LEVELS, featureSupportData: &levels,
                featureSupportDataSize: UInt32(
                    MemoryLayout<D3D12_FEATURE_DATA_FEATURE_LEVELS>.size))
            supported = unsafe levels.MaxSupportedFeatureLevel == D3D_FEATURE_LEVEL_12_0
        }
    } catch {
        throw .deviceUnavailable("Feature level 12.0: \(error)")
    }
    guard supported else { throw .deviceUnavailable("Feature level 12.0") }
}

private func requireShaderModel6(_ device: borrowing D3D12.Device) throws(GPUError) {
    var model = D3D12_FEATURE_DATA_SHADER_MODEL(HighestShaderModel: D3D_SHADER_MODEL_6_0)
    do {
        try unsafe device.checkFeatureSupport(
            feature: D3D12_FEATURE_SHADER_MODEL, featureSupportData: &model,
            featureSupportDataSize: UInt32(MemoryLayout<D3D12_FEATURE_DATA_SHADER_MODEL>.size))
    } catch {
        throw .deviceUnavailable("Shader model 6.0: \(error)")
    }
    guard model.HighestShaderModel.rawValue >= D3D_SHADER_MODEL_6_0.rawValue else {
        throw .deviceUnavailable("Shader model 6.0")
    }
}
#endif
