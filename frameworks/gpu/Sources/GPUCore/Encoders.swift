// Recording GPU work. Encoders exist only inside `frame.compute` / `frame.render`, as `inout`
// parameters of the closure. They are `~Copyable` and `~Escapable`, with their lifetime tied to
// the device access that opened them, so the compiler rejects any encoder that outlives its
// pass: it cannot be stored, returned, captured or consumed. Every call is a direct call into
// the backend; recording allocates nothing.

/// One frame being recorded (`device.frame { frame in … }`).
@frozen public struct Frame<Device: RenderDevice & ~Copyable>: ~Copyable, ~Escapable {
    @usableFromInline var device: MutableRef<Device>

    @_lifetime(&device) @inlinable
    init(device: inout Device) {
        self.device = MutableRef(&device)
    }

    /// Records a render pass into `targets`. Each pass first waits for all earlier GPU work of
    /// the queue; the viewport starts as the whole target.
    @inlinable
    public mutating func render<Result: ~Copyable, Failure: Error>(
        _ label: StaticString, _ targets: RenderPassDescriptor,
        _ body: (inout RenderEncoder<Device>) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        var encoder = RenderEncoder(device: &device.value, targets: targets, label: label)
        defer { encoder.end() }
        return try body(&encoder)
    }

}

extension Frame where Device: GPUDevice & ~Copyable {
    /// Runs a temporal upscaler, between passes.
    @inlinable public mutating func upscale(_ upscaler: UpscalerHandle, _ inputs: UpscaleInputs) {
        device.value.upscale(upscaler, inputs)
    }

    /// Runs a frame interpolator, between passes.
    @inlinable public mutating func interpolate(
        _ interpolator: InterpolatorHandle, _ inputs: InterpolateInputs
    ) {
        device.value.interpolate(interpolator, inputs)
    }

    /// Groups the passes `body` records under `label` in GPU captures.
    @inlinable
    public mutating func debugGroup<Result: ~Copyable, Failure: Error>(
        _ label: StaticString, _ body: (inout Frame<Device>) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        device.value.pushDebugGroup(label)
        defer { device.value.popDebugGroup() }
        return try body(&self)
    }

    /// The surface image to render into this frame, if the device presents to one.
    @inlinable public mutating func acquireSurface() -> TextureHandle? {
        device.value.acquireSurface()
    }

    /// Records a compute pass. Each pass first waits for all earlier GPU work of the queue.
    @inlinable
    public mutating func compute<Result: ~Copyable, Failure: Error>(
        _ label: StaticString, _ body: (inout ComputeEncoder<Device>) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        var encoder = ComputeEncoder(device: &device.value, label: label)
        defer { encoder.end() }
        return try body(&encoder)
    }
}

/// Records one compute pass.
@frozen public struct ComputeEncoder<Device: GPUDevice & ~Copyable>: ~Copyable, ~Escapable {
    @usableFromInline var device: MutableRef<Device>
    @usableFromInline let pass: Device.ComputePass

    @_lifetime(&device) @inlinable
    init(device: inout Device, label: StaticString) {
        pass = device.beginCompute(label: label)
        self.device = MutableRef(&device)
    }

    @inlinable mutating func end() { device.value.endCompute(pass) }

    /// Copies `value` into the frame's upload ring and binds it at buffer `slot` for the
    /// following dispatches.
    @inlinable public mutating func setConstants<T: BitwiseCopyable>(_ value: T, at slot: Int) {
        device.value.setConstants(value, slot: slot, pass: pass)
    }

    @inlinable public mutating func setConstants<T: BitwiseCopyable>(
        _ values: Span<T>, at slot: Int
    ) {
        device.value.setConstants(values, slot: slot, pass: pass)
    }

    /// Dispatches enough threadgroups of `groupSize` to cover `threads` (kernels bounds-check).
    @inlinable
    public mutating func dispatch(
        _ pipeline: ComputePipelineHandle, _ table: ArgumentTable, threads: SIMD3<UInt32>,
        groupSize: SIMD3<UInt32>
    ) {
        device.value.bind(pipeline, table, pass: pass)
        device.value.dispatch(
            groups: (threads &+ groupSize &- 1) / groupSize, groupSize: groupSize, pass: pass)
    }

