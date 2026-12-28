#if os(Linux) || os(Android) || os(Windows)
public import GPUCore
internal import Vulkan
internal import VulkanC

/// The owner of an exported image between frames. Another device of the same
/// driver takes one on Windows. A DMA-BUF or hardware buffer may go anywhere.
#if os(Windows)
private let borrower = VK_QUEUE_FAMILY_EXTERNAL
#else
private let borrower = VK_QUEUE_FAMILY_FOREIGN_EXT
#endif

extension VulkanDevice {
    /// Identifies one pass throughout a render encoder's lifetime.
    public typealias RenderPass = UInt64

    private var api: QueueCommands { queue.api }
    private var cmd: VkCommandBuffer { unsafe queue.current.command }

    // The borrower owns an exported image between frames. The host release
    // callback gates reuse. New frames always replace the entire color target.
    private func transition(_ target: Target, to layout: VkImageLayout, release: Bool = false) {
        var barrier = unsafe VkImageMemoryBarrier2()
        unsafe barrier.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2
        unsafe barrier.image = target.image
        unsafe barrier.oldLayout =
            target.external != nil && !release ? VK_IMAGE_LAYOUT_UNDEFINED : target.layout
        unsafe barrier.newLayout = layout
        unsafe barrier.subresourceRange = target.range
        unsafe barrier.srcStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
        unsafe barrier.srcAccessMask = VK_ACCESS_2_MEMORY_WRITE_BIT
        unsafe barrier.dstStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
        unsafe barrier.dstAccessMask = VK_ACCESS_2_MEMORY_READ_BIT | VK_ACCESS_2_MEMORY_WRITE_BIT
        let family = queue.gpu.graphicsQueueFamily
        unsafe barrier.srcQueueFamilyIndex = family
        unsafe barrier.dstQueueFamilyIndex = family
        if target.external != nil {
            if release {
                unsafe barrier.dstQueueFamilyIndex = borrower
                unsafe barrier.dstStageMask = 0
                unsafe barrier.dstAccessMask = 0
            } else {
                unsafe barrier.srcQueueFamilyIndex = borrower
                unsafe barrier.srcStageMask = 0
                unsafe barrier.srcAccessMask = 0
            }
        }
        withUnsafePointer(to: &barrier) { ptr in
            var dependency = unsafe VkDependencyInfo()
            unsafe dependency.sType = VK_STRUCTURE_TYPE_DEPENDENCY_INFO
            unsafe dependency.imageMemoryBarrierCount = 1
            unsafe dependency.pImageMemoryBarriers = ptr
            unsafe api.vkCmdPipelineBarrier2(cmd, &dependency)
        }
        target.layout = layout
    }

