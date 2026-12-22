public import GPUCore
internal import WebGPUC

/// The frame being recorded, and its open pass.
struct Recording {
    struct Pass {
        let id: UInt64
        let encoder: WGPURenderPassEncoder
        let colorFormat: TextureFormat
        let hasDepth: Bool
        let color: Texture
        /// The depth target, when later passes may read it.
        let storedDepth: Texture?
        var clockwise = false
        var pipeline: Pipeline?
    }
    let encoder: WGPUCommandEncoder
    var pass: Pass?
    var passes: UInt64 = 0
}

extension WebGPUDevice {
    /// Identifies one pass within its frame.
    public typealias RenderPass = UInt64

    private func open(_ pass: UInt64) -> Recording.Pass {
        guard let open = recording?.pass, open.id == pass else {
            preconditionFailure("The pass is not open")
        }
        return open
    }

    /// Clear one color target, and optional depth.
    public mutating func beginRender(_ d: RenderPassDescriptor, label: StaticString) -> UInt64 {
        precondition(d.colorCount == 1 && d.colors[0].resolve.isNone && d.colors[0].store)
        guard var frame = recording, frame.pass == nil else {
            preconditionFailure("Open one pass at a time, within a frame")
        }
        guard let target = textures[d.colors[0].texture], !target.format.isDepth,
            target.width == d.width, target.height == d.height
        else { preconditionFailure("Foreign, retired or mismatched color target") }
        guard case .clear(let rgba) = d.colors[0].load else {
            preconditionFailure("Color clear required")
        }
        target.lastUse = context.submitted + 1
        var color = WGPURenderPassColorAttachment()
        color.view = target.view
        color.depthSlice = .max
        color.loadOp = WGPULoadOp_Clear
        color.storeOp = WGPUStoreOp_Store
        color.clearValue = WGPUColor(
            r: Double(rgba.x), g: Double(rgba.y), b: Double(rgba.z), a: Double(rgba.w))
        var depth = WGPURenderPassDepthStencilAttachment()
        var storedDepth: Texture?
        if let attachment = d.depth {
            guard let z = textures[attachment.texture], z.format.isDepth, z.width == d.width,
                z.height == d.height, attachment.resolve.isNone, let clear = attachment.clear
            else { preconditionFailure("Foreign, retired or mismatched depth target") }
            z.lastUse = context.submitted + 1
            z.stored = false
            depth.view = z.view
            depth.depthLoadOp = WGPULoadOp_Clear
            depth.depthStoreOp = attachment.store ? WGPUStoreOp_Store : WGPUStoreOp_Discard
            depth.depthClearValue = clear
            if attachment.store { storedDepth = z }
        }
        target.stored = false
        let encoder = String(describing: label).withStringView { label in
            withUnsafePointer(to: &color) { color in
                withUnsafePointer(to: &depth) { depth in
                    var info = WGPURenderPassDescriptor()
                    info.label = label
                    info.colorAttachmentCount = 1
                    info.colorAttachments = color
                    info.depthStencilAttachment = d.depth == nil ? nil : depth
                    return wgpuCommandEncoderBeginRenderPass(frame.encoder, &info)!
                }
            }
        }
        frame.passes += 1
        frame.pass = Recording.Pass(
            id: frame.passes, encoder: encoder, colorFormat: target.format,
            hasDepth: d.depth != nil, color: target, storedDepth: storedDepth)
        recording = frame
        return frame.passes
    }

    /// Later passes, and the window, may read what this one stored.
    public mutating func endRender(_ pass: UInt64) {
        let done = open(pass)
        wgpuRenderPassEncoderEnd(done.encoder)
        wgpuRenderPassEncoderRelease(done.encoder)
        done.color.stored = true
        done.storedDepth?.stored = true
        recording?.pass = nil
    }