    /// An 8×8 dispatch over a `width` × `height` image.
    @inlinable
    public mutating func dispatch2D(
        _ pipeline: ComputePipelineHandle, _ table: ArgumentTable, width: Int, height: Int
    ) {
        dispatch(
            pipeline, table, threads: SIMD3(UInt32(width), UInt32(height), 1),
            groupSize: SIMD3(8, 8, 1))
    }

    /// Dispatches the threadgroup counts (three uints) the GPU wrote into `arguments` at `offset`.
    @inlinable
    public mutating func dispatchIndirect(
        _ pipeline: ComputePipelineHandle, _ table: ArgumentTable, arguments: BufferHandle,
        offset: Int = 0,
        groupSize: SIMD3<UInt32>
    ) {
        device.value.bind(pipeline, table, pass: pass)
        device.value.dispatchIndirect(
            arguments: arguments, offset: offset, groupSize: groupSize, pass: pass)
    }

    /// Makes the writes of the earlier dispatches visible to the following ones.
    @inlinable public mutating func barrier(after: Stages = .compute, before: Stages = .compute) {
        device.value.barrier(after: after, before: before, pass: pass)
    }

    /// Copies every slice and mip of `source` into `destination` (same size, format and
    /// sample count).
    @inlinable public mutating func copy(_ source: TextureHandle, to destination: TextureHandle) {
        device.value.copy(source, to: destination, pass: pass)
    }

    /// Copies one slice and mip level into another of the same size and format.
    @inlinable
    public mutating func copy(
        _ source: TextureHandle, slice: Int, mip: Int, to destination: TextureHandle,
        slice destinationSlice: Int,
        mip destinationMip: Int
    ) {
        device.value.copy(
            source, slice: slice, mip: mip, to: destination, slice: destinationSlice,
            mip: destinationMip, pass: pass)
    }

    /// Copies a rectangle of one slice and mip into `buffer` at `offset`, rows tightly packed
    /// (`format.rowBytes(width:)` apart): picking reads the pixels under the cursor this way.
    /// The buffer holds them once the frame has completed.
    @inlinable
    public mutating func copy(
        _ texture: TextureHandle, slice: Int = 0, mip: Int = 0, region: TextureRegion,
        to buffer: BufferHandle,
        offset: Int = 0
    ) {
        device.value.copy(
            texture, slice: slice, mip: mip, region: region, to: buffer, offset: offset, pass: pass)
    }

    /// Fills mip levels 1 and up of every slice by filtering down from level 0.
    @inlinable public mutating func generateMipmaps(_ texture: TextureHandle) {
        device.value.generateMipmaps(texture, pass: pass)
    }

    /// Ends the GPU section `label`: its time since the previous timestamp is reported in
    /// `passTimings`.
    @inlinable public mutating func timestamp(_ label: StaticString) {
        device.value.timestamp(label, pass: pass)
    }
}

/// Records one render pass.
@frozen public struct RenderEncoder<Device: RenderDevice & ~Copyable>: ~Copyable, ~Escapable {
    @usableFromInline var device: MutableRef<Device>
    @usableFromInline let pass: Device.RenderPass

    @_lifetime(&device) @inlinable
    init(device: inout Device, targets: RenderPassDescriptor, label: StaticString) {
        pass = device.beginRender(targets, label: label)
        self.device = MutableRef(&device)
    }

    @inlinable mutating func end() { device.value.endRender(pass) }

    /// Restricts the following draws to a rectangle of the target, in pixels (viewport and
    /// scissor): rendering into one tile of an atlas.
    @inlinable public mutating func setViewport(x: Int, y: Int, width: Int, height: Int) {
        device.value.setViewport(x: x, y: y, width: width, height: height, pass: pass)
    }

    /// Clips the following draws to a rectangle of the target, in pixels, leaving the viewport
    /// as it is. `setViewport` resets it to the viewport.
    @inlinable public mutating func setScissor(x: Int, y: Int, width: Int, height: Int) {
        device.value.setScissor(x: x, y: y, width: width, height: height, pass: pass)
    }

    /// Which winding the following draws treat as front-facing (counter-clockwise when a pass
    /// opens). A mirrored view flips it.
    @inlinable public mutating func setFrontFace(_ winding: Winding) {
        device.value.setFrontFace(winding, pass: pass)
    }

    @inlinable
    public mutating func draw(
        _ pipeline: RenderPipelineHandle, geometry: ArgumentTable, fragment: ArgumentTable,
        primitive: PrimitiveType = .triangle, vertexCount: Int, instanceCount: Int = 1
    ) {
        device.value.bind(pipeline, geometry: geometry, fragment: fragment, pass: pass)
        device.value.draw(
            primitive: primitive, vertexCount: vertexCount, instanceCount: instanceCount, pass: pass
        )
    }

