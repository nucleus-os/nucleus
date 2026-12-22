// The device: creates resources, runs frames, and carries out what the encoders record.
//
// The backend is static. The renderer is generic over `Device: GPUDevice` and specialized for
// the concrete backend (`@specialized(where Device == MetalDevice)` on its frame entry points),
// so frame paths have no existentials and no witness-table calls.
//
// The requirements under "Encoding" are the backend half of `ComputeEncoder` and
// `RenderEncoder` (Encoders.swift). Renderer code never calls them directly: it records through
// an encoder, which exists only inside `frame.compute` / `frame.render`.

/// The common resource and direct drawing operations of graphics backends.
/// Render through scoped frame and pass encoders. Check pipeline creation
/// for unsupported formats and shader features.
public protocol RenderDevice: ~Copyable {
    /// The backend's state for one open render pass.
    associatedtype RenderPass

    /// Driver-reported name of the selected adapter.
    var adapterName: String { get }

    /// Allocate a buffer owned by this device.
    mutating func makeBuffer(_ descriptor: BufferDescriptor) throws(GPUError) -> GPUBuffer
    /// Copies `values` into `buffer` at byte `offset`. Must not race GPU use of that range.
    mutating func write<T: BitwiseCopyable>(
        _ values: Span<T>, to buffer: borrowing GPUBuffer, offset: Int)
    /// Copies GPU-written data out of a buffer at byte `offset`, filling `destination`. Meaningful
    /// once the frame that wrote it has completed.
    func read<T: BitwiseCopyable>(
        _ buffer: borrowing GPUBuffer, offset: Int, into destination: inout MutableSpan<T>)

    /// Allocate a texture with a supported format, extent and usage.
    mutating func makeTexture(_ descriptor: TextureDescriptor) throws(GPUError) -> GPUTexture

    /// Compile the shader stages and attachment state for a draw.
    mutating func makeRenderPipeline(_ descriptor: RenderPipelineDescriptor) throws(GPUError)
        -> RenderPipeline
    /// Compile a pipeline whose fragment stage reads the textures bound at
    /// `sampledTextures`. Vulkan and Direct3D 12 declare those slots when they
    /// compile. Metal ignores them.
    mutating func makeRenderPipeline(
        _ descriptor: RenderPipelineDescriptor, sampledTextures: Set<Int>
    ) throws(GPUError) -> RenderPipeline

    /// Waits until a frame slot is free and opens a frame. `frame(_:)` pairs it with `endFrame`.
    mutating func beginFrame()

    /// Submit the work recorded in this frame.
    mutating func endFrame()
    /// Waits for all submitted work.
    mutating func waitIdle()

    /// Open a pass using the frame encoder's attachment description.
    mutating func beginRender(_ descriptor: RenderPassDescriptor, label: StaticString) -> RenderPass
    /// Close the pass before submitting its enclosing frame.
    mutating func endRender(_ pass: RenderPass)
    /// Bind the pipeline and each stage's resources for subsequent draws.
    mutating func bind(
        _ pipeline: RenderPipelineHandle, geometry: ArgumentTable, fragment: ArgumentTable,
        pass: RenderPass)

    /// Map normalized coordinates into the given pixel rectangle.
    mutating func setViewport(x: Int, y: Int, width: Int, height: Int, pass: RenderPass)
    /// Restrict rasterization to a pixel rectangle.
    mutating func setScissor(x: Int, y: Int, width: Int, height: Int, pass: RenderPass)
    /// Choose the winding that identifies front-facing triangles.
    mutating func setFrontFace(_ winding: Winding, pass: RenderPass)
    /// Draw consecutive vertices for each instance.
    mutating func draw(
        primitive: PrimitiveType, vertexCount: Int, instanceCount: Int, pass: RenderPass)
    /// Draw from an index buffer using an element offset and a signed vertex base.
    mutating func drawIndexed(
        primitive: PrimitiveType, indices: BufferHandle, indexType: IndexType, indexCount: Int,
        firstIndex: Int,
        baseVertex: Int, instanceCount: Int, pass: RenderPass)
}

/// A full graphics and compute device with profiling and indirect execution.
public protocol GPUDevice: RenderDevice, ~Copyable {
    /// The backend's state for one open compute pass (Metal: its command encoder).
    associatedtype ComputePass

    // MARK: Resources

    /// Uploads mip level `mip` of slice `slice` (a cube face: cube × 6 + face) of a CPU-access
    /// texture, tightly packed. A 3D texture takes all its depth layers at once (slice 0).
    mutating func write(_ bytes: RawSpan, to texture: borrowing GPUTexture, slice: Int, mip: Int)
    /// A 2D view of one slice (a cube face, or cube × 6 + face of a cube array) at one mip level:
    /// a render target for that face, or a mip to write from compute. Shares the texture's memory
    /// and keeps it alive.
    mutating func makeView(of texture: borrowing GPUTexture, slice: Int, mip: Int) throws(GPUError)
        -> GPUTexture

    /// A bindless texture table of `capacity` entries, which shaders index with a uint.
    mutating func makeTextureTable(_ label: String, capacity: Int) throws(GPUError)
        -> GPUTextureTable
    mutating func setEntry(
        _ index: Int, of table: borrowing GPUTextureTable, to texture: TextureHandle)