    /// Bind group zero's buffers and sampled textures.
    public mutating func bind(
        _ pipeline: RenderPipelineHandle, geometry: ArgumentTable, fragment: ArgumentTable,
        pass: UInt64
    ) {
        let current = open(pass)
        guard let state = pipelines[pipeline] else {
            preconditionFailure("Foreign or retired pipeline")
        }
        precondition(
            state.colorFormat == current.colorFormat && state.usesDepth == current.hasDepth
                && geometry.textureMask == 0 && fragment.textureMask == state.textureMask
                && geometry.samplerMask | fragment.samplerMask == 0)
        var entries: [WGPUBindGroupEntry] = []
        var images = fragment.textureMask
        while images != 0 {
            let slot = images.trailingZeroBitCount
            images &= images - 1
            guard let texture = textures[fragment.textures[slot]], texture.sampled, texture.stored
            else { preconditionFailure("Expected a stored sampled target from an earlier pass") }
            texture.lastUse = context.submitted + 1
            var entry = WGPUBindGroupEntry()
            entry.binding = UInt32(slot)
            entry.textureView = texture.view
            entries.append(entry)
        }
        var mask = geometry.bufferMask | fragment.bufferMask
        precondition(mask.nonzeroBitCount == storage.count + uniforms.count)
        while mask != 0 {
            let slot = mask.trailingZeroBitCount
            let bit: UInt32 = 1 << slot
            mask &= ~bit
            let binding =
                geometry.bufferMask & bit == 0 ? fragment.buffers[slot] : geometry.buffers[slot]
            guard case .buffer(let h, let offset) = binding, let buffer = buffers[h] else {
                preconditionFailure("Invalid buffer")
            }
            if geometry.bufferMask & fragment.bufferMask & bit != 0 {
                guard case .buffer(h, offset: offset) = fragment.buffers[slot] else {
                    preconditionFailure("Stages must agree on a shared binding")
                }
            }
            precondition(offset >= 0 && offset < buffer.length && offset % 256 == 0)
            let available = buffer.length - offset
            // A uniform block's size in WGSL is a whole number of vectors.
            let bytes = uniforms[slot].map { ($0 + 15) & ~15 } ?? available
            precondition(uniforms[slot] != nil || storage.contains(slot))
            precondition(bytes <= available)
            var entry = WGPUBindGroupEntry()
            entry.binding = UInt32(slot)
            entry.buffer = buffer.handle
            entry.offset = UInt64(offset)
            entry.size = UInt64(bytes)
            entries.append(entry)
        }
        let group = entries.withUnsafeBufferPointer { entries in
            var info = WGPUBindGroupDescriptor()
            info.layout = state.bindings
            info.entryCount = entries.count
            info.entries = entries.baseAddress
            return wgpuDeviceCreateBindGroup(context.device, &info)!
        }
        wgpuRenderPassEncoderSetBindGroup(current.encoder, 0, group, 0, nil)
        wgpuBindGroupRelease(group)
        recording?.pass?.pipeline = state
    }

    /// Map normalized coordinates into a pixel rectangle, and clip to it.
    public mutating func setViewport(x: Int, y: Int, width: Int, height: Int, pass: UInt64) {
        wgpuRenderPassEncoderSetViewport(
            open(pass).encoder, Float(x), Float(y), Float(width), Float(height), 0, 1)
        setScissor(x: x, y: y, width: width, height: height, pass: pass)
    }

    /// Clip draws to a pixel rectangle inside the target.
    public mutating func setScissor(x: Int, y: Int, width: Int, height: Int, pass: UInt64) {
        wgpuRenderPassEncoderSetScissorRect(
            open(pass).encoder, UInt32(x), UInt32(y), UInt32(width), UInt32(height))
    }

    /// Select the front-facing winding.
    public mutating func setFrontFace(_ winding: Winding, pass: UInt64) {
        _ = open(pass)
        recording?.pass?.clockwise = winding == .clockwise
    }

    /// Select the pipeline's state for one kind of draw.
    private func prepare(_ primitive: PrimitiveType, index: IndexType?, pass: UInt64)
        -> WGPURenderPassEncoder
    {
        precondition(primitive == .triangle || primitive == .triangleStrip)
        let current = open(pass)
        guard let pipeline = current.pipeline else { preconditionFailure("No pipeline is bound") }
        let strip = primitive == .triangleStrip
        let variant = Pipeline.Variant(
            clockwise: current.clockwise, strip: strip, stripIndex: strip ? index : nil)
        wgpuRenderPassEncoderSetPipeline(current.encoder, pipeline.state(variant, context))
        return current.encoder
    }

    /// Draw triangles using vertex IDs.
    public mutating func draw(
        primitive: PrimitiveType, vertexCount: Int, instanceCount: Int, pass: UInt64
    ) {
        wgpuRenderPassEncoderDraw(
            prepare(primitive, index: nil, pass: pass), UInt32(vertexCount), UInt32(instanceCount),
            0, 0)
    }

    /// Draw indexed triangles using a 16-bit or 32-bit index stream.
    public mutating func drawIndexed(
        primitive: PrimitiveType, indices: BufferHandle, indexType: IndexType, indexCount: Int,
        firstIndex: Int, baseVertex: Int, instanceCount: Int, pass: UInt64
    ) {
        guard let buffer = buffers[indices] else {
            preconditionFailure("Foreign or retired index buffer")
        }
        precondition(
            firstIndex >= 0 && indexCount >= 0
                && firstIndex + indexCount <= buffer.length / indexType.size)
        let encoder = prepare(primitive, index: indexType, pass: pass)
        wgpuRenderPassEncoderSetIndexBuffer(
            encoder, buffer.handle, indexType.webGPU, 0, UInt64(buffer.length))
        wgpuRenderPassEncoderDrawIndexed(
            encoder, UInt32(indexCount), UInt32(instanceCount), UInt32(firstIndex),
            Int32(baseVertex), 0)
    }
}
