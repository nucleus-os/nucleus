import Vulkan
import VulkanC

/// Test-only core Vulkan objects, borrowed on the same device and queue as
/// Graphite. Tear down dependents first, including on a partial build.
@safe final class ComparisonPipeline {
    let gpu: VulkanDeviceLifetime
    private var release: [() -> Void] = []
    private(set) var pass: VkRenderPass?
    private(set) var clearing: VkRenderPass?
    private(set) var layout: VkPipelineLayout?
    private(set) var replace: VkPipeline?
    private(set) var over: VkPipeline?
    private var bindings: VkDescriptorSetLayout?
    private var pool: VkDescriptorPool?

    deinit { for destroy in release.reversed() { destroy() } }

    /// All child handles on this Linux target are opaque pointers. Register
    /// the matching destructor immediately, including partial pipeline success.
    @unsafe private func make(
        _ name: String,
        _ destroy:
            @escaping (VkDevice?, OpaquePointer?, UnsafePointer<VkAllocationCallbacks>?) -> Void,
        _ create: (VkDevice, UnsafeMutablePointer<OpaquePointer?>) -> VkResult
    ) throws -> OpaquePointer {
        var value: OpaquePointer?
        let result = unsafe create(gpu.handle, &value)
        if let value = unsafe value {
            release.append { [gpu] in unsafe destroy(gpu.handle, value, nil) }
        }
        try check(result, name)
        return try unsafe requireValue(value, name)
    }