    /// Clear a private or presentation target and optional depth. Present last.
    public mutating func beginRender(_ d: RenderPassDescriptor, label: StaticString) -> UInt64 {
        precondition(d.colorCount == 1 && d.colors[0].resolve.isNone && d.colors[0].store)
        precondition(queue.recording && queue.activePass == nil)
        let pass = nextIdentity()
        queue.activePass = pass
        guard let target = targets[d.colors[0].texture] else {
            preconditionFailure("Foreign or retired color target")
        }
        queue.use(target)
        precondition(
            !target.format.isDepth && queue.output == nil && target.extent.width == d.width
                && target.extent.height == d.height)
        guard case .clear(let rgba) = d.colors[0].load else {
            preconditionFailure("Color clear required")
        }
        queue.colorAttachment = target
        transition(target, to: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL)
        var color = unsafe VkRenderingAttachmentInfo()
        unsafe color.sType = VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO
        unsafe color.imageView = target.view.handle.raw
        unsafe color.imageLayout = target.layout
        unsafe color.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR
        unsafe color.storeOp = VK_ATTACHMENT_STORE_OP_STORE
        unsafe color.clearValue.color.float32 = (rgba.x, rgba.y, rgba.z, rgba.w)
        var depth = unsafe VkRenderingAttachmentInfo()
        if let attachment = d.depth {
            guard let z = targets[attachment.texture] else {
                preconditionFailure("Foreign or retired depth target")
            }
            queue.use(z)
            precondition(
                z.format.isDepth && z.extent.width == d.width && z.extent.height == d.height)
            precondition(attachment.resolve.isNone && attachment.clear != nil)
            queue.depthAttachment = z
            queue.storeDepth = attachment.store && z.sampled
            transition(z, to: VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL)
            unsafe depth.sType = VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO
            unsafe depth.imageView = z.view.handle.raw
            unsafe depth.imageLayout = z.layout
            unsafe depth.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR
            unsafe depth.storeOp =
                attachment.store ? VK_ATTACHMENT_STORE_OP_STORE : VK_ATTACHMENT_STORE_OP_DONT_CARE
            unsafe depth.clearValue.depthStencil.depth = attachment.clear!
        }
        withUnsafePointer(to: &color) { c in
            withUnsafePointer(to: &depth) { z in
                var info = unsafe VkRenderingInfo()
                unsafe info.sType = VK_STRUCTURE_TYPE_RENDERING_INFO
                unsafe info.renderArea.extent = target.extent
                unsafe info.layerCount = 1
                unsafe info.colorAttachmentCount = 1
                unsafe info.pColorAttachments = c
                if d.depth != nil { unsafe info.pDepthAttachment = z }
                unsafe api.vkCmdBeginRendering(cmd, &info)
            }
        }
        setViewport(x: 0, y: 0, width: d.width, height: d.height, pass: pass)
        setFrontFace(.counterClockwise, pass: pass)
        return pass
    }

