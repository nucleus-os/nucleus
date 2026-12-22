// The Metal 4 backend: Apple-silicon Macs, Metal 4 queue, argument tables, residency sets and a
// shared-event frame timeline. Port of crates/hi_rhi_metal (the Rust reference); behaviour
// matches it pass for pass, except that work is encoded as the renderer records it instead of
// from a command list at submit.
//
// Memory: unified, so every buffer is shared storage (zero-copy, CPU-visible); textures are
// private unless created with `cpuAccess`. Every allocation joins one residency set, committed
// before a frame that changed it. Synchronisation: each pass opens with a queue barrier on all
// earlier GPU work (the renderer's passes are mostly dependent), plus explicit intra-pass
// barriers. MetalFX is ordered by a fence that every encoder updates once a MetalFX effect exists.

#if canImport(Metal)
public import GPUCore
public import Metal
internal import MetalFX
public import QuartzCore
public import Foundation
internal import Synchronization

/// Frames recorded ahead of the GPU.
let framesInFlight = 3
/// Per-frame upload ring for inline constants; 256-byte aligned allocations.
let uploadRingSize = 8 << 20
let maxTimestamps = 64

/// State the commit feedback handler writes from Metal's completion thread.
final class FeedbackState: Sendable {
    let gpuMillisecondsBits = Atomic<UInt32>(0)
    private let failed = Atomic(false)

    /// Whether the GPU stopped a frame, for running too long or for a fault.
    /// The queue signals nothing after that, so no wait on it may be endless.
    var hasFailed: Bool { failed.load(ordering: .acquiring) }

    func recordFailure(_ message: String) {
        print("[GPUMetal] GPU error: \(message)")
        failed.store(true, ordering: .releasing)
    }
}

/// One of the frames in flight: everything it owns until its timeline value signals.
/// `@safe`: `ringBase` points into `ring`, which the slot keeps alive.
@safe struct FrameSlot {
    let allocator: any MTL4CommandAllocator
    let commandBuffer: any MTL4CommandBuffer
    let ring: any MTLBuffer
    let ringBase: UnsafeMutableRawPointer
    let ringAddress: UInt64
    let timestamps: any MTL4CounterHeap
    var timestampLabels: [64 of StaticString] = .init(repeating: "")
    var timestampCount = 0
}

/// `@safe`: `contents` points into `buffer`, which the entry keeps alive.
@safe struct BufferEntry {
    let buffer: any MTLBuffer
    let address: UInt64
    let length: Int
    let contents: UnsafeMutableRawPointer
}

struct TextureEntry {
    let texture: any MTLTexture
    let id: MTLResourceID
    let info: TextureInfo
    /// In the residency set (views and drawables are made resident by their parent / the layer).
    let tracked: Bool
}

/// `@safe`: `contents` points into `buffer`, which the entry keeps alive.
@safe struct TextureTableEntry {
    let buffer: any MTLBuffer
    let address: UInt64
    let contents: UnsafeMutableRawPointer
    let capacity: Int
}

struct SamplerEntry {
    let state: any MTLSamplerState
    let id: MTLResourceID
}

struct RenderPipelineEntry {
    let state: any MTLRenderPipelineState
    let depthStencil: (any MTLDepthStencilState)?
    /// Set with the pipeline when it tests stencil.
    let stencilReference: UInt32?
    let cullMode: MTLCullMode
}

enum UpscalerEntry {
    case denoised(any MTL4FXTemporalDenoisedScaler)
    case temporal(any MTL4FXTemporalScaler)
}

struct Surface {
    let layer: CAMetalLayer
    let handle: TextureHandle
    var drawable: (any CAMetalDrawable)?
    var width: Int
    var height: Int
}

public struct MetalDevice: GPUDevice, ~Copyable {
    public typealias ComputePass = any MTL4ComputeCommandEncoder
    public typealias RenderPass = any MTL4RenderCommandEncoder

    public let device: any MTLDevice
    let queue: any MTL4CommandQueue
    let compiler: any MTL4Compiler
    let library: any MTLLibrary
    let computeTable: any MTL4ArgumentTable
    let vertexTable: any MTL4ArgumentTable
    let fragmentTable: any MTL4ArgumentTable
    let residency: any MTLResidencySet
    var residencyDirty = true
    /// The frame timeline: signalled with the frame number when a frame completes.
    let timeline: any MTLSharedEvent
    /// Drains the queue mid-frame (`waitIdle`).
    let idleEvent: any MTLSharedEvent
    var idleValue: UInt64 = 0
    let fxFence: any MTLFence
    let retirement = Retirement()
    let feedback = FeedbackState()
    public let timestampFrequency: Double
    let timestampGranularity: MTL4TimestampGranularity
    let logPipelineStats: Bool

