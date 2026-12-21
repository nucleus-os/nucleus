#if os(Windows)
public import GPUCore
internal import WinSDK
internal import WinSDK.DirectX.Direct3D12
internal import WindowsGraphics

extension D3D12Device {
    /// Identifies one pass throughout a render encoder's lifetime.
    public typealias RenderPass = UInt64

    /// Clear a color target and optional depth.
    public mutating func beginRender(_ d: RenderPassDescriptor, label: StaticString) -> UInt64 {
        precondition(d.colorCount == 1 && d.colors[0].resolve.isNone && d.colors[0].store)
        precondition(queue.recording && queue.activePass == nil)
        let pass = nextIdentity()
        queue.activePass = pass
        guard let target = targets[d.colors[0].texture] else {
            preconditionFailure("Foreign or retired color target")
        }
        queue.use(target)
        precondition(!target.format.isDepth && target.width == d.width && target.height == d.height)
        guard case .clear(let rgba) = d.colors[0].load else {
            preconditionFailure("Color clear required")
        }
        queue.colorAttachment = target
        queue.transition(target, to: D3D12_RESOURCE_STATE_RENDER_TARGET)
        var color = target.target
        var clear = (rgba.x, rgba.y, rgba.z, rgba.w)
        withUnsafePointer(to: &clear) { clear in
            unsafe clear.withMemoryRebound(to: Float.self, capacity: 4) { components in
                queue.record { list in
                    unsafe list.clearRenderTargetView(
                        renderTargetView: color, colorRGBA: components, numRects: 0, rects: nil)
                }
            }
        }
        var depthView: D3D12_CPU_DESCRIPTOR_HANDLE?
        if let attachment = d.depth {
            guard let z = targets[attachment.texture] else {
                preconditionFailure("Foreign or retired depth target")
            }
            queue.use(z)
            precondition(z.format.isDepth && z.width == d.width && z.height == d.height)
            precondition(attachment.resolve.isNone && attachment.clear != nil)
            queue.depthAttachment = z
            queue.storeDepth = attachment.store && z.sampled
            queue.transition(z, to: D3D12_RESOURCE_STATE_DEPTH_WRITE)
            queue.record { list in
                unsafe list.clearDepthStencilView(
                    depthStencilView: z.target, clearFlags: D3D12_CLEAR_FLAG_DEPTH,
                    depth: attachment.clear!,
                    stencil: 0, numRects: 0, rects: nil)
            }
            depthView = z.target
        }
        if var depth = depthView {
            queue.record { list in
                unsafe list.omSetRenderTargets(
                    numRenderTargetDescriptors: 1, renderTargetDescriptors: &color,
                    rTsSingleHandleToDescriptorRange: false, depthStencilDescriptor: &depth)
            }
        } else {
            queue.record { list in
                unsafe list.omSetRenderTargets(
                    numRenderTargetDescriptors: 1, renderTargetDescriptors: &color,
                    rTsSingleHandleToDescriptorRange: false, depthStencilDescriptor: nil)
            }
        }
        setViewport(x: 0, y: 0, width: d.width, height: d.height, pass: pass)
        setFrontFace(.counterClockwise, pass: pass)
        return pass
    }

    /// Publish stored sampled attachments to later passes.
    public mutating func endRender(_ pass: UInt64) {
        precondition(queue.activePass == pass)
        queue.activePass = nil
        let color = queue.colorAttachment!
        if color.sampled {
            queue.transition(color, to: D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE)
        }
        if let depth = queue.depthAttachment, queue.storeDepth {
            queue.transition(depth, to: D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE)
        }
        queue.colorAttachment = nil
        queue.depthAttachment = nil
        queue.pipeline = nil
    }

    /// Bind root buffer views and the sampled texture table.
    public mutating func bind(
        _ pipeline: RenderPipelineHandle, geometry: ArgumentTable,
        fragment: ArgumentTable, pass: UInt64
    ) {
        precondition(queue.activePass == pass)
        guard let state = pipelines[pipeline] else {
            preconditionFailure("Foreign or retired pipeline")
        }
        queue.use(state)
        precondition(
            state.colorFormat == queue.colorAttachment?.format
                && state.usesDepth == (queue.depthAttachment != nil)
                && geometry.textureMask == 0 && fragment.textureMask == state.textureMask
                && geometry.samplerMask | fragment.samplerMask == 0)
        queue.record { list in
            unsafe list.setGraphicsRootSignature(rootSignature: state.signature.pointer)
        }
        queue.pipeline = state
        applyState()
        var views: [D3D12_CPU_DESCRIPTOR_HANDLE] = []
        var images = fragment.textureMask
        while images != 0 {
            let slot = images.trailingZeroBitCount
            images &= images - 1
            guard let texture = targets[fragment.textures[slot]], let view = texture.shaderView,
                texture.state == D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE
            else {
                preconditionFailure("Expected a stored sampled attachment from an earlier pass")
            }
            queue.use(texture)
            views.append(context.shaderResources.handle(view))
        }
        if !views.isEmpty {
            queue.record { list in
                list.setGraphicsRootDescriptorTable(
                    rootParameterIndex: state.tableParameter, baseDescriptor: queue.table(views))
            }
        }
        let mask = geometry.bufferMask | fragment.bufferMask
        precondition(mask.nonzeroBitCount == storage.count + uniforms.count)
        for (parameter, slot) in state.buffers.enumerated() {
            let bit: UInt32 = 1 << slot
            precondition(mask & bit != 0, "Unbound buffer slot \(slot)")
            let binding =
                geometry.bufferMask & bit == 0 ? fragment.buffers[slot] : geometry.buffers[slot]
            guard case .buffer(let h, let offset) = binding, let buffer = buffers[h] else {
                preconditionFailure("Invalid buffer")
            }
            if geometry.bufferMask & fragment.bufferMask & bit != 0 {
                guard case .buffer(h, offset: offset) = fragment.buffers[slot] else {
                    preconditionFailure("Direct3D 12 stages must agree on a shared binding")
                }
            }
            queue.use(buffer)
            let uniform = uniforms[slot]
            // Root constant buffer views start on 256-byte boundaries; root
            // unordered access views on 16.
            precondition(
                offset >= 0 && offset < buffer.length && offset % (uniform == nil ? 16 : 256) == 0)
            precondition(uniform.map { $0 <= buffer.length - offset } ?? true)
            let address = buffer.address + UInt64(offset)
            if uniform != nil {
                queue.record { list in
                    list.setGraphicsRootConstantBufferView(
                        rootParameterIndex: UInt32(parameter), bufferLocation: address)
                }
            } else {
                queue.record { list in
                    list.setGraphicsRootUnorderedAccessView(
                        rootParameterIndex: UInt32(parameter), bufferLocation: address)
                }
            }
        }
    }