    /// Draws `indexCount` vertices read through `indices`, from index `firstIndex`, each index
    /// offset by `baseVertex`.
    @inlinable
    public mutating func drawIndexed(
        _ pipeline: RenderPipelineHandle, geometry: ArgumentTable, fragment: ArgumentTable,
        primitive: PrimitiveType = .triangle, indices: BufferHandle, indexType: IndexType,
        indexCount: Int,
        firstIndex: Int = 0, baseVertex: Int = 0, instanceCount: Int = 1
    ) {
        device.value.bind(pipeline, geometry: geometry, fragment: fragment, pass: pass)
        device.value.drawIndexed(
            primitive: primitive, indices: indices, indexType: indexType, indexCount: indexCount,
            firstIndex: firstIndex, baseVertex: baseVertex, instanceCount: instanceCount, pass: pass
        )
    }

}

extension RenderEncoder where Device: GPUDevice & ~Copyable {
    @inlinable public mutating func setConstants<T: BitwiseCopyable>(
        _ value: T, stage: RenderStage, at slot: Int
    ) {
        device.value.setConstants(value, stage: stage, slot: slot, pass: pass)
    }

    @inlinable public mutating func setConstants<T: BitwiseCopyable>(
        _ values: Span<T>, stage: RenderStage, at slot: Int
    ) {
        device.value.setConstants(values, stage: stage, slot: slot, pass: pass)
    }

    /// A triangle draw whose arguments (vertex count, instance count, first vertex, first
    /// instance) the GPU wrote into `arguments` at `offset`.
    @inlinable
    public mutating func drawIndirect(
        _ pipeline: RenderPipelineHandle, geometry: ArgumentTable, fragment: ArgumentTable,
        arguments: BufferHandle, offset: Int = 0
    ) {
        device.value.bind(pipeline, geometry: geometry, fragment: fragment, pass: pass)
        device.value.drawIndirect(arguments: arguments, offset: offset, pass: pass)
    }

    /// An indexed (UInt16) triangle draw with GPU-written arguments: index count, instance count,
    /// first index, base vertex, first instance.
    @inlinable
    public mutating func drawIndexedIndirect(
        _ pipeline: RenderPipelineHandle, geometry: ArgumentTable, fragment: ArgumentTable,
        indices: BufferHandle, arguments: BufferHandle, offset: Int = 0
    ) {
        device.value.bind(pipeline, geometry: geometry, fragment: fragment, pass: pass)
        device.value.drawIndexedIndirect(
            indices: indices, arguments: arguments, offset: offset, pass: pass)
    }

    /// A mesh-pipeline draw over a grid of object threadgroups (mesh threadgroups when the
    /// pipeline has no object stage).
    @inlinable
    public mutating func drawMesh(
        _ pipeline: RenderPipelineHandle, geometry: ArgumentTable, fragment: ArgumentTable,
        threadgroups: SIMD3<UInt32>, objectThreads: SIMD3<UInt32>, meshThreads: SIMD3<UInt32>
    ) {
        device.value.bind(pipeline, geometry: geometry, fragment: fragment, pass: pass)
        device.value.drawMesh(
            threadgroups: threadgroups, objectThreads: objectThreads, meshThreads: meshThreads,
            pass: pass)
    }

    /// A mesh-pipeline draw whose threadgroup grid (three uints) the GPU wrote.
    @inlinable
    public mutating func drawMeshIndirect(
        _ pipeline: RenderPipelineHandle, geometry: ArgumentTable, fragment: ArgumentTable,
        arguments: BufferHandle, offset: Int = 0, objectThreads: SIMD3<UInt32>,
        meshThreads: SIMD3<UInt32>
    ) {
        device.value.bind(pipeline, geometry: geometry, fragment: fragment, pass: pass)
        device.value.drawMeshIndirect(
            arguments: arguments, offset: offset, objectThreads: objectThreads,
            meshThreads: meshThreads, pass: pass)
    }

    @inlinable public mutating func barrier(after: Stages = .fragment, before: Stages = .fragment) {
        device.value.barrier(after: after, before: before, pass: pass)
    }

    @inlinable public mutating func timestamp(_ label: StaticString) {
        device.value.timestamp(label, pass: pass)
    }
}
