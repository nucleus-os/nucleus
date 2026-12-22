#if os(Linux) || os(Android)
internal import Vulkan
internal import VulkanC
internal import GPUCore

private extension BlendFactor {
    var vulkan: VkBlendFactor {
        switch self {
        case .zero: VK_BLEND_FACTOR_ZERO
        case .one: VK_BLEND_FACTOR_ONE
        case .sourceColor: VK_BLEND_FACTOR_SRC_COLOR
        case .oneMinusSourceColor: VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR
        case .sourceAlpha: VK_BLEND_FACTOR_SRC_ALPHA
        case .oneMinusSourceAlpha: VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
        case .destinationColor: VK_BLEND_FACTOR_DST_COLOR
        case .oneMinusDestinationColor: VK_BLEND_FACTOR_ONE_MINUS_DST_COLOR
        case .destinationAlpha: VK_BLEND_FACTOR_DST_ALPHA
        case .oneMinusDestinationAlpha: VK_BLEND_FACTOR_ONE_MINUS_DST_ALPHA
        }
    }
}

private extension BlendOperation {
    var vulkan: VkBlendOp {
        switch self {
        case .add: VK_BLEND_OP_ADD
        case .subtract: VK_BLEND_OP_SUBTRACT
        case .reverseSubtract: VK_BLEND_OP_REVERSE_SUBTRACT
        case .min: VK_BLEND_OP_MIN
        case .max: VK_BLEND_OP_MAX
        }
    }
}

// Pipeline creation copies the SPIR-V and all nested parameters before
// returning. The Vulkan pipeline and its layouts remain owned together.
@safe final class Pipeline: SubmissionResource {
    var device: VulkanDeviceLifetime { pipeline.device }
    var lastUse: UInt64 = 0
    let pipeline: VkOwned<VK.Pipeline>
    let layout: VkOwned<VK.PipelineLayout>
    let textureMask: UInt32
    let colorFormat: TextureFormat
    let usesDepth: Bool
    let bindings: VkOwned<VK.DescriptorSetLayout>

