// What the encoders record, encoded straight into the frame's Metal 4 command buffer. Nothing
// here allocates: bindings are fixed slots, constants go into the frame's upload ring, labels
// come from a cache keyed by the static string.

#if canImport(Metal)
public import GPUCore
public import Metal
internal import MetalFX

extension MetalDevice {
    /// Copies `byteCount` bytes into the upload ring and returns their GPU address.
    mutating func upload(_ source: UnsafeRawPointer, byteCount: Int) -> UInt64 {
        let offset = ringOffset
        precondition(offset + byteCount <= uploadRingSize, "upload ring overflow")
        let s = slot
        unsafe (slots[s].ringBase + offset).copyMemory(from: source, byteCount: byteCount)
        ringOffset = (offset + byteCount + 255) & ~255
        return slots[s].ringAddress + UInt64(offset)
    }

    mutating func upload<T: BitwiseCopyable>(_ value: T) -> UInt64 {
        withUnsafeBytes(of: value) { unsafe upload($0.baseAddress!, byteCount: $0.count) }
    }

    mutating func upload<T: BitwiseCopyable>(_ values: Span<T>) -> UInt64 {
        unsafe values.bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return slots[slot].ringAddress }
            return unsafe upload(base, byteCount: raw.count)
        }
    }

    /// Which of the device's Metal argument tables a binding goes to. Named rather than passed:
    /// handing a stored table to a method of `self` made the optimizer copy the whole device
    /// and retain the table on every bind.
    enum TableSlot { case compute, vertex, fragment }

    /// Writes a table's occupied slots into one of the device's Metal argument tables.
    mutating func bind(_ table: borrowing ArgumentTable, into slot: TableSlot) {
        let target =
            switch slot {
            case .compute: computeTable
            case .vertex: vertexTable
            case .fragment: fragmentTable
            }
        var mask = table.bufferMask
        while mask != 0 {
            let i = mask.trailingZeroBitCount
            mask &= mask - 1
            switch table.buffers[i] {
            case .buffer(let buffer, let offset):
                target.setAddress(buffers[buffer].address + UInt64(offset), index: i)
            case .textureTable(let t):
                target.setAddress(textureTables[t].address, index: i)
            }
        }
        var textureMask = table.textureMask
        while textureMask != 0 {
            let i = textureMask.trailingZeroBitCount
            textureMask &= textureMask - 1
            target.setTexture(textures[table.textures[i]].id, index: i)
        }
        var samplerMask = table.samplerMask
        while samplerMask != 0 {
            let i = samplerMask.trailingZeroBitCount
            samplerMask &= samplerMask - 1
            target.setSamplerState(samplers[table.samplers[i]].id, index: i)
        }
    }

    var commandBuffer: any MTL4CommandBuffer { slots[slot].commandBuffer }

    mutating func recordTimestamp(_ label: StaticString, write: (any MTL4CounterHeap, Int) -> Void)
    {
        let s = slot
        let index = slots[s].timestampCount
        guard index < maxTimestamps else { return }
        write(slots[s].timestamps, index)
        slots[s].timestampLabels[index] = label
        slots[s].timestampCount = index + 1
    }

    var fxActive: Bool { upscalers.liveCount + interpolators.liveCount > 0 }

    // MARK: Compute

    public mutating func beginCompute(label: StaticString) -> any MTL4ComputeCommandEncoder {
        precondition(inFrame, "compute pass outside a frame")
        let name = self.label(label)
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            preconditionFailure("makeComputeCommandEncoder failed")
        }
        encoder.label = name
        // Consumer barrier: wait for all earlier work on the queue.
        encoder.barrier(
            afterQueueStages: allGPUStages, beforeStages: [.dispatch, .blit],
            visibilityOptions: .device)
        encoder.setArgumentTable(computeTable)
        if waitForFX {
            encoder.waitForFence(fxFence, beforeEncoderStages: [.dispatch, .blit])
            waitForFX = false
        }
        return encoder
    }

    public mutating func endCompute(_ pass: any MTL4ComputeCommandEncoder) {
        if fxActive { pass.updateFence(fxFence, afterEncoderStages: [.dispatch, .blit]) }
        pass.endEncoding()
    }

    public mutating func bind(
        _ pipeline: ComputePipelineHandle, _ table: ArgumentTable,
        pass: any MTL4ComputeCommandEncoder
    ) {
        pass.setComputePipelineState(computePipelines[pipeline])
        bind(table, into: .compute)
    }

    public mutating func setConstants<T: BitwiseCopyable>(
        _ value: T, slot index: Int, pass: any MTL4ComputeCommandEncoder
    ) {
        computeTable.setAddress(upload(value), index: index)
    }

    public mutating func setConstants<T: BitwiseCopyable>(
        _ values: Span<T>, slot index: Int, pass: any MTL4ComputeCommandEncoder
    ) {
        computeTable.setAddress(upload(values), index: index)
    }

    public mutating func dispatch(
        groups: SIMD3<UInt32>, groupSize: SIMD3<UInt32>, pass: any MTL4ComputeCommandEncoder
    ) {
        frameDidWork = true
        pass.dispatchThreadgroups(
            threadgroupsPerGrid: MTLSize(groups), threadsPerThreadgroup: MTLSize(groupSize))
    }

    public mutating func dispatchIndirect(
        arguments: BufferHandle, offset: Int, groupSize: SIMD3<UInt32>,
        pass: any MTL4ComputeCommandEncoder
    ) {
        frameDidWork = true
        pass.dispatchThreadgroups(
            indirectBuffer: buffers[arguments].address + UInt64(offset),
            threadsPerThreadgroup: MTLSize(groupSize))
    }

    public mutating func barrier(after: Stages, before: Stages, pass: any MTL4ComputeCommandEncoder)
    {
        pass.barrier(
            afterEncoderStages: after.metal.union([.dispatch, .blit]),
            beforeEncoderStages: before.metal.union([.dispatch, .blit]), visibilityOptions: .device)
    }

    public mutating func copy(
        _ source: TextureHandle, to destination: TextureHandle, pass: any MTL4ComputeCommandEncoder
    ) {
        pass.copy(
            sourceTexture: textures[source].texture,
            destinationTexture: textures[destination].texture)
    }

    public mutating func copy(
        _ source: TextureHandle, slice: Int, mip: Int, to destination: TextureHandle,
        slice destinationSlice: Int,
        mip destinationMip: Int, pass: any MTL4ComputeCommandEncoder
    ) {
        pass.copy(
            sourceTexture: textures[source].texture, sourceSlice: slice, sourceLevel: mip,
            destinationTexture: textures[destination].texture, destinationSlice: destinationSlice,
            destinationLevel: destinationMip, sliceCount: 1, levelCount: 1)
    }

    public mutating func copy(
        _ texture: TextureHandle, slice: Int, mip: Int, region: TextureRegion,
        to buffer: BufferHandle, offset: Int,
        pass: any MTL4ComputeCommandEncoder
    ) {
        let source = textures[texture]
        let target = buffers[buffer]
        let rowBytes = source.info.format.rowBytes(width: region.width)
        let byteCount = source.info.format.levelBytes(width: region.width, height: region.height)
        precondition(
            offset >= 0 && offset + byteCount <= target.length,
            "texture readback out of the buffer's range")
        pass.copy(
            sourceTexture: source.texture, sourceSlice: slice, sourceLevel: mip,
            sourceOrigin: MTLOrigin(x: region.x, y: region.y, z: 0),
            sourceSize: MTLSize(width: region.width, height: region.height, depth: 1),
            destinationBuffer: target.buffer, destinationOffset: offset,
            destinationBytesPerRow: rowBytes,
            destinationBytesPerImage: byteCount)
    }

    public mutating func generateMipmaps(
        _ texture: TextureHandle, pass: any MTL4ComputeCommandEncoder
    ) {
        pass.generateMipmaps(texture: textures[texture].texture)
    }

    public mutating func timestamp(_ label: StaticString, pass: any MTL4ComputeCommandEncoder) {
        let granularity = timestampGranularity
        recordTimestamp(label) { heap, index in
            pass.writeTimestamp(granularity: granularity, counterHeap: heap, index: index)
        }
    }

    // MARK: Render

    public mutating func beginRender(_ descriptor: RenderPassDescriptor, label: StaticString)
        -> any MTL4RenderCommandEncoder
    {
        precondition(inFrame, "render pass outside a frame")
        frameDidWork = true
        let pass = MTL4RenderPassDescriptor()
        for i in 0..<descriptor.colorCount {
            let color = descriptor.colors[i]
            let attachment = pass.colorAttachments[i]!
            attachment.texture = textures[color.texture].texture
            switch color.load {
            case .clear(let v):
                attachment.loadAction = .clear
                attachment.clearColor = MTLClearColor(
                    red: Double(v.x), green: Double(v.y), blue: Double(v.z), alpha: Double(v.w))
            case .load: attachment.loadAction = .load
            case .dontCare: attachment.loadAction = .dontCare
            }
            attachment.storeAction = storeAction(store: color.store, resolve: color.resolve)
            if !color.resolve.isNone { attachment.resolveTexture = textures[color.resolve].texture }
        }
        if let depth = descriptor.depth {
            let target = textures[depth.texture]
            let attachment = pass.depthAttachment!
            attachment.texture = target.texture
            if let clear = depth.clear {
                attachment.loadAction = .clear
                attachment.clearDepth = Double(clear)
            } else {
                attachment.loadAction = .load
            }
            attachment.storeAction = storeAction(store: depth.store, resolve: depth.resolve)
            if !depth.resolve.isNone {
                attachment.resolveTexture = textures[depth.resolve].texture
                attachment.depthResolveFilter = .sample0
            }
            if target.info.format.hasStencil {
                let stencil = pass.stencilAttachment!
                stencil.texture = target.texture
                if let clear = depth.stencilClear {
                    stencil.loadAction = .clear
                    stencil.clearStencil = UInt32(clear)
                } else {
                    stencil.loadAction = .load
                }
                stencil.storeAction = attachment.storeAction
                if !depth.resolve.isNone {
                    stencil.resolveTexture = attachment.resolveTexture
                    stencil.stencilResolveFilter = .sample0
                }
            }
        }
        pass.renderTargetWidth = descriptor.width
        pass.renderTargetHeight = descriptor.height
        let name = self.label(label)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            preconditionFailure("makeRenderCommandEncoder failed")
        }
        encoder.label = name
        encoder.barrier(
            afterQueueStages: allGPUStages, beforeStages: [.vertex, .fragment, .object, .mesh],
            visibilityOptions: .device)
        // The geometry table feeds the vertex stage, or the object and mesh stages.
        encoder.setArgumentTable(vertexTable, stages: [.vertex, .object, .mesh])
        encoder.setArgumentTable(fragmentTable, stages: .fragment)
        encoder.setFrontFacing(.counterClockwise)
        if waitForFX {
            encoder.waitForFence(fxFence, beforeEncoderStages: [.vertex, .fragment])
            waitForFX = false
        }
        encoder.setViewport(
            MTLViewport(
                originX: 0, originY: 0, width: Double(descriptor.width),
                height: Double(descriptor.height), znear: 0, zfar: 1))
        return encoder
    }

    func storeAction(store: Bool, resolve: TextureHandle) -> MTLStoreAction {
        if resolve.isNone { return store ? .store : .dontCare }
        return store ? .storeAndMultisampleResolve : .multisampleResolve
    }

    public mutating func endRender(_ pass: any MTL4RenderCommandEncoder) {
        if fxActive { pass.updateFence(fxFence, afterEncoderStages: [.vertex, .fragment]) }
        pass.endEncoding()
    }

    public mutating func bind(
        _ pipeline: RenderPipelineHandle, geometry: ArgumentTable, fragment: ArgumentTable,
        pass: any MTL4RenderCommandEncoder
    ) {
        let entry = renderPipelines[pipeline]
        pass.setRenderPipelineState(entry.state)
        if let depthStencil = entry.depthStencil { pass.setDepthStencilState(depthStencil) }
        if let reference = entry.stencilReference { pass.setStencilReferenceValue(reference) }
        pass.setCullMode(entry.cullMode)
        bind(geometry, into: .vertex)
        bind(fragment, into: .fragment)
    }

    func table(_ stage: RenderStage) -> any MTL4ArgumentTable {
        stage == .geometry ? vertexTable : fragmentTable
    }

    public mutating func setConstants<T: BitwiseCopyable>(
        _ value: T, stage: RenderStage, slot index: Int, pass: any MTL4RenderCommandEncoder
    ) {
        table(stage).setAddress(upload(value), index: index)
    }

    public mutating func setConstants<T: BitwiseCopyable>(
        _ values: Span<T>, stage: RenderStage, slot index: Int, pass: any MTL4RenderCommandEncoder
    ) {
        table(stage).setAddress(upload(values), index: index)
    }

    public mutating func setViewport(
        x: Int, y: Int, width: Int, height: Int, pass: any MTL4RenderCommandEncoder
    ) {
        pass.setViewport(
            MTLViewport(
                originX: Double(x), originY: Double(y), width: Double(width),
                height: Double(height), znear: 0, zfar: 1))
        pass.setScissorRect(MTLScissorRect(x: x, y: y, width: width, height: height))
    }

    public mutating func setScissor(
        x: Int, y: Int, width: Int, height: Int, pass: any MTL4RenderCommandEncoder
    ) {
        pass.setScissorRect(MTLScissorRect(x: x, y: y, width: width, height: height))
    }

    public mutating func setFrontFace(_ winding: Winding, pass: any MTL4RenderCommandEncoder) {
        pass.setFrontFacing(winding.metal)
    }

    public mutating func draw(
        primitive: PrimitiveType, vertexCount: Int, instanceCount: Int,
        pass: any MTL4RenderCommandEncoder
    ) {
        pass.drawPrimitives(
            primitiveType: primitive.metal, vertexStart: 0, vertexCount: vertexCount,
            instanceCount: instanceCount)
    }

    public mutating func drawIndexed(
        primitive: PrimitiveType, indices: BufferHandle, indexType: IndexType, indexCount: Int,
        firstIndex: Int,
        baseVertex: Int, instanceCount: Int, pass: any MTL4RenderCommandEncoder
    ) {
        let index = buffers[indices]
        let start = firstIndex * indexType.size
        precondition(
            firstIndex >= 0 && start + indexCount * indexType.size <= index.length,
            "index range out of the buffer")
        pass.drawIndexedPrimitives(
            primitiveType: primitive.metal, indexCount: indexCount, indexType: indexType.metal,
            indexBuffer: index.address + UInt64(start), indexBufferLength: index.length - start,
            instanceCount: instanceCount, baseVertex: baseVertex, baseInstance: 0)
    }

    public mutating func drawIndirect(
        arguments: BufferHandle, offset: Int, pass: any MTL4RenderCommandEncoder
    ) {
        pass.drawPrimitives(
            primitiveType: .triangle, indirectBuffer: buffers[arguments].address + UInt64(offset))
    }

    public mutating func drawIndexedIndirect(
        indices: BufferHandle, arguments: BufferHandle, offset: Int,
        pass: any MTL4RenderCommandEncoder
    ) {
        let index = buffers[indices]
        pass.drawIndexedPrimitives(
            primitiveType: .triangle, indexType: .uint16, indexBuffer: index.address,
            indexBufferLength: index.length,
            indirectBuffer: buffers[arguments].address + UInt64(offset))
    }

    public mutating func drawMesh(
        threadgroups: SIMD3<UInt32>, objectThreads: SIMD3<UInt32>, meshThreads: SIMD3<UInt32>,
        pass: any MTL4RenderCommandEncoder
    ) {
        pass.drawMeshThreadgroups(
            threadgroupsPerGrid: MTLSize(threadgroups),
            threadsPerObjectThreadgroup: MTLSize(objectThreads),
            threadsPerMeshThreadgroup: MTLSize(meshThreads))
    }

    public mutating func drawMeshIndirect(
        arguments: BufferHandle, offset: Int, objectThreads: SIMD3<UInt32>,
        meshThreads: SIMD3<UInt32>,
        pass: any MTL4RenderCommandEncoder
    ) {
        pass.drawMeshThreadgroups(
            indirectBuffer: buffers[arguments].address + UInt64(offset),
            threadsPerObjectThreadgroup: MTLSize(objectThreads),
            threadsPerMeshThreadgroup: MTLSize(meshThreads))
    }

    public mutating func barrier(after: Stages, before: Stages, pass: any MTL4RenderCommandEncoder)
    {
        let raster: MTLStages = [.vertex, .fragment]
        pass.barrier(
            afterEncoderStages: after.metal.intersection(raster),
            beforeEncoderStages: before.metal.intersection(raster),
            visibilityOptions: .device)
    }

    public mutating func timestamp(_ label: StaticString, pass: any MTL4RenderCommandEncoder) {
        let granularity = timestampGranularity
        recordTimestamp(label) { heap, index in
            pass.writeTimestamp(
                granularity: granularity, after: .fragment, counterHeap: heap, index: index)
        }
    }

    // MARK: Outside passes

    public mutating func pushDebugGroup(_ label: StaticString) {
        commandBuffer.pushDebugGroup(self.label(label))
    }

    public mutating func popDebugGroup() {
        commandBuffer.popDebugGroup()
    }
}
#endif