    var slots: [FrameSlot]
    /// The frame being recorded (or the last one, between frames).
    var frameNumber: UInt64 = 0
    /// The last frame whose completion signal was committed.
    var signaled: UInt64 = 0
    var ringOffset = 0
    /// Whether the frame dispatched compute or opened a render pass.
    var frameDidWork = false
    var inFrame = false

    var buffers = Registry<BufferResource, BufferEntry>()
    var textures = Registry<TextureResource, TextureEntry>()
    var textureTables = Registry<TextureTableResource, TextureTableEntry>()
    var samplers = Registry<SamplerResource, SamplerEntry>()
    var computePipelines = Registry<ComputePipelineResource, any MTLComputePipelineState>()
    var renderPipelines = Registry<RenderPipelineResource, RenderPipelineEntry>()
    var upscalers = Registry<UpscalerResource, UpscalerEntry>()
    var interpolators = Registry<InterpolatorResource, any MTL4FXFrameInterpolator>()
    /// Once a MetalFX effect exists, every encoder updates `fxFence` as it ends, and the first
    /// encoder after a MetalFX call waits on it.
    var waitForFX = false

    var surface: Surface?
    var labels: [UInt: String] = [:]

    var timingsStorage = UniqueArray<PassTiming>(capacity: maxTimestamps)
    var ticksStorage = UniqueArray<GPUTick>(capacity: maxTimestamps)
    public private(set) var resolvedTimestampFrame: UInt64 = 0

    /// Where pipelines' functions come from.
    public enum ShaderSource: Sendable {
        /// A metallib on disk.
        case library(URL)
        /// MSL compiled now (Metal 4 language): tests, and shader hot reload.
        case source(String)
    }