    init(
        _ gpu: VulkanDeviceLifetime, descriptor d: RenderPipelineDescriptor,
        modules: [String: [UInt32]], uniforms: [Int: Int], storage: Set<Int>, sampled: Set<Int>
    ) throws(GPUError) {
        guard d.mesh == nil, d.sampleCount == 1,
            d.colorFormats == [presentationFormat] || d.colorFormats == [.rgba16Float],
            d.depthStencil?.stencil == nil,
            let vertex = modules[d.vertexEntry], let fragment = modules[d.fragmentEntry]
        else {
            throw .pipeline(
                name: d.label,
                message:
                    "Expected single-sample \(presentationFormat) or RGBA16F and vertex/fragment SPIR-V"
            )
        }
        colorFormat = d.colorFormats[0]
        usesDepth = d.depthStencil != nil
        textureMask = sampled.reduce(UInt32.zero) { $0 | (1 << $1) }
        guard let vkCreateDescriptorSetLayout = unsafe gpu.dispatch.vkCreateDescriptorSetLayout,
            let vkDestroyDescriptorSetLayout = unsafe gpu.dispatch.vkDestroyDescriptorSetLayout,
            let vkCreateShaderModule = unsafe gpu.dispatch.vkCreateShaderModule,
            let vkDestroyShaderModule = unsafe gpu.dispatch.vkDestroyShaderModule,
            let vkCreateGraphicsPipelines = unsafe gpu.dispatch.vkCreateGraphicsPipelines,
            let vkDestroyPipeline = unsafe gpu.dispatch.vkDestroyPipeline
        else { throw .deviceUnavailable("Incomplete Vulkan dispatch") }
        let p = Parameters()
        defer { withExtendedLifetime(p) {} }
        var slots: [VkDescriptorSetLayoutBinding] = unsafe []
        for slot in storage.union(uniforms.keys).sorted() {
            var b = unsafe VkDescriptorSetLayoutBinding()
            unsafe b.binding = UInt32(slot)
            unsafe b.descriptorType =
                storage.contains(slot)
                ? VK_DESCRIPTOR_TYPE_STORAGE_BUFFER : VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER
            unsafe b.descriptorCount = 1
            unsafe b.stageFlags =
                VK_SHADER_STAGE_VERTEX_BIT.rawValue | VK_SHADER_STAGE_FRAGMENT_BIT.rawValue
            unsafe slots.append(b)
        }
        for slot in sampled.sorted() {
            var b = unsafe VkDescriptorSetLayoutBinding()
            unsafe b.binding = UInt32(slot)
            unsafe b.descriptorType = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE
            unsafe b.descriptorCount = 1
            unsafe b.stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT.rawValue
            unsafe slots.append(b)
        }
        var set = unsafe VkDescriptorSetLayoutCreateInfo()
        unsafe set.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO
        unsafe set.flags = VK_DESCRIPTOR_SET_LAYOUT_CREATE_PUSH_DESCRIPTOR_BIT.rawValue
        unsafe set.bindingCount = UInt32(slots.count)
        if unsafe !slots.isEmpty { unsafe set.pBindings = p.array(slots) }
        var descriptorSet: VkDescriptorSetLayout?
        try unsafe checked(
            vkCreateDescriptorSetLayout(gpu.handle, &set, nil, &descriptorSet),
            "vkCreateDescriptorSetLayout")
        unsafe bindings = VkOwned(adopting: VK.DescriptorSetLayout(descriptorSet!), device: gpu) {
            device, handle in
            unsafe vkDestroyDescriptorSetLayout(device, handle.raw, nil)
        }
        var info = unsafe VkPipelineLayoutCreateInfo()
        unsafe info.setLayoutCount = 1
        unsafe info.pSetLayouts = UnsafePointer(p.copy(descriptorSet))
        guard let pipelineLayout = unsafe gpu.createPipelineLayout(info: info) else {
            throw .invalidResource
        }
        layout = pipelineLayout

        var stages: [VkPipelineShaderStageCreateInfo] = unsafe []
        defer {
            for i in 0..<(unsafe stages.count) {
                unsafe vkDestroyShaderModule(gpu.handle, stages[i].module, nil)
            }
        }
        for (code, stage) in [
            (vertex, VK_SHADER_STAGE_VERTEX_BIT), (fragment, VK_SHADER_STAGE_FRAGMENT_BIT),
        ] {
            guard code.count >= 5, code[0] == 0x07230203 else {
                throw .shaderLibrary("Invalid SPIR-V")
            }
            var shader = unsafe VkShaderModuleCreateInfo()
            unsafe shader.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO
            unsafe shader.codeSize = code.count * 4
            unsafe shader.pCode = p.array(code)
            var entry = unsafe VkPipelineShaderStageCreateInfo()
            unsafe entry.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO
            unsafe entry.stage = stage
            unsafe entry.pName = p.array("main".utf8CString.map { $0 })
            try unsafe checked(
                vkCreateShaderModule(gpu.handle, &shader, nil, &entry.module),
                "vkCreateShaderModule")
            unsafe stages.append(entry)
        }

        var format = unsafe VkPipelineRenderingCreateInfo()
        unsafe format.colorAttachmentCount = 1
        let color =
            colorFormat == .rgba16Float ? VK_FORMAT_R16G16B16A16_SFLOAT : presentationVkFormat
        unsafe format.pColorAttachmentFormats = UnsafePointer(p.copy(color))
        if d.depthStencil != nil { unsafe format.depthAttachmentFormat = VK_FORMAT_D32_SFLOAT }
        var input = unsafe VkPipelineVertexInputStateCreateInfo()
        unsafe input.sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO
        var assembly = unsafe VkPipelineInputAssemblyStateCreateInfo()
        unsafe assembly.sType = VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO
        unsafe assembly.topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST
        var viewport = unsafe VkPipelineViewportStateCreateInfo()
        unsafe viewport.sType = VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO
        unsafe viewport.viewportCount = 1
        unsafe viewport.scissorCount = 1
        var raster = unsafe VkPipelineRasterizationStateCreateInfo()
        unsafe raster.sType = VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO
        unsafe raster.lineWidth = 1
        unsafe raster.cullMode = d.cullBack ? VK_CULL_MODE_BACK_BIT.rawValue : 0
        var ms = unsafe VkPipelineMultisampleStateCreateInfo()
        unsafe ms.sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO
        unsafe ms.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT
        var depth = unsafe VkPipelineDepthStencilStateCreateInfo()
        unsafe depth.sType = VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO
        if let state = d.depthStencil {
            unsafe depth.depthTestEnable = 1
            unsafe depth.depthWriteEnable = state.write ? 1 : 0
            unsafe depth.depthCompareOp = VkCompareOp(rawValue: UInt32(state.compare.rawValue))
        }
        var blend = unsafe VkPipelineColorBlendStateCreateInfo()
        unsafe blend.sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO
        var write = VkPipelineColorBlendAttachmentState()
        if d.blend.color != nil || d.blend.alpha != nil {
            let color = d.blend.color ?? BlendEquation(.one, .zero)
            let alpha = d.blend.alpha ?? BlendEquation(.one, .zero)
            write.blendEnable = 1
            write.srcColorBlendFactor = color.source.vulkan
            write.dstColorBlendFactor = color.destination.vulkan
            write.colorBlendOp = color.operation.vulkan
            write.srcAlphaBlendFactor = alpha.source.vulkan
            write.dstAlphaBlendFactor = alpha.destination.vulkan
            write.alphaBlendOp = alpha.operation.vulkan
        }
        write.colorWriteMask = UInt32(d.blend.writeMask.rawValue)
        unsafe blend.attachmentCount = 1
        unsafe blend.pAttachments = UnsafePointer(p.copy(write))
        var dynamic = unsafe VkPipelineDynamicStateCreateInfo()
        unsafe dynamic.sType = VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO
        unsafe dynamic.dynamicStateCount = 4
        unsafe dynamic.pDynamicStates = p.array([
            VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR,
            VK_DYNAMIC_STATE_FRONT_FACE, VK_DYNAMIC_STATE_PRIMITIVE_TOPOLOGY,
        ])

        var ci = unsafe VkGraphicsPipelineCreateInfo()
        unsafe ci.stageCount = 2
        unsafe ci.pStages = p.array(stages)
        unsafe ci.pVertexInputState = UnsafePointer(p.copy(input))
        unsafe ci.pInputAssemblyState = UnsafePointer(p.copy(assembly))
        unsafe ci.pViewportState = UnsafePointer(p.copy(viewport))
        unsafe ci.pRasterizationState = UnsafePointer(p.copy(raster))
        unsafe ci.pMultisampleState = UnsafePointer(p.copy(ms))
        unsafe ci.pDepthStencilState = UnsafePointer(p.copy(depth))
        unsafe ci.pColorBlendState = UnsafePointer(p.copy(blend))
        unsafe ci.pDynamicState = UnsafePointer(p.copy(dynamic))
        unsafe ci.layout = layout.handle.raw
        var output: VkPipeline?
        let result = unsafe VK.withInput(&ci, &format) {
            unsafe vkCreateGraphicsPipelines(gpu.handle, nil, 1, $0.pointer, nil, &output)
        }
        guard result == VK_SUCCESS, let handle = unsafe output else {
            // A pipeline batch can publish individual successes on failure.
            if let output = unsafe output { unsafe vkDestroyPipeline(gpu.handle, output, nil) }
            throw .pipeline(name: d.label, message: "vkCreateGraphicsPipelines: \(result.rawValue)")
        }
        unsafe pipeline = VkOwned(adopting: VK.Pipeline(handle), device: gpu) { device, handle in
            unsafe vkDestroyPipeline(device, handle.raw, nil)
        }
    }
}
#endif
