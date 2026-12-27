import FramePlanning
import RenderModel
import Vulkan
import VulkanC

/// Single-queue comparison fixture. Fixture setup and readback are outside
/// each encoder's recording. The fence is for borrowing the target back in
/// the test, never a presentation or a GPU performance measurement.
@safe final class ComparisonCommands {
    private let pipeline: ComparisonPipeline
    private let slot: VulkanCommandSlot
    private let fence: VkOwned<VK.Fence>
    private let output: VkFramebuffer
    private let sets: [PlanTextureReference: VkDescriptorSet]
    private let commands: VK.DeviceDispatch
    private let instances: ComparisonInstances
    private var pending = false
    let target: ComparisonImage
    let sources: [PlanTextureReference: ComparisonImage]

    init(
        _ gpu: VulkanDeviceLifetime, extent: VkExtent2D, textures: [PlanTextureReference],
        format: VkFormat
    ) throws {
        guard let slot = VulkanCommandSlot(device: gpu), let fence = gpu.createFence(),
            let loader = unsafe gpu.instance.dispatch.vkGetDeviceProcAddr
        else { throw VulkanLaneTestFailure.requirement("comparison command queue") }
        self.slot = consume slot
        self.fence = consume fence
        instances = try ComparisonInstances(gpu, capacity: 256)
        commands = unsafe VK.DeviceDispatch(
            gpu.handle, commands: [.vkCmdBeginDebugUtilsLabelEXT, .vkCmdEndDebugUtilsLabelEXT],
            loader: loader)
        try requireTrue(commands.firstMissing == nil, "missing Vulkan debug labels")
        try requireTrue(
            !textures.isEmpty && Set(textures).count == textures.count, "invalid texture set")
        let pipeline = try ComparisonPipeline(
            gpu, format: format, textureCount: UInt32(textures.count))
        self.pipeline = pipeline
        target = try ComparisonImage(gpu, extent: extent, format: format)
        unsafe output = try pipeline.framebuffer(target)
        sources = try Dictionary(
            uniqueKeysWithValues: textures.map {
                ($0, try ComparisonImage(gpu, extent: extent, format: format))
            })
        unsafe sets = try sources.mapValues { try unsafe pipeline.sample($0) }
        // Deliberately distinct, asymmetric premultiplied patterns. Source
        // and shadow may have the same handle number in different roles.
        for (reference, image) in sources {
            let fb = try unsafe pipeline.framebuffer(image)
            let base, inset: Float4
            if reference.role == .shadow {
                base = (0, 0, 0, 0.125)
                inset = (0, 0, 0, 0.375)
            } else if reference == textures.first {
                base = (0.5, 0.25, 0.125, 0.75)
                inset = (0.125, 0.375, 0.25, 0.5)
            } else {
                base = (0.125, 0.375, 0.75, 0.875)
                inset = (0.375, 0.25, 0.125, 0.5)
            }
            try unsafe submit { cmd in
                unsafe self.initialize(cmd, image, base)
                unsafe self.begin(cmd, fb)
                var clear = VkClearAttachment()
                clear.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT.rawValue
                unsafe clear.clearValue.color.float32 = inset
                var patch = VkClearRect()
                patch.rect.offset = VkOffset2D(x: 5, y: 7)
                patch.rect.extent = VkExtent2D(width: extent.width / 2, height: extent.height / 3)
                patch.layerCount = 1
                unsafe vkCmdClearAttachments(cmd, 1, &clear, 1, &patch)
                unsafe vkCmdEndRenderPass(cmd)
                unsafe self.transition(
                    cmd, image, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
                    VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                    from: VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT.rawValue,
                    to: VK_ACCESS_SHADER_READ_BIT.rawValue)
            }
        }
    }

    deinit { try? retire() }

    private func retire() throws {
        guard pending else { return }
        var signaled = unsafe Optional(fence.handle.raw)
        try check(
            unsafe vkWaitForFences(pipeline.gpu.handle, 1, &signaled, 1, UInt64.max),
            "retire comparison")
        pending = false
    }

    @unsafe private func submit(wait: Bool = true, _ record: (VkCommandBuffer) -> Void) throws {
        try retire()
        let cmd = unsafe slot.command.raw
        var signaled = unsafe Optional(fence.handle.raw)
        let gpu = pipeline.gpu
        try check(unsafe vkResetFences(gpu.handle, 1, &signaled), "reset fence")
        var start = unsafe VkCommandBufferBeginInfo()
        unsafe start.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        unsafe start.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT.rawValue
        try check(unsafe vkBeginCommandBuffer(cmd, &start), "begin recording")
        unsafe record(cmd)
        try check(unsafe vkEndCommandBuffer(cmd), "end recording")
        let status = unsafe withUnsafePointer(to: Optional(cmd)) { buffer in
            var info = unsafe VkSubmitInfo()
            unsafe info.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO
            unsafe info.commandBufferCount = 1
            unsafe info.pCommandBuffers = buffer
            return unsafe vkQueueSubmit(gpu.graphicsQueue.raw, 1, &info, signaled)
        }
        try check(status, "submit comparison")
        pending = true
        if wait { try retire() }
    }