    /// Creates a Metal 4 device with the caller's shader library or source.
    public init(shaders: ShaderSource) throws(GPUError) {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw .deviceUnavailable("no Metal device")
        }
        try self.init(device: device, shaders: shaders)
    }

    /// Creates a Metal 4 queue with caller-supplied shaders on an existing device.
    /// Use the UI renderer’s device when sharing presentation textures.
    public init(device: any MTLDevice, shaders: ShaderSource) throws(GPUError) {
        // Everything is made into locals first: a noncopyable value cannot be left partly
        // initialized on a throwing path.
        guard device.supportsFamily(.metal4) else {
            throw .deviceUnavailable("\(device.name) does not support Metal 4")
        }
        guard let queue = device.makeMTL4CommandQueue() else {
            throw .deviceUnavailable("makeMTL4CommandQueue failed")
        }
        let compiler: any MTL4Compiler
        let library: any MTLLibrary
        let residency: any MTLResidencySet
        let tables: [any MTL4ArgumentTable]
        do {
            switch shaders {
            case .library(let url): library = try device.makeLibrary(URL: url)
            case .source(let source):
                let options = MTLCompileOptions()
                options.languageVersion = .version4_1
                options.mathMode = .fast
                library = try device.makeLibrary(source: source, options: options)
            }
        } catch {
            throw .shaderLibrary(String(describing: error))
        }
        do {
            compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
            let tableDescriptor = MTL4ArgumentTableDescriptor()
            tableDescriptor.maxBufferBindCount = 31
            tableDescriptor.maxTextureBindCount = 32
            tableDescriptor.maxSamplerStateBindCount = 8
            tables = try (0..<3).map { _ in
                try device.makeArgumentTable(descriptor: tableDescriptor)
            }
            let residencyDescriptor = MTLResidencySetDescriptor()
            residencyDescriptor.label = "hi_residency"
            residency = try device.makeResidencySet(descriptor: residencyDescriptor)
        } catch {
            throw .deviceUnavailable("Metal setup: \(error)")
        }
        queue.addResidencySet(residency)
        guard let timeline = device.makeSharedEvent(), let idleEvent = device.makeSharedEvent(),
            let fxFence = device.makeFence()
        else { throw .deviceUnavailable("event allocation failed") }

        let heapDescriptor = MTL4CounterHeapDescriptor()
        heapDescriptor.type = .timestamp
        heapDescriptor.count = maxTimestamps
        var slots: [FrameSlot] = []
        for i in 0..<framesInFlight {
            guard let allocator = device.makeCommandAllocator(),
                let commandBuffer = device.makeCommandBuffer(),
                let ring = device.makeBuffer(length: uploadRingSize, options: .storageModeShared)
            else { throw .deviceUnavailable("frame slot allocation failed") }
            ring.label = "upload_ring_\(i)"
            residency.addAllocation(ring)
            let heap: any MTL4CounterHeap
            do { heap = try device.makeCounterHeap(descriptor: heapDescriptor) } catch {
                throw .deviceUnavailable("counter heap: \(error)")
            }
            slots.append(
                unsafe FrameSlot(
                    allocator: allocator, commandBuffer: commandBuffer, ring: ring,
                    ringBase: unsafe ring.contents(),
                    ringAddress: ring.gpuAddress, timestamps: heap))
        }
        // Precise timestamps can split encoders (MTL4Counters.h): 0.1–0.25 ms per frame on the
        // M2 Ultra. Only when profiling per pass (GPU_PROFILE); relaxed ones still frame the work.
        let environment = ProcessInfo.processInfo.environment

        self.device = device
        self.queue = queue
        self.compiler = compiler
        self.library = library
        computeTable = tables[0]
        vertexTable = tables[1]
        fragmentTable = tables[2]
        self.residency = residency
        self.timeline = timeline
        self.idleEvent = idleEvent
        self.fxFence = fxFence
        self.slots = slots
        timestampFrequency = Double(device.queryTimestampFrequency())
        timestampGranularity = environment["GPU_PROFILE"] != nil ? .precise : .relaxed
        logPipelineStats = environment["GPU_PIPELINE_STATS"] != nil
    }

    deinit {
        drainQueue()
    }

    public var adapterName: String { device.name }

    var slot: Int { Int(frameNumber % UInt64(framesInFlight)) }

    /// A label for Metal from a static string, made once: setting it again allocates nothing.
    mutating func label(_ s: StaticString) -> String {
        let key = UInt(bitPattern: unsafe s.utf8Start)
        if let cached = labels[key] { return cached }
        let made = NSString(string: s.description) as String
        labels[key] = made
        return made
    }

    mutating func track(_ allocation: any MTLAllocation) {
        residency.addAllocation(allocation)
        residencyDirty = true
    }

    // MARK: Buffers

    public mutating func makeBuffer(_ descriptor: BufferDescriptor) throws(GPUError) -> GPUBuffer {
        // Unified memory: every MemoryUsage is shared storage.
        guard descriptor.size >= 0, descriptor.size <= device.maxBufferLength,
            let buffer = device.makeBuffer(
                length: max(descriptor.size, 16), options: .storageModeShared)
        else {
            throw .allocationFailed(label: descriptor.label, bytes: descriptor.size)
        }
        buffer.label = descriptor.label
        track(buffer)
        let handle = buffers.insert(
            unsafe BufferEntry(
                buffer: buffer, address: buffer.gpuAddress, length: buffer.length,
                contents: unsafe buffer.contents()))
        return GPUBuffer(
            handle: handle, info: .init(size: descriptor.size, usage: descriptor.usage),
            retirement: retirement)
    }

    public mutating func write<T: BitwiseCopyable>(
        _ values: Span<T>, to buffer: borrowing GPUBuffer, offset: Int
    ) {
        let entry = buffers[buffer.handle]
        let bytes = unsafe values.bytes
        precondition(
            offset >= 0 && offset + bytes.byteCount <= entry.length, "buffer write out of range")
        bytes.withUnsafeBytes { source in
            if let base = source.baseAddress {
                unsafe (entry.contents + offset).copyMemory(from: base, byteCount: source.count)
            }
        }
    }

    public func read<T: BitwiseCopyable>(
        _ buffer: borrowing GPUBuffer, offset: Int, into destination: inout MutableSpan<T>
    ) {
        let entry = buffers[buffer.handle]
        let byteCount = destination.count * MemoryLayout<T>.stride
        precondition(offset >= 0 && offset + byteCount <= entry.length, "buffer read out of range")
        destination.withUnsafeMutableBytes { target in
            if let base = target.baseAddress {
                unsafe base.copyMemory(from: entry.contents + offset, byteCount: target.count)
            }
        }
    }

    // MARK: Textures

    public mutating func makeTexture(_ descriptor: TextureDescriptor) throws(GPUError) -> GPUTexture
    {
        let samples = descriptor.sampleCount
        guard samples > 0,
            samples == 1
                || (descriptor.dimension == .d2 && descriptor.mipLevels <= 1
                    && !descriptor.cpuAccess && device.supportsTextureSampleCount(samples))
        else { throw .invalidResource }
        let d = MTLTextureDescriptor()
        switch descriptor.dimension {
        case .d2: d.textureType = samples > 1 ? .type2DMultisample : .type2D
        case .d3: d.textureType = .type3D
        case .cube: d.textureType = .typeCube
        case .cubeArray: d.textureType = .typeCubeArray
        }
        d.sampleCount = samples
        d.width = descriptor.width
        d.height = descriptor.height
        if descriptor.dimension == .cubeArray {
            d.depth = 1
            d.arrayLength = descriptor.depth
        } else if descriptor.dimension == .cube {
            d.depth = 1
        } else {
            d.depth = descriptor.depth
        }
        d.pixelFormat = descriptor.format.metal
        d.mipmapLevelCount = max(descriptor.mipLevels, 1)
        var usage: MTLTextureUsage = []
        if descriptor.usage.contains(.sampled) { usage.insert(.shaderRead) }
        if descriptor.usage.contains(.storage) { usage.formUnion([.shaderRead, .shaderWrite]) }
        if descriptor.usage.contains(.renderTarget) { usage.insert(.renderTarget) }
        d.usage = usage
        d.storageMode = descriptor.cpuAccess ? .shared : .private
        guard let texture = device.makeTexture(descriptor: d) else {
            throw .allocationFailed(label: descriptor.label, bytes: 0)
        }
        texture.label = descriptor.label
        track(texture)
        let info = TextureInfo(
            dimension: descriptor.dimension, format: descriptor.format, width: descriptor.width,
            height: descriptor.height, depth: descriptor.dimension == .cube ? 1 : descriptor.depth,
            mipLevels: max(descriptor.mipLevels, 1), sampleCount: samples)
        let handle = textures.insert(
            TextureEntry(texture: texture, id: texture.gpuResourceID, info: info, tracked: true))
        return GPUTexture(handle: handle, info: info, retirement: retirement)
    }

    public mutating func write(
        _ bytes: RawSpan, to texture: borrowing GPUTexture, slice: Int, mip: Int
    ) {
        let entry = textures[texture.handle]
        let info = entry.info
        let (width, height) = info.size(mip: mip)
        let depth = info.dimension == .d3 ? info.depth : 1
        let rowBytes = info.format.rowBytes(width: width)
        let imageBytes = info.format.levelBytes(width: width, height: height)
        precondition(
            bytes.byteCount == imageBytes * depth,
            "texture write: \(bytes.byteCount) bytes for a \(imageBytes * depth)-byte level")
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: depth))
        bytes.withUnsafeBytes { source in
            guard let base = source.baseAddress else { return }
            unsafe entry.texture.replace(
                region: region, mipmapLevel: mip, slice: slice, withBytes: base,
                bytesPerRow: rowBytes,
                bytesPerImage: info.dimension == .d3 ? imageBytes : 0)
        }
    }

    public mutating func makeView(of texture: borrowing GPUTexture, slice: Int, mip: Int)
        throws(GPUError) -> GPUTexture
    {
        guard textures.contains(texture.handle) else { throw .invalidResource }
        let entry = textures[texture.handle]
        precondition(
            entry.info.dimension != .d3 && entry.info.sampleCount == 1,
            "makeView: a single-sample 2D or cube texture")
        precondition(
            slice < entry.info.sliceCount && mip < entry.info.mipLevels,
            "makeView: slice \(slice), mip \(mip) out of range")
        guard
            let view = entry.texture.makeTextureView(
                pixelFormat: entry.info.format.metal, textureType: .type2D, levels: mip..<(mip + 1),
                slices: slice..<(slice + 1))
        else { throw .allocationFailed(label: "view of slice \(slice), mip \(mip)", bytes: 0) }
        let (width, height) = entry.info.size(mip: mip)
        let info = TextureInfo(
            dimension: .d2, format: entry.info.format, width: width, height: height, depth: 1,
            mipLevels: 1)
        let handle = textures.insert(
            TextureEntry(texture: view, id: view.gpuResourceID, info: info, tracked: false))
        return GPUTexture(handle: handle, info: info, retirement: retirement)
    }

    public mutating func makeTextureTable(_ label: String, capacity: Int) throws(GPUError)
        -> GPUTextureTable
    {
        // A texture in an argument buffer is its 8-byte MTLResourceID, so a shared buffer of IDs
        // is an array<texture2d<float>, N> to the shader.
        guard
            let buffer = device.makeBuffer(
                length: max(capacity * 8, 16), options: .storageModeShared)
        else {
            throw .allocationFailed(label: label, bytes: capacity * 8)
        }
        buffer.label = label
        track(buffer)
        let handle = textureTables.insert(
            unsafe TextureTableEntry(
                buffer: buffer, address: buffer.gpuAddress, contents: unsafe buffer.contents(),
                capacity: capacity))
        return GPUTextureTable(
            handle: handle, info: .init(capacity: capacity), retirement: retirement)
    }

    public mutating func setEntry(
        _ index: Int, of table: borrowing GPUTextureTable, to texture: TextureHandle
    ) {
        let entry = textureTables[table.handle]
        precondition(
            index >= 0 && index < entry.capacity,
            "texture table index \(index) out of range (\(entry.capacity))")
        let id = textures[texture].id
        unsafe entry.contents.storeBytes(of: id, toByteOffset: index * 8, as: MTLResourceID.self)
    }

    // MARK: Samplers and pipelines

    public mutating func makeSampler(_ descriptor: SamplerDescriptor) throws(GPUError) -> GPUSampler
    {
        let d = MTLSamplerDescriptor()
        let filter: MTLSamplerMinMagFilter = descriptor.filter == .nearest ? .nearest : .linear
        d.minFilter = filter
        d.magFilter = filter
        let address: MTLSamplerAddressMode =
            descriptor.address == .clampToEdge ? .clampToEdge : .repeat
        d.sAddressMode = address
        d.tAddressMode = address
        d.rAddressMode = address
        d.supportArgumentBuffers = true
        guard let state = device.makeSamplerState(descriptor: d) else {
            throw .allocationFailed(label: "sampler", bytes: 0)
        }
        let handle = samplers.insert(SamplerEntry(state: state, id: state.gpuResourceID))
        return GPUSampler(handle: handle, info: descriptor, retirement: retirement)
    }

    func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
        let f = MTL4LibraryFunctionDescriptor()
        f.name = name
        f.library = library
        return f
    }

    public mutating func makeComputePipeline(_ entry: String) throws(GPUError) -> ComputePipeline {
        let d = MTL4ComputePipelineDescriptor()
        d.computeFunctionDescriptor = function(entry)
        d.label = entry
        let state: any MTLComputePipelineState
        do {
            state = try compiler.makeComputePipelineState(descriptor: d, compilerTaskOptions: nil)
        } catch {
            throw .pipeline(name: entry, message: "\(error)")
        }
        // GPU_PIPELINE_STATS: occupancy hints (a register-heavy kernel allows fewer threads per
        // threadgroup than the 1024 maximum).
        if logPipelineStats {
            print(
                "[pipeline] \(entry): max threads/group \(state.maxTotalThreadsPerThreadgroup), simd width \(state.threadExecutionWidth), static threadgroup memory \(state.staticThreadgroupMemoryLength) B"
            )
        }
        let handle = computePipelines.insert(state)
        return ComputePipeline(
            handle: handle,
            info: .init(maxThreadsPerThreadgroup: state.maxTotalThreadsPerThreadgroup),
            retirement: retirement)
    }

    /// Compile a render pipeline. Metal needs no texture slots declared, so
    /// `sampledTextures` changes nothing.
    public mutating func makeRenderPipeline(
        _ descriptor: RenderPipelineDescriptor, sampledTextures: Set<Int>
    ) throws(GPUError) -> RenderPipeline {
        try makeRenderPipeline(descriptor)
    }

    public mutating func makeRenderPipeline(_ descriptor: RenderPipelineDescriptor) throws(GPUError)
        -> RenderPipeline
    {
        func setUpColors(_ colors: MTL4RenderPipelineColorAttachmentDescriptorArray) {
            let blend = descriptor.blend
            for (i, format) in descriptor.colorFormats.enumerated() {
                let attachment = colors[i]!
                attachment.pixelFormat = format.metal
                attachment.writeMask = blend.writeMask.metal
                guard blend.color != nil || blend.alpha != nil else {
                    attachment.blendingState = .disabled
                    continue
                }
                // A channel group without an equation is written as is: one × src + zero × dst.
                let color = blend.color ?? BlendEquation(.one, .zero)
                let alpha = blend.alpha ?? BlendEquation(.one, .zero)
                attachment.blendingState = .enabled
                attachment.sourceRGBBlendFactor = color.source.metal
                attachment.destinationRGBBlendFactor = color.destination.metal
                attachment.rgbBlendOperation = color.operation.metal
                attachment.sourceAlphaBlendFactor = alpha.source.metal
                attachment.destinationAlphaBlendFactor = alpha.destination.metal
                attachment.alphaBlendOperation = alpha.operation.metal
            }
        }
        let samples = max(descriptor.sampleCount, 1)
        let state: any MTLRenderPipelineState
        do {
            if let mesh = descriptor.mesh {
                let d = MTL4MeshRenderPipelineDescriptor()
                d.label = descriptor.label
                if let object = mesh.objectEntry { d.objectFunctionDescriptor = function(object) }
                d.meshFunctionDescriptor = function(mesh.meshEntry)
                d.fragmentFunctionDescriptor = function(descriptor.fragmentEntry)
                setUpColors(d.colorAttachments)
                d.rasterSampleCount = samples
                state = try compiler.makeRenderPipelineState(
                    descriptor: d, compilerTaskOptions: nil)
            } else {
                let d = MTL4RenderPipelineDescriptor()
                d.label = descriptor.label
                d.vertexFunctionDescriptor = function(descriptor.vertexEntry)
                d.fragmentFunctionDescriptor = function(descriptor.fragmentEntry)
                setUpColors(d.colorAttachments)
                d.rasterSampleCount = samples
                state = try compiler.makeRenderPipelineState(
                    descriptor: d, compilerTaskOptions: nil)
            }
        } catch {
            throw .pipeline(name: descriptor.label, message: "\(error)")
        }
        var depthStencilState: (any MTLDepthStencilState)?
        if let depthStencil = descriptor.depthStencil {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = depthStencil.compare.metal
            d.isDepthWriteEnabled = depthStencil.write
            if let stencil = depthStencil.stencil {
                let s = MTLStencilDescriptor()
                s.stencilCompareFunction = stencil.compare.metal
                s.stencilFailureOperation = stencil.fail.metal
                s.depthFailureOperation = stencil.depthFail.metal
                s.depthStencilPassOperation = stencil.pass.metal
                s.readMask = UInt32(stencil.readMask)
                s.writeMask = UInt32(stencil.writeMask)
                d.frontFaceStencil = s
                d.backFaceStencil = s
            }
            guard let made = device.makeDepthStencilState(descriptor: d) else {
                throw .pipeline(name: descriptor.label, message: "depth-stencil state")
            }
            depthStencilState = made
        }
        let handle = renderPipelines.insert(
            RenderPipelineEntry(
                state: state, depthStencil: depthStencilState,
                stencilReference: descriptor.depthStencil?.stencil.map { UInt32($0.reference) },
                cullMode: descriptor.cullBack ? .back : .none))
        return RenderPipeline(
            handle: handle, info: .init(isMeshPipeline: descriptor.mesh != nil),
            retirement: retirement)
    }

    // MARK: Frames

    public mutating func beginFrame() {
        precondition(!inFrame, "beginFrame inside a frame")
        frameNumber += 1
        retirement.beginFrame(frameNumber)
        // Frame N reuses the slot of frame N − framesInFlight: wait for it to complete.
        if frameNumber > UInt64(framesInFlight) {
            wait(for: timeline, toReach: frameNumber - UInt64(framesInFlight), "a frame")
        }
        releaseRetired(completed: timeline.signaledValue)
        let s = slot
        slots[s].allocator.reset()
        resolveTimestamps(
            slot: s,
            frame: frameNumber > UInt64(framesInFlight) ? frameNumber - UInt64(framesInFlight) : 0)
        slots[s].timestampCount = 0
        ringOffset = 0
        frameDidWork = false
        slots[s].commandBuffer.beginCommandBuffer(allocator: slots[s].allocator)
        inFrame = true
    }

    /// Releases every retired resource whose last possible use has completed.
    mutating func releaseRetired(completed: UInt64) {
        var removedTracked = false
        // Collected first: the drain closure must not capture `self` mutably.
        var released = UniqueArray<RetiredResource>()
        retirement.drain(completed: completed) { released.append($0) }
        for i in 0..<released.count {
            let r = released[i]
            switch r.kind {
            case .buffer:
                if let e = buffers.remove(index: r.index, generation: r.generation) {
                    residency.removeAllocation(e.buffer)
                    removedTracked = true
                }
            case .texture:
                if let e = textures.remove(index: r.index, generation: r.generation), e.tracked {
                    residency.removeAllocation(e.texture)
                    removedTracked = true
                }
            case .textureTable:
                if let e = textureTables.remove(index: r.index, generation: r.generation) {
                    residency.removeAllocation(e.buffer)
                    removedTracked = true
                }
            case .sampler: _ = samplers.remove(index: r.index, generation: r.generation)
            case .computePipeline:
                _ = computePipelines.remove(index: r.index, generation: r.generation)
            case .renderPipeline:
                _ = renderPipelines.remove(index: r.index, generation: r.generation)
            case .upscaler: _ = upscalers.remove(index: r.index, generation: r.generation)
            case .interpolator: _ = interpolators.remove(index: r.index, generation: r.generation)
            }
        }
        if removedTracked { residencyDirty = true }
    }

    mutating func resolveTimestamps(slot s: Int, frame: UInt64) {
        let count = slots[s].timestampCount
        guard count > 1, let data = try? slots[s].timestamps.resolveCounterRange(0..<count) else {
            return
        }
        ticksStorage.removeAll()
        timingsStorage.removeAll()
        let n = min(count, data.count / 8)
        unsafe data.withUnsafeBytes { raw in
            for i in 0..<n {
                let ticks = unsafe raw.load(fromByteOffset: i * 8, as: UInt64.self)
                ticksStorage.append(GPUTick(label: slots[s].timestampLabels[i], ticks: ticks))
            }
        }
        for i in 1..<n {
            let elapsed = ticksStorage[i].ticks &- ticksStorage[i - 1].ticks
            let ms =
                ticksStorage[i].ticks >= ticksStorage[i - 1].ticks
                ? Double(elapsed) / timestampFrequency * 1000 : 0
            timingsStorage.append(
                PassTiming(label: slots[s].timestampLabels[i], milliseconds: Float(ms)))
        }
        resolvedTimestampFrame = frame
    }

    public mutating func acquireSurface() -> TextureHandle? {
        guard var s = surface, let drawable = s.layer.nextDrawable() else { return nil }
        let texture = drawable.texture
        s.drawable = drawable
        textures.set(
            s.handle,
            TextureEntry(
                texture: texture, id: texture.gpuResourceID,
                info: TextureInfo(
                    dimension: .d2, format: .bgra8UnormSrgb, width: s.width, height: s.height,
                    depth: 1, mipLevels: 1),
                tracked: false))
        surface = s
        return s.handle
    }

    public var surfaceFormat: TextureFormat { .bgra8UnormSrgb }

    public mutating func resizeSurface(width: Int, height: Int) {
        guard var s = surface else { return }
        s.width = max(width, 1)
        s.height = max(height, 1)
        s.layer.drawableSize = CGSize(width: s.width, height: s.height)
        surface = s
    }

    /// The layer frames are presented to, for the platform shell to host in its view. One per
    /// device; `width` × `height` are drawable pixels, `scale` the backing scale factor.
    public mutating func makeSurfaceLayer(width: Int, height: Int, scale: Double) -> CAMetalLayer {
        precondition(surface == nil, "the device already has a surface")
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 3
        layer.contentsScale = scale
        layer.drawableSize = CGSize(width: width, height: height)
        // The layer's own residency set holds the drawables.
        queue.addResidencySet(layer.residencySet)
        let handle = textures.reserve()
        surface = Surface(layer: layer, handle: handle, drawable: nil, width: width, height: height)
        return layer
    }

    public mutating func endFrame() {
        precondition(inFrame, "endFrame outside a frame")
        inFrame = false
        if residencyDirty {
            residency.commit()
            residencyDirty = false
        }
        let s = slot
        let commandBuffer = slots[s].commandBuffer
        commandBuffer.endCommandBuffer()

        let drawable = surface?.drawable
        if let drawable { queue.waitForDrawable(drawable) }

        let options = MTL4CommitOptions()
        // Present-only submissions (frame interpolation's second present) must not replace the
        // frame's GPU time.
        let didWork = frameDidWork
        let feedback = self.feedback
        options.addFeedbackHandler { result in
            if let error = result.error { feedback.recordFailure("\(error)") }
            if didWork {
                let ms = Float((result.gpuEndTime - result.gpuStartTime) * 1000)
                feedback.gpuMillisecondsBits.store(ms.bitPattern, ordering: .relaxed)
            }
        }
        queue.commit([commandBuffer], options: options)
        if let drawable {
            queue.signalDrawable(drawable)
            drawable.present()
        }
        queue.signalEvent(timeline, value: frameNumber)
        signaled = frameNumber
        if var surface {
            surface.drawable = nil
            textures.set(surface.handle, nil)
            self.surface = surface
        }
    }

    /// Exposes the native texture to a window host. Retain the GPU resource
    /// until the host has finished sampling the texture.
    public func presentationTexture(_ texture: borrowing GPUTexture) -> any MTLTexture {
        textures[texture.handle].texture
    }

    /// Signals presentation readiness after the submitted producer work.
    public func signalPresentationReady(_ event: any MTLSharedEvent, value: UInt64) {
        precondition(!inFrame, "submit the frame before signalling presentation readiness")
        // The window waits for this value on its own queue. A failed queue
        // would never signal it, and the window would stop with it.
        if feedback.hasFailed {
            event.signaledValue = value
        } else {
            queue.signalEvent(event, value: value)
        }
    }

    /// Throws once the GPU has stopped a frame. The device draws nothing more.
    package func checkHealth() throws(GPUError) {
        if feedback.hasFailed {
            throw .deviceUnavailable("the GPU stopped a frame on \(device.name)")
        }
    }

    /// Whether `beginFrame` would return without waiting for the GPU.
    package var canBeginFrameWithoutWaiting: Bool {
        let next = frameNumber + 1
        return next <= UInt64(framesInFlight)
            || hasCompleted(frame: next - UInt64(framesInFlight))
    }

    /// The last frame handed to the GPU, or zero before the first.
    package var submittedFrame: UInt64 { signaled }

    /// Whether the GPU has finished `frame`, a value of `submittedFrame`.
    package func hasCompleted(frame: UInt64) -> Bool { timeline.signaledValue >= frame }

    public mutating func waitIdle() {
        drainQueue()
        releaseRetired(completed: timeline.signaledValue)
    }

    /// Waits for the last committed frame, then for any work committed since (a frame being
    /// recorded never signals before it ends, so waiting on its own number would deadlock).
    func drainQueue() {
        wait(for: timeline, toReach: signaled, "the last frame")
        let value = idleEvent.signaledValue + 1
        queue.signalEvent(idleEvent, value: value)
        wait(for: idleEvent, toReach: value, "the queue to drain")
    }

    /// Blocks until `event` reaches `value`, or until the GPU has stopped a frame: nothing on the
    /// queue runs or signals after that.
    private func wait(for event: any MTLSharedEvent, toReach value: UInt64, _ what: StaticString) {
        var attempts = 0
        while !event.wait(untilSignaledValue: value, timeoutMS: 50) {
            if feedback.hasFailed { return }
            attempts += 1
            if attempts % 20 == 0 { print("[GPUMetal] waiting for \(what)...") }
        }
    }

    public var lastFrameStats: FrameStats {
        FrameStats(
            gpuMilliseconds: Float(
                bitPattern: feedback.gpuMillisecondsBits.load(ordering: .relaxed)))
    }

    public var passTimings: Span<PassTiming> {
        @_lifetime(borrow self) get { timingsStorage.span }
    }

    public var resolvedTimestamps: Span<GPUTick> {
        @_lifetime(borrow self) get { ticksStorage.span }
    }

    public func gpuClockNow() -> UInt64 {
        let (_, gpu) = device.sampleTimestamps()
        // sampleTimestamps reports nanoseconds; counter-heap ticks run at timestampFrequency
        // (24 MHz on Apple silicon): the same timeline in different units.
        return UInt64(Double(gpu) * timestampFrequency / 1e9)
    }

    /// Resources whose owners were dropped but whose last frame has not completed.
    public var pendingReleaseCount: Int { retirement.pendingCount }
    /// Live buffers and textures in the registries (for leak tests).
    public var liveBufferCount: Int { buffers.liveCount }
    public var liveTextureCount: Int { textures.liveCount }
}
#endif