    // Sets the bound pipeline's state for the current winding.
    private func applyState() {
        guard let state = queue.pipeline else { return }
        if queue.winding == .clockwise {
            queue.record { list in list.setPipelineState(pipelineState: state.clockwise) }
        } else {
            queue.record { list in list.setPipelineState(pipelineState: state.counterClockwise) }
        }
    }

    /// Map normalized coordinates into the given pixel rectangle, with the
    /// upper-left origin and positive clip-space Y of the other backends.
    public mutating func setViewport(x: Int, y: Int, width: Int, height: Int, pass: UInt64) {
        precondition(queue.activePass == pass)
        var viewport = D3D12_VIEWPORT(
            TopLeftX: Float(x), TopLeftY: Float(y), Width: Float(width), Height: Float(height),
            MinDepth: 0, MaxDepth: 1)
        queue.record { list in unsafe list.rsSetViewports(numViewports: 1, viewports: &viewport) }
        setScissor(x: x, y: y, width: width, height: height, pass: pass)
    }

    /// Clip draws to a pixel rectangle.
    public mutating func setScissor(x: Int, y: Int, width: Int, height: Int, pass: UInt64) {
        precondition(queue.activePass == pass)
        var rect = RECT(
            left: Int32(x), top: Int32(y), right: Int32(x + width), bottom: Int32(y + height))
        queue.record { list in unsafe list.rsSetScissorRects(numRects: 1, rects: &rect) }
    }

    /// Select the front-facing winding.
    public mutating func setFrontFace(_ winding: Winding, pass: UInt64) {
        precondition(queue.activePass == pass)
        guard queue.winding != winding else { return }
        queue.winding = winding
        applyState()
    }

    private func topology(_ primitive: PrimitiveType) {
        precondition(primitive == .triangle || primitive == .triangleStrip)
        queue.record { list in
            list.iaSetPrimitiveTopology(
                primitiveTopology: primitive == .triangle
                    ? D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST : D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP)
        }
    }

    /// Draw triangles using vertex IDs.
    public mutating func draw(
        primitive: PrimitiveType, vertexCount: Int, instanceCount: Int, pass: UInt64
    ) {
        precondition(queue.activePass == pass && queue.pipeline != nil)
        topology(primitive)
        queue.record { list in
            list.drawInstanced(
                vertexCountPerInstance: UInt32(vertexCount), instanceCount: UInt32(instanceCount),
                startVertexLocation: 0, startInstanceLocation: 0)
        }
    }

    /// Draw indexed triangles using a 16-bit or 32-bit index stream.
    public mutating func drawIndexed(
        primitive: PrimitiveType, indices: BufferHandle, indexType: IndexType,
        indexCount: Int, firstIndex: Int, baseVertex: Int,
        instanceCount: Int, pass: UInt64
    ) {
        precondition(queue.activePass == pass && queue.pipeline != nil)
        topology(primitive)
        guard let buffer = buffers[indices] else {
            preconditionFailure("Foreign or retired index buffer")
        }
        queue.use(buffer)
        precondition(
            firstIndex >= 0 && indexCount >= 0
                && firstIndex + indexCount <= buffer.length / indexType.size)
        var view = D3D12_INDEX_BUFFER_VIEW(
            BufferLocation: buffer.address, SizeInBytes: UInt32(buffer.length),
            Format: indexType == .uint32 ? DXGI_FORMAT_R32_UINT : DXGI_FORMAT_R16_UINT)
        queue.record { list in unsafe list.iaSetIndexBuffer(view: &view) }
        queue.record { list in
            list.drawIndexedInstanced(
                indexCountPerInstance: UInt32(indexCount), instanceCount: UInt32(instanceCount),
                startIndexLocation: UInt32(firstIndex), baseVertexLocation: Int32(baseVertex),
                startInstanceLocation: 0)
        }
    }
}
#endif