    /// Publish stored sampled attachments to later passes or release the presentation image.
    public mutating func endRender(_ pass: UInt64) {
        precondition(queue.activePass == pass)
        queue.activePass = nil
        unsafe api.vkCmdEndRendering(cmd)
        let color = queue.colorAttachment!
        if color.external != nil {
            transition(color, to: VK_IMAGE_LAYOUT_GENERAL, release: true)
            queue.output = color
        } else if color.sampled {
            transition(color, to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
        }
        if let depth = queue.depthAttachment, queue.storeDepth {
            transition(depth, to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
        }
        queue.colorAttachment = nil
        queue.depthAttachment = nil
    }

    /// Bind set-zero buffers and sampled images.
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
        unsafe api.vkCmdBindPipeline(
            cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, state.pipeline.handle.raw)
        let set = unsafe queue.current.descriptors.allocate(state.bindings.handle.raw)
        var images = fragment.textureMask
        while images != 0 {
            let slot = images.trailingZeroBitCount
            images &= images - 1
            guard let texture = targets[fragment.textures[slot]], texture.external == nil,
                texture.sampled, texture.layout == VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
            else {
                preconditionFailure("Expected a stored sampled attachment from an earlier pass")
            }
            queue.use(texture)
            var descriptor = unsafe VkDescriptorImageInfo()
            unsafe descriptor.imageView = texture.view.handle.raw
            unsafe descriptor.imageLayout = texture.layout
            withUnsafePointer(to: &descriptor) { pointer in
                var write = unsafe VkWriteDescriptorSet()
                unsafe write.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET
                unsafe write.dstSet = set
                unsafe write.dstBinding = UInt32(slot)
                unsafe write.descriptorType = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE
                unsafe write.descriptorCount = 1
                unsafe write.pImageInfo = pointer
                unsafe api.vkUpdateDescriptorSets(queue.gpu.handle, 1, &write, 0, nil)
            }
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
                    preconditionFailure("Vulkan stages must agree on a shared binding")
                }
            }
            queue.use(buffer)
            let uniform = uniforms[slot]
            precondition(storage.contains(slot) || uniform != nil)
            let alignment =
                uniform == nil
                ? limits.minStorageBufferOffsetAlignment : limits.minUniformBufferOffsetAlignment
            precondition(offset >= 0 && offset < buffer.length && UInt64(offset) % alignment == 0)
            let bytes = uniform ?? (buffer.length - offset)
            precondition(bytes <= buffer.length - offset)
            precondition(uniform != nil || bytes <= limits.maxStorageBufferRange)
            var descriptor = unsafe VkDescriptorBufferInfo(
                buffer: buffer.buffer.handle.raw,
                offset: UInt64(offset), range: UInt64(bytes))
            withUnsafePointer(to: &descriptor) { pointer in
                var write = unsafe VkWriteDescriptorSet()
                unsafe write.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET
                unsafe write.dstSet = set
                unsafe write.dstBinding = UInt32(slot)
                unsafe write.descriptorType =
                    uniform == nil
                    ? VK_DESCRIPTOR_TYPE_STORAGE_BUFFER : VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER
                unsafe write.descriptorCount = 1
                unsafe write.pBufferInfo = pointer
                unsafe api.vkUpdateDescriptorSets(queue.gpu.handle, 1, &write, 0, nil)
            }
        }
        unsafe withUnsafePointer(to: Optional(set)) { sets in
            unsafe api.vkCmdBindDescriptorSets(
                cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, state.layout.handle.raw, 0, 1, sets, 0, nil)
        }
    }

    /// Match the upper-left origin and positive clip-space Y of the other backends.
    public mutating func setViewport(x: Int, y: Int, width: Int, height: Int, pass: UInt64) {
        precondition(queue.activePass == pass)
        var viewport = VkViewport(
            x: Float(x), y: Float(y + height), width: Float(width),
            height: -Float(height), minDepth: 0, maxDepth: 1)
        unsafe api.vkCmdSetViewport(cmd, 0, 1, &viewport)
        setScissor(x: x, y: y, width: width, height: height, pass: pass)
    }

    /// Clip draws to a pixel rectangle.
    public mutating func setScissor(x: Int, y: Int, width: Int, height: Int, pass: UInt64) {
        precondition(queue.activePass == pass)
        var rect = VkRect2D(
            offset: VkOffset2D(x: Int32(x), y: Int32(y)),
            extent: VkExtent2D(width: UInt32(width), height: UInt32(height)))
        unsafe api.vkCmdSetScissor(cmd, 0, 1, &rect)
    }

    /// Select the front-facing winding.
    public mutating func setFrontFace(_ winding: Winding, pass: UInt64) {
        precondition(queue.activePass == pass)
        unsafe api.vkCmdSetFrontFace(
            cmd, winding == .clockwise ? VK_FRONT_FACE_CLOCKWISE : VK_FRONT_FACE_COUNTER_CLOCKWISE)
    }

    private func topology(_ primitive: PrimitiveType) {
        precondition(primitive == .triangle || primitive == .triangleStrip)
        unsafe api.vkCmdSetPrimitiveTopology(
            cmd,
            primitive == .triangle
                ? VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST : VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP)
    }

    /// Draw triangles using vertex IDs.
    public mutating func draw(
        primitive: PrimitiveType, vertexCount: Int, instanceCount: Int, pass: UInt64
    ) {
        precondition(queue.activePass == pass)
        topology(primitive)
        unsafe api.vkCmdDraw(cmd, UInt32(vertexCount), UInt32(instanceCount), 0, 0)
    }

    /// Draw indexed triangles using a 16-bit or 32-bit index stream.
    public mutating func drawIndexed(
        primitive: PrimitiveType, indices: BufferHandle, indexType: IndexType,
        indexCount: Int, firstIndex: Int, baseVertex: Int,
        instanceCount: Int, pass: UInt64
    ) {
        precondition(queue.activePass == pass)
        topology(primitive)
        guard let buffer = buffers[indices] else {
            preconditionFailure("Foreign or retired index buffer")
        }
        queue.use(buffer)
        precondition(
            firstIndex >= 0 && indexCount >= 0
                && firstIndex + indexCount <= buffer.length / indexType.size)
        unsafe api.vkCmdBindIndexBuffer(
            cmd, buffer.buffer.handle.raw, 0,
            indexType == .uint32 ? VK_INDEX_TYPE_UINT32 : VK_INDEX_TYPE_UINT16)
        unsafe api.vkCmdDrawIndexed(
            cmd, UInt32(indexCount), UInt32(instanceCount),
            UInt32(firstIndex), Int32(baseVertex), 0)
    }
}
#endif