    mutating func makeSampler(_ descriptor: SamplerDescriptor) throws(GPUError) -> GPUSampler
    /// A compute pipeline from the shader library's kernel `entry`.
    mutating func makeComputePipeline(_ entry: String) throws(GPUError) -> ComputePipeline

    /// A temporal upscaler, or nil when the device has none.
    mutating func makeUpscaler(_ descriptor: UpscalerDescriptor) throws(GPUError) -> Upscaler?
    /// A frame interpolator, optionally paired with an upscaler, or nil when the device has none.
    mutating func makeInterpolator(_ descriptor: InterpolatorDescriptor, upscaler: UpscalerHandle?)
        throws(GPUError) -> Interpolator?

    // MARK: Frames

    /// The surface image for this frame, if the device presents to one.
    mutating func acquireSurface() -> TextureHandle?
    var surfaceFormat: TextureFormat { get }
    mutating func resizeSurface(width: Int, height: Int)

    var lastFrameStats: FrameStats { get }
    /// Per-section GPU times of the most recently resolved frame (from encoder timestamps).
    var passTimings: Span<PassTiming> { get }
    /// That frame's raw timestamps, for profilers, and the number of the frame they belong to.
    var resolvedTimestamps: Span<GPUTick> { get }
    var resolvedTimestampFrame: UInt64 { get }
    /// GPU ticks per second.
    var timestampFrequency: Double { get }
    /// The GPU clock now, in timestamp ticks (profiler calibration).
    func gpuClockNow() -> UInt64

    // MARK: Encoding (through ComputeEncoder / RenderEncoder only)

    mutating func beginCompute(label: StaticString) -> ComputePass
    mutating func endCompute(_ pass: ComputePass)
    mutating func bind(_ pipeline: ComputePipelineHandle, _ table: ArgumentTable, pass: ComputePass)
    mutating func setConstants<T: BitwiseCopyable>(_ value: T, slot: Int, pass: ComputePass)
    mutating func setConstants<T: BitwiseCopyable>(_ values: Span<T>, slot: Int, pass: ComputePass)
    mutating func dispatch(groups: SIMD3<UInt32>, groupSize: SIMD3<UInt32>, pass: ComputePass)
    mutating func dispatchIndirect(
        arguments: BufferHandle, offset: Int, groupSize: SIMD3<UInt32>, pass: ComputePass)
    mutating func barrier(after: Stages, before: Stages, pass: ComputePass)
    mutating func copy(_ source: TextureHandle, to destination: TextureHandle, pass: ComputePass)
    mutating func copy(
        _ source: TextureHandle, slice: Int, mip: Int, to destination: TextureHandle,
        slice destinationSlice: Int,
        mip destinationMip: Int, pass: ComputePass)
    mutating func copy(
        _ source: TextureHandle, slice: Int, mip: Int, region: TextureRegion,
        to buffer: BufferHandle, offset: Int,
        pass: ComputePass)
    mutating func generateMipmaps(_ texture: TextureHandle, pass: ComputePass)
    mutating func timestamp(_ label: StaticString, pass: ComputePass)

    mutating func setConstants<T: BitwiseCopyable>(
        _ value: T, stage: RenderStage, slot: Int, pass: RenderPass)
    mutating func setConstants<T: BitwiseCopyable>(
        _ values: Span<T>, stage: RenderStage, slot: Int, pass: RenderPass)
    mutating func drawIndirect(arguments: BufferHandle, offset: Int, pass: RenderPass)
    mutating func drawIndexedIndirect(
        indices: BufferHandle, arguments: BufferHandle, offset: Int, pass: RenderPass)
    mutating func drawMesh(
        threadgroups: SIMD3<UInt32>, objectThreads: SIMD3<UInt32>, meshThreads: SIMD3<UInt32>,
        pass: RenderPass)
    mutating func drawMeshIndirect(
        arguments: BufferHandle, offset: Int, objectThreads: SIMD3<UInt32>,
        meshThreads: SIMD3<UInt32>, pass: RenderPass)
    mutating func barrier(after: Stages, before: Stages, pass: RenderPass)
    mutating func timestamp(_ label: StaticString, pass: RenderPass)

    /// Outside any pass.
    mutating func upscale(_ upscaler: UpscalerHandle, _ inputs: UpscaleInputs)
    mutating func interpolate(_ interpolator: InterpolatorHandle, _ inputs: InterpolateInputs)
    mutating func pushDebugGroup(_ label: StaticString)
    mutating func popDebugGroup()
}

/// The argument-table group a render binding goes to: geometry feeds the vertex stage, or the
/// object and mesh stages of a mesh pipeline.
@frozen public enum RenderStage: UInt8, BitwiseCopyable, Sendable { case geometry, fragment }

extension RenderDevice where Self: ~Copyable {
    /// Records and submits one frame: waits for a free frame slot, runs `body` with the frame,
    /// then submits it (also when `body` throws) and presents the surface image it acquired.
    @inlinable
    public mutating func frame<Result: ~Copyable, Failure: Error>(
        _ body: (inout Frame<Self>) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        beginFrame()
        defer { endFrame() }
        var frame = Frame(device: &self)
        return try body(&frame)
    }
}
