public import GPUCore
internal import WebGPUC

/// Direct rendering on the page's own GPU device, the one its window draws
/// with. Shaders are WGSL whose entry point has the module's name. Buffers and
/// textures share group zero across stages, each at the binding its slot names.
///
/// A page may not block. `beginFrame` and `waitIdle` therefore return at once:
/// the browser orders the work, and keeps what it uses until it completes.
public struct WebGPUDevice: RenderDevice, ~Copyable {
    /// The adapter as far as the browser names it.
    public let adapterName: String
    let context: Context
    private let shaders: [String: String]
    let uniforms: [Int: Int]
    let storage: Set<Int>
    private let retirement = Retirement()
    private var nextIdentity: UInt64 = 1
    var buffers: [BufferHandle: Buffer] = [:]
    var textures: [TextureHandle: Texture] = [:]
    var pipelines: [RenderPipelineHandle: Pipeline] = [:]
    var recording: Recording?

    /// Frames that may be on the GPU before the view waits for one.
    private static var frameLimit: UInt64 { 3 }

    /// Draw with `device`, a `WGPUDevice`. Each uniform slot supplies its byte
    /// count. Storage buffers are read-only, and extend from the bound offset
    /// to the buffer's end. Align offsets to 256 bytes.
    package init(
        device: OpaquePointer, shaders: [String: String], uniformBuffers: [Int: Int],
        storageBuffers: Set<Int>
    ) throws(GPUError) {
        let context = try Context(device)
        let limits = context.limits
        let slots = storageBuffers.union(uniformBuffers.keys)
        guard storageBuffers.isDisjoint(with: uniformBuffers.keys),
            slots.allSatisfy({ (0..<ArgumentTable.bufferSlots).contains($0) }),
            uniformBuffers.count <= limits.maxUniformBuffersPerShaderStage,
            storageBuffers.count <= limits.maxStorageBuffersPerShaderStage,
            uniformBuffers.values.allSatisfy({
                $0 > 0 && $0 <= limits.maxUniformBufferBindingSize
            })
        else { throw .invalidResource }
        var name = ""
        var info = WGPUAdapterInfo()
        if wgpuDeviceGetAdapterInfo(device, &info) == WGPUStatus_Success {
            let names = [String(info.description), String(info.vendor), String(info.architecture)]
            name = names.filter { !$0.isEmpty }.joined(separator: " ")
            wgpuAdapterInfoFreeMembers(info)
        }
        self.context = context
        adapterName = name
        self.shaders = shaders
        uniforms = uniformBuffers
        storage = storageBuffers
    }

    private mutating func register<K: GPUResourceKind>() -> GPUHandle<K> {
        defer { nextIdentity += 1 }
        return GPUHandle(
            index: UInt32(truncatingIfNeeded: nextIdentity), generation: nextIdentity)
    }

    /// Allocate a buffer the CPU writes. A page cannot wait to read one back,
    /// so `.readback` is unsupported.
    public mutating func makeBuffer(_ descriptor: BufferDescriptor) throws(GPUError) -> GPUBuffer {
        let buffer = try Buffer(context, descriptor)
        let h: BufferHandle = register()
        buffers[h] = buffer
        return GPUBuffer(
            handle: h, info: .init(size: descriptor.size, usage: descriptor.usage),
            retirement: retirement)
    }

    /// Write a range in order with submitted frames. `offset` is a multiple of
    /// four. So is the length, unless the range ends the buffer.
    public mutating func write<T: BitwiseCopyable>(
        _ values: Span<T>, to buffer: borrowing GPUBuffer, offset: Int
    ) {
        guard let entry = buffers[buffer.handle] else {
            preconditionFailure("Foreign or retired buffer")
        }
        let queue = context.queue
        values.bytes.withUnsafeBytes { source in
            precondition(offset >= 0 && offset % 4 == 0 && source.count <= entry.length - offset)
            let whole = source.count & ~3
            if whole > 0 {
                wgpuQueueWriteBuffer(
                    queue, entry.handle, UInt64(offset), source.baseAddress, whole)
            }
            guard whole < source.count else { return }
            precondition(offset + source.count >= buffer.info.size, "write whole words")
            var tail: UInt32 = 0
            withUnsafeMutableBytes(of: &tail) { $0.copyBytes(from: source[whole...]) }
            wgpuQueueWriteBuffer(queue, entry.handle, UInt64(offset + whole), &tail, 4)
        }
    }

    /// Unavailable in a browser, which offers no `.readback` buffer.
    public func read<T: BitwiseCopyable>(
        _ buffer: borrowing GPUBuffer, offset: Int, into destination: inout MutableSpan<T>
    ) {
        preconditionFailure("A page cannot wait for the GPU to read a buffer")
    }