    init(_ gpu: VulkanDeviceLifetime, format: VkFormat, textureCount: UInt32) throws {
        self.gpu = gpu
        // Nested pointers live until the last pipeline creation returns.
        let p = Parameters()
        defer { withExtendedLifetime(p) {} }
        var color = VkAttachmentDescription()
        color.format = format
        color.samples = VK_SAMPLE_COUNT_1_BIT
        color.loadOp = VK_ATTACHMENT_LOAD_OP_LOAD
        color.storeOp = VK_ATTACHMENT_STORE_OP_STORE
        color.stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE
        color.stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE
        color.initialLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
        color.finalLayout = color.initialLayout
        var subpass = unsafe VkSubpassDescription()
        unsafe subpass.pipelineBindPoint = VK_PIPELINE_BIND_POINT_GRAPHICS
        unsafe subpass.colorAttachmentCount = 1
        unsafe subpass.pColorAttachments = p.copy(
            VkAttachmentReference(
                attachment: 0, layout: color.initialLayout))
        var rp = unsafe VkRenderPassCreateInfo()
        unsafe rp.sType = VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO
        unsafe rp.attachmentCount = 1
        unsafe rp.pAttachments = p.copy(color)
        unsafe rp.subpassCount = 1
        unsafe rp.pSubpasses = p.copy(subpass)
        unsafe pass = try make("render pass", vkDestroyRenderPass) {
            unsafe vkCreateRenderPass($0, &rp, nil, $1)
        }
        color.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR
        unsafe rp.pAttachments = p.copy(color)
        unsafe clearing = try make("clearing render pass", vkDestroyRenderPass) {
            unsafe vkCreateRenderPass($0, &rp, nil, $1)
        }

        var slot = unsafe VkDescriptorSetLayoutBinding()
        unsafe slot.descriptorCount = 1
        unsafe slot.descriptorType = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE
        unsafe slot.stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT.rawValue
        var sets = unsafe VkDescriptorSetLayoutCreateInfo()
        unsafe sets.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO
        unsafe sets.bindingCount = 1
        unsafe sets.pBindings = p.copy(slot)
        unsafe bindings = try make("texture binding", vkDestroyDescriptorSetLayout) {
            unsafe vkCreateDescriptorSetLayout($0, &sets, nil, $1)
        }
        var li = unsafe VkPipelineLayoutCreateInfo()
        unsafe li.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO
        unsafe li.setLayoutCount = 1
        unsafe li.pSetLayouts = p.copy(bindings)
        unsafe layout = try make("pipeline layout", vkDestroyPipelineLayout) {
            unsafe vkCreatePipelineLayout($0, &li, nil, $1)
        }
        var pi = unsafe VkDescriptorPoolCreateInfo()
        unsafe pi.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO
        unsafe pi.maxSets = textureCount
        unsafe pi.poolSizeCount = 1
        unsafe pi.pPoolSizes = p.copy(
            VkDescriptorPoolSize(
                type: VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, descriptorCount: textureCount))
        unsafe pool = try make("descriptor pool", vkDestroyDescriptorPool) {
            unsafe vkCreateDescriptorPool($0, &pi, nil, $1)
        }

        var stages: [VkPipelineShaderStageCreateInfo] = unsafe []
        for (name, stage) in [
            ("cover", VK_SHADER_STAGE_VERTEX_BIT), ("composite", VK_SHADER_STAGE_FRAGMENT_BIT),
        ] {
            let words = try requireValue(CompositionShaders.spirv[name], "missing \(name)")
            var shader = unsafe VkShaderModuleCreateInfo()
            unsafe shader.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO
            unsafe shader.codeSize = words.count * 4
            unsafe shader.pCode = p.array(words)
            var entry = unsafe VkPipelineShaderStageCreateInfo()
            unsafe entry.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO
            unsafe entry.stage = stage
            unsafe entry.pName = p.array("main".utf8CString.map { $0 })
            unsafe entry.module = try make(name, vkDestroyShaderModule) {
                unsafe vkCreateShaderModule($0, &shader, nil, $1)
            }
            unsafe stages.append(entry)
        }
        var vertex = unsafe VkPipelineVertexInputStateCreateInfo()
        unsafe vertex.sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO
        typealias Record = VulkanComposition.Instance
        unsafe vertex.vertexBindingDescriptionCount = 1
        unsafe vertex.pVertexBindingDescriptions = p.copy(
            VkVertexInputBindingDescription(
                binding: 0, stride: UInt32(MemoryLayout<Record>.stride),
                inputRate: VK_VERTEX_INPUT_RATE_INSTANCE))
        unsafe vertex.vertexAttributeDescriptionCount = 3
        unsafe vertex.pVertexAttributeDescriptions = p.array([
            VkVertexInputAttributeDescription(
                location: 0, binding: 0, format: VK_FORMAT_R32G32B32A32_SFLOAT,
                offset: UInt32(MemoryLayout<Record>.offset(of: \.bounds)!)),
            VkVertexInputAttributeDescription(
                location: 1, binding: 0, format: VK_FORMAT_R32G32B32A32_SFLOAT,
                offset: UInt32(MemoryLayout<Record>.offset(of: \.modulation)!)),
            VkVertexInputAttributeDescription(
                location: 2, binding: 0, format: VK_FORMAT_R32G32B32_SINT,
                offset: UInt32(MemoryLayout<Record>.offset(of: \.sampling)!)),
        ])
        var assembly = unsafe VkPipelineInputAssemblyStateCreateInfo()
        unsafe assembly.sType = VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO
        unsafe assembly.topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP
        var viewport = unsafe VkPipelineViewportStateCreateInfo()
        unsafe viewport.sType = VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO
        unsafe viewport.viewportCount = 1
        unsafe viewport.scissorCount = 1
        var raster = unsafe VkPipelineRasterizationStateCreateInfo()
        unsafe raster.sType = VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO
        unsafe raster.lineWidth = 1
        var ms = unsafe VkPipelineMultisampleStateCreateInfo()
        unsafe ms.sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO
        unsafe ms.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT
        var dynamic = unsafe VkPipelineDynamicStateCreateInfo()
        unsafe dynamic.sType = VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO
        unsafe dynamic.dynamicStateCount = 2
        unsafe dynamic.pDynamicStates = p.array([
            VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR,
        ])
        var ci = unsafe VkGraphicsPipelineCreateInfo()
        unsafe ci.sType = VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO
        unsafe ci.stageCount = 2
        unsafe ci.pStages = p.array(stages)
        unsafe ci.pVertexInputState = p.copy(vertex)
        unsafe ci.pInputAssemblyState = p.copy(assembly)
        unsafe ci.pViewportState = p.copy(viewport)
        unsafe ci.pRasterizationState = p.copy(raster)
        unsafe ci.pMultisampleState = p.copy(ms)
        unsafe ci.pDynamicState = p.copy(dynamic)
        unsafe ci.layout = layout
        unsafe ci.renderPass = pass
        func pipeline(blending: Bool) throws -> VkPipeline {
            var write = VkPipelineColorBlendAttachmentState()
            write.colorWriteMask = 15
            write.blendEnable = blending ? 1 : 0
            write.srcColorBlendFactor = VK_BLEND_FACTOR_ONE
            write.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE
            write.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
            write.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
            var blend = unsafe VkPipelineColorBlendStateCreateInfo()
            unsafe blend.sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO
            unsafe blend.attachmentCount = 1
            unsafe blend.pAttachments = p.copy(write)
            unsafe ci.pColorBlendState = p.copy(blend)
            return try unsafe make("graphics pipeline", vkDestroyPipeline) {
                unsafe vkCreateGraphicsPipelines($0, nil, 1, &ci, nil, $1)
            }
        }
        unsafe replace = try pipeline(blending: false)
        unsafe over = try pipeline(blending: true)
    }