    @unsafe private func transition(
        _ cmd: VkCommandBuffer, _ image: ComparisonImage, _ old: VkImageLayout,
        _ new: VkImageLayout, from: UInt32, to: UInt32
    ) {
        var barrier = unsafe VkImageMemoryBarrier()
        unsafe barrier.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER
        unsafe barrier.oldLayout = old
        unsafe barrier.newLayout = new
        unsafe barrier.srcAccessMask = from
        unsafe barrier.dstAccessMask = to
        unsafe barrier.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
        unsafe barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
        unsafe barrier.image = image.image.handle.raw
        unsafe barrier.subresourceRange = ComparisonImage.range
        let all = VK_PIPELINE_STAGE_ALL_COMMANDS_BIT.rawValue
        unsafe vkCmdPipelineBarrier(cmd, all, all, 0, 0, nil, 0, nil, 1, &barrier)
    }

    @unsafe private func initialize(
        _ cmd: VkCommandBuffer, _ image: ComparisonImage, _ color: Float4
    ) {
        // The previous owner has retired. Discard its contents and give
        // both encoders an identical, defined image including the repair gaps.
        unsafe transition(
            cmd, image, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            from: 0, to: VK_ACCESS_TRANSFER_WRITE_BIT.rawValue)
        var value = VkClearColorValue()
        unsafe value.float32 = color
        var range = ComparisonImage.range
        unsafe vkCmdClearColorImage(
            cmd, image.image.handle.raw, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            &value, 1, &range)
        unsafe transition(
            cmd, image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            from: VK_ACCESS_TRANSFER_WRITE_BIT.rawValue,
            to: VK_ACCESS_COLOR_ATTACHMENT_READ_BIT.rawValue
                | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT.rawValue)
    }

    func resetTarget() throws {
        try unsafe submit { cmd in
            unsafe self.initialize(cmd, self.target, (0.25, 0.125, 0.5, 1))
        }
    }

    @unsafe private func begin(
        _ cmd: VkCommandBuffer, _ framebuffer: VkFramebuffer,
        area: VkRect2D? = nil, clear: Float4? = nil
    ) {
        var start = unsafe VkRenderPassBeginInfo()
        unsafe start.sType = VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO
        unsafe start.renderPass = clear == nil ? pipeline.pass : pipeline.clearing
        unsafe start.framebuffer = framebuffer
        unsafe start.renderArea = area ?? VkRect2D(offset: VkOffset2D(), extent: target.extent)
        var value = VkClearValue()
        unsafe value.color.float32 = clear ?? (0, 0, 0, 0)
        withUnsafePointer(to: &value) { address in
            unsafe start.clearValueCount = clear == nil ? 0 : 1
            unsafe start.pClearValues = address
            unsafe vkCmdBeginRenderPass(cmd, &start, VK_SUBPASS_CONTENTS_INLINE)
        }
    }

    func render(_ composition: VulkanComposition, label: String) throws {
        try retire()
        try instances.write(composition.instances)
        let fallback = try unsafe requireValue(sets.values.first, "missing solid binding")
        let resolved = try unsafe composition.batches.map { batch -> VkDescriptorSet in
            guard let key = batch.texture else { return unsafe fallback }
            return try unsafe requireValue(sets[key], "unbound comparison input")
        }
        try unsafe submit(wait: false) { cmd in
            label.withCString { text in
                var marker = unsafe VkDebugUtilsLabelEXT()
                unsafe marker.sType = VK_STRUCTURE_TYPE_DEBUG_UTILS_LABEL_EXT
                unsafe marker.pLabelName = text
                unsafe self.commands.vkCmdBeginDebugUtilsLabelEXT?(cmd, &marker)
            }
            let r = composition.area
            var scissor = VkRect2D(
                offset: VkOffset2D(x: r.x, y: r.y),
                extent: VkExtent2D(width: UInt32(r.width), height: UInt32(r.height)))
            unsafe self.begin(cmd, self.output, area: scissor, clear: composition.clear)
            var viewport = VkViewport(
                x: 0, y: 0, width: Float(self.target.extent.width),
                height: Float(self.target.extent.height),
                minDepth: 0, maxDepth: 1)
            unsafe vkCmdSetViewport(cmd, 0, 1, &viewport)
            unsafe vkCmdSetScissor(cmd, 0, 1, &scissor)
            var offset: UInt64 = 0
            var buffer = unsafe Optional(self.instances.buffer.handle.raw)
            unsafe vkCmdBindVertexBuffers(cmd, 0, 1, &buffer, &offset)
            var lastPipeline: VkPipeline?
            var lastSet: VkDescriptorSet?
            for (i, draw) in composition.batches.enumerated() {
                let selected =
                    unsafe draw.blend == .src ? self.pipeline.replace : self.pipeline.over
                if unsafe selected != lastPipeline {
                    unsafe vkCmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, selected)
                    unsafe lastPipeline = selected
                }
                var set = unsafe Optional(resolved[i])
                if unsafe set != lastSet {
                    unsafe vkCmdBindDescriptorSets(
                        cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, self.pipeline.layout,
                        0, 1, &set, 0, nil)
                    unsafe lastSet = set
                }
                unsafe vkCmdDraw(cmd, 4, draw.count, 0, draw.first)
            }
            unsafe vkCmdEndRenderPass(cmd)
            unsafe self.commands.vkCmdEndDebugUtilsLabelEXT?(cmd)
            // Graphite continues on this queue without a host wait. Leave
            // its borrowed surface in the layout the wrapper declares.
            unsafe self.transition(
                cmd, self.target, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
                VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
                from: VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT.rawValue,
                to: VK_ACCESS_MEMORY_READ_BIT.rawValue | VK_ACCESS_MEMORY_WRITE_BIT.rawValue)
        }
    }
}