    /// Allocate an RGBA8 sRGB, RGBA16F or D32 render target. Include `.sampled`
    /// on targets a later pass reads.
    public mutating func makeTexture(_ d: TextureDescriptor) throws(GPUError) -> GPUTexture {
        let texture = try Texture(context, d)
        let h: TextureHandle = register()
        textures[h] = texture
        return GPUTexture(
            handle: h,
            info: TextureInfo(
                dimension: .d2, format: d.format, width: d.width, height: d.height, depth: 1,
                mipLevels: 1),
            retirement: retirement)
    }

    /// Compile a vertex and fragment pipeline without texture inputs. The
    /// browser checks shaders later, and reports a failure on the next frame.
    public mutating func makeRenderPipeline(_ d: RenderPipelineDescriptor) throws(GPUError)
        -> RenderPipeline
    {
        try makeRenderPipeline(d, sampledTextures: [])
    }

    /// Compile a pipeline whose fragment stage loads texels from earlier
    /// passes' targets. Texture and buffer slots must be disjoint.
    public mutating func makeRenderPipeline(
        _ d: RenderPipelineDescriptor, sampledTextures: Set<Int>
    ) throws(GPUError) -> RenderPipeline {
        guard sampledTextures.isDisjoint(with: storage),
            sampledTextures.isDisjoint(with: uniforms.keys),
            sampledTextures.allSatisfy({ (0..<ArgumentTable.textureSlots).contains($0) }),
            sampledTextures.count <= context.limits.maxSampledTexturesPerShaderStage
        else { throw .invalidResource }
        let pipeline = try Pipeline(
            context, descriptor: d, shaders: shaders, uniforms: uniforms, storage: storage,
            sampled: sampledTextures)
        let h: RenderPipelineHandle = register()
        pipelines[h] = pipeline
        return RenderPipeline(handle: h, info: .init(isMeshPipeline: false), retirement: retirement)
    }

    // MARK: - Frames

    /// Open a frame and release what completed ones used.
    public mutating func beginFrame() {
        precondition(recording == nil)
        retirement.beginFrame(context.submitted + 1)
        collect()
        context.openScope()
        recording = Recording(encoder: wgpuDeviceCreateCommandEncoder(context.device, nil))
    }

    /// Submit the recorded work.
    public mutating func endFrame() {
        guard let frame = recording, frame.pass == nil else {
            preconditionFailure("No frame, or one with an open pass")
        }
        recording = nil
        let commands = wgpuCommandEncoderFinish(frame.encoder, nil)!
        wgpuCommandEncoderRelease(frame.encoder)
        context.submit(commands)
        wgpuCommandBufferRelease(commands)
        context.closeScope("frame")
    }

    /// Release what completed frames used. This does not wait.
    public mutating func waitIdle() { collect() }

    private mutating func collect() {
        retirement.drain(completed: context.completed) { item in
            switch item.kind {
            case .buffer:
                buffers.removeValue(forKey: .init(index: item.index, generation: item.generation))
            case .texture:
                textures.removeValue(forKey: .init(index: item.index, generation: item.generation))
            case .renderPipeline:
                pipelines.removeValue(forKey: .init(index: item.index, generation: item.generation))
            default: preconditionFailure("Unknown WebGPU resource")
            }
        }
    }

    // MARK: - Views

    /// Whether the GPU is few enough frames behind to give it another.
    package var canBeginFrameWithoutWaiting: Bool {
        context.submitted - context.completed < Self.frameLimit
    }

    /// Whether every frame that used `texture` has finished on the GPU.
    package func hasCompletedWork(on texture: borrowing GPUTexture) -> Bool {
        guard let texture = textures[texture.handle] else { return false }
        return texture.lastUse <= context.completed
    }

    /// The texture itself, for the window, which draws on the same device and
    /// queue. The window keeps it alive while it shows it.
    package func presentationTexture(_ texture: borrowing GPUTexture) -> Texture? {
        guard let texture = textures[texture.handle], texture.stored, texture.sampled,
            texture.format == .rgba8UnormSrgb
        else { return nil }
        return texture
    }

    /// Throws the first error the browser reported for this device's work.
    package borrowing func checkHealth() throws(GPUError) {
        if let failure = context.failure { throw .deviceUnavailable(failure) }
    }

    /// Wait until the browser has checked everything created so far, and throw
    /// what it refused. This suspends, so the page keeps running.
    package borrowing func finishCreation() async throws {
        let context = context
        await context.settle()
        try checkHealth()
    }
}