    @unsafe func framebuffer(_ image: ComparisonImage) throws -> VkFramebuffer {
        var info = unsafe VkFramebufferCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO
        unsafe info.renderPass = pass
        unsafe info.attachmentCount = 1
        unsafe info.width = image.extent.width
        unsafe info.height = image.extent.height
        unsafe info.layers = 1
        return try unsafe withUnsafePointer(to: Optional(image.view.handle.raw)) { view in
            unsafe info.pAttachments = view
            return try unsafe make("framebuffer", vkDestroyFramebuffer) {
                unsafe vkCreateFramebuffer($0, &info, nil, $1)
            }
        }
    }

    @unsafe func sample(_ image: ComparisonImage) throws -> VkDescriptorSet {
        var info = unsafe VkDescriptorSetAllocateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO
        unsafe info.descriptorPool = pool
        unsafe info.descriptorSetCount = 1
        var handle: VkDescriptorSet?
        let result = unsafe withUnsafePointer(to: bindings) { addr in
            unsafe info.pSetLayouts = addr
            return unsafe vkAllocateDescriptorSets(gpu.handle, &info, &handle)
        }
        try check(result, "allocate image set")
        let set = try unsafe requireValue(handle, "missing image set")
        var descriptor = unsafe VkDescriptorImageInfo()
        unsafe descriptor.imageView = image.view.handle.raw
        unsafe descriptor.imageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
        var write = unsafe VkWriteDescriptorSet()
        unsafe write.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET
        unsafe write.dstSet = set
        unsafe write.descriptorType = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE
        unsafe write.descriptorCount = 1
        withUnsafePointer(to: &descriptor) { addr in
            unsafe write.pImageInfo = addr
            unsafe vkUpdateDescriptorSets(gpu.handle, 1, &write, 0, nil)
        }
        return unsafe set
    }
}

/// C structures passed to pipeline creation contain nested borrowed pointers.
/// Copy their trivial values once and release them together after creation.
private final class Parameters {
    private var cleanup: [() -> Void] = []
    deinit { for free in cleanup { free() } }

    @unsafe func copy<T: BitwiseCopyable>(_ value: T) -> UnsafePointer<T> {
        unsafe array([value])
    }

    @unsafe func array<T: BitwiseCopyable>(_ values: [T]) -> UnsafePointer<T> {
        precondition(!values.isEmpty)
        let dest = UnsafeMutablePointer<T>.allocate(capacity: values.count)
        values.withUnsafeBufferPointer {
            unsafe dest.initialize(from: $0.baseAddress!, count: $0.count)
        }
        cleanup.append { unsafe dest.deallocate() }
        return unsafe UnsafePointer(dest)
    }
}

func check(_ status: VkResult, _ operation: String) throws {
    try requireTrue(status == VK_SUCCESS, "\(operation) returned \(status.rawValue)")
}
